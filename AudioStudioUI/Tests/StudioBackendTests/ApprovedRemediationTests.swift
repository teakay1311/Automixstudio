import AVFoundation
import Foundation
import Testing
import StudioFixtures
@testable import StudioBackend

struct ApprovedRemediationTests {
    @Test func offsetUnitsAndValidation() {
        for rate in [44100, 48000, 96000] {
            for input in [-125.0, -0.001, 0, 100, 100.25] {
                let expected = Int64((input * Double(rate) / 1000).rounded())
                #expect(LiveTrackItem.projectFrames(milliseconds: String(input), rate: rate) == expected)
                let row = LiveTrackItem(id: "a", assetId: "f", name: "A", path: "", offsetFrames: expected)
                #expect(LiveTrackItem.projectFrames(milliseconds: row.offsetText(rate: rate), rate: rate) == expected)
            }
        }
        for bad in ["", "abc", "NaN", "Inf", "-Inf", "1e15", "1e9"] {
            #expect(LiveTrackItem.projectFrames(milliseconds: bad, rate: 48000) == nil)
        }
    }

    @Test func rejectedReferenceDoesNotPersistAccess() async throws {
        let store = SecurityBookmarkStore()
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("example.wav")
        let token = await store.stageReferenceURL(url)
        let staged = await store.resolveURL(token: token)
        #expect(staged == url.standardizedFileURL)
        await store.finishReferenceURL(token, committed: false)
        let removed = await store.resolveURL(token: token)
        #expect(removed == nil)
        let accepted = await store.stageReferenceURL(url)
        await store.finishReferenceURL(accepted, committed: true)
        let resolved = await store.resolveURL(token: accepted)
        #expect(resolved == url.standardizedFileURL)
    }

    @MainActor
    private func checkBOnlyMonitor(router: IPCCommandRouter, db: DatabaseStore, project: String,
                                   track: String, directory: URL) async throws {
        let engine = AVAudioEngine(), player = AudioPlayerService(engine: engine)
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2))
        try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 512)
        defer { player.stop() }
        let queue = QueueManager(db: db, resourceManager: ResourceManager(), fsm: try StateMachineEngine())
        await queue.registerPlaybackAndQueueHandlers(on: router, player: player)
        let stem = directory.appendingPathComponent("monitor-vocals.wav")
        try BackendTestFixtures.writeProgram(to: stem, seconds: 1, seed: 806)
        let stemHash = try CanonicalJSON.sha256Hex(fileAt: stem)
        try player.loadFiles(originalURL: nil, processedURL: stem)
        let draft = try await db.projectIntent(projectID: project)
        func dispatch(_ command: String, _ body: [String: JSONValue]) async throws -> IPCResponseEnvelope {
            let req = IPCRequestEnvelope(command: command, projectId: project, expectedRevision: draft.revision,
                idempotencyKey: UUID().uuidString, jsonPayload: body)
            let response = await router.dispatch(player.scopePlayback(req))
            try #require(response.ok, "\(String(describing: response.error))")
            return response
        }
        _ = try await dispatch("playback.selectAB", ["side": .string("B"), "loudnessMatchDB": .integer(-6), "timeSync": .bool(false)])
        _ = try await dispatch("playback.setAudition", ["targetId": .string(track), "mode": .string("solo")])
        #expect(player.lastMeter.totalFrames == 72000 && !player.hasOriginal)
        let preview = try await dispatch("processing.preview", ["intent": draft.intent,
            "region": .object(["startFrame": .integer(24000), "endFrame": .integer(48000)])])
        try player.loadPreview(response: preview, projectID: project, revision: draft.revision, sampleRate: 48000,
                               startFrame: 24000, endFrame: 48000)
        _ = try await dispatch("playback.selectAB", ["side": .string("A")])
        #expect(player.selectedStream == .original && player.lastMeter.totalFrames == 24000)
        let asset = try #require(try await db.query("SELECT asset_id FROM tracks WHERE id=? AND project_id=?",
                                                   params: [.text(track), .text(project)]).first?.first)
        guard case .text(let assetID) = asset else { throw DatabaseError.scopeMismatch }
        let first = try #require(player.setSelectionLoop(30000...36000))
        #expect(first == 6000)
        let selection = IPCRequestEnvelope(command: "playback.play", projectId: project,
            jsonPayload: ["assetId": .string(assetID), "fromFrame": .integer(first)])
        let lateRegion = player.scopePlay(selection, selectedRegion: true) { true }
        player.setSelectionLoop(39000...45000)
        let staleRegion = await router.dispatch(lateRegion)
        #expect(staleRegion.error?.code == "SCOPE_MISMATCH" && !player.isPlaying)
        player.setSelectionLoop(nil)
        let latePlay = player.scopePlayback(selection)
        _ = try await dispatch("playback.seek", ["frame": .integer(12000)])
        let stalePlay = await router.dispatch(latePlay)
        #expect(stalePlay.error?.code == "SCOPE_MISMATCH" && player.lastMeter.currentFrame == 12000)
        #expect(!player.isPlaying)
        _ = try await dispatch("playback.play", ["assetId": .string(assetID)])
        #expect(player.isPlaying && player.lastMeter.currentFrame == 12000)
        let pcm = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 512))
        let status = try engine.renderOffline(512, to: pcm)
        #expect(status == .success && pcm.frameLength == 512)
        _ = try await dispatch("playback.pause", [:])
        #expect(!player.isPlaying)
        #expect(player.exitPreview() == .processed)
        #expect(player.lastMeter.totalFrames == 72000 && !player.hasOriginal)
        _ = try await dispatch("playback.setAudition", ["targetId": .string(track), "mode": .string("normal")])
        #expect(player.auditionTrackID == nil && player.selectedStream == .processed && !player.hasOriginal)
        #expect(player.hasProcessed && player.lastMeter.totalFrames == 48000 && !player.isPlaying)
        #expect(player.loudnessMatchGainDB == -6 && !player.timeSyncEnabled)
        let after = try await db.projectIntent(projectID: project)
        #expect(after.revision == draft.revision && after.intent == draft.intent)
        #expect(try CanonicalJSON.sha256Hex(fileAt: stem) == stemHash)
        print("Monitor B-only → Solo → Preview A → Solo → Normal: 48000 frames, -6 dB, sync off")
    }

    @Test func linkedEditsPreviewAndExport() async throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let db = try DatabaseStore(dbURL: tmp.appendingPathComponent("studio.sqlite"))
        let router = try IPCCommandRouter(db: db, backupDirectory: tmp.appendingPathComponent("backups"))
        let bridge = AudioEngineBridge(db: db)
        let proc = try ProcessingExportCoordinator(db: db, bridge: bridge, resources: ResourceManager())
        await bridge.registerHandlers(on: router)
        await proc.registerHandlers(on: router)
        let created = await router.dispatch(IPCRequestEnvelope(command: "project.create", idempotencyKey: "create",
            jsonPayload: ["name": .string("QA"), "type": .string("full_song")]))
        let pid = try #require(created.result?["projectId"])
        func req(_ command: String, _ revision: Int, _ body: [String: JSONValue]) -> IPCRequestEnvelope {
            IPCRequestEnvelope(command: command, projectId: pid, expectedRevision: revision,
                idempotencyKey: UUID().uuidString, jsonPayload: body)
        }
        let source = tmp.appendingPathComponent("song.wav"), ref = tmp.appendingPathComponent("ref.wav")
        try BackendTestFixtures.writeProgram(to: source, seconds: 1.5, seed: 42)
        try BackendTestFixtures.writeProgram(to: ref, seconds: 1.5, seed: 1729)
        let replacement = tmp.appendingPathComponent("replacement.wav")
        try BackendTestFixtures.writeProgram(to: replacement, seconds: 1.5, seed: 1730)
        let originals = try [source, ref, replacement].map { try CanonicalJSON.sha256Hex(fileAt: $0) }
        let imported = await router.dispatch(await BackendTestFixtures.importRequest(router: router, projectID: pid, revision: 0, path: source.path))
        let tid = try #require(BackendTestFixtures.importedID(imported, field: "trackId"))
        try await checkBOnlyMonitor(router: router, db: db, project: pid, track: tid, directory: tmp)
        let live = await router.dispatch(IPCRequestEnvelope(command: "project.inspect", projectId: pid, jsonPayload: ["projectId": .string(pid)]))
        let graph = try #require(live.result?["graphJson"])
        let master = try await MainActor.run {
            let state = StudioUIState()
            try state.hydrateLiveProject(id: pid, name: "QA", graphJSON: graph)
            return try #require(state.liveMasterBusID)
        }
        let eq = BackendTestFixtures.effectID("parametric_eq", target: master)
        let applied = await router.dispatch(req("effect.setParams", 1, ["effectId": .string(eq),
            "params": .object(["parametric_eq.frequency": .integer(1000), "parametric_eq.gain": .integer(1)])]))
        try #require(applied.ok, "\(String(describing: applied.error))")
        let offset = await router.dispatch(req("track.setOffset", 2, ["trackId": .string(tid), "offsetFrames": .integer(4800)]))
        try #require(offset.ok, "\(String(describing: offset.error))")
        var draft = try #require(try await db.projectIntent(projectID: pid).intent.object)
        draft["intensity"] = .integer(35)
        let rejected = await router.dispatchIntentFromNative(req("intent.apply", 3, ["intent": .object(draft)]),
            edit: .advanced(policy: "manual", modes: [eq: "off", "missing": "manual"]))
        #expect(!rejected.ok)
        let prior = try await db.projectIntent(projectID: pid)
        #expect(prior.revision == 3 && prior.intent["intensity"] == .integer(50))
        let saved = await router.dispatchIntentFromNative(req("intent.apply", 3, ["intent": .object(draft)]),
            edit: .advanced(policy: "manual", modes: [eq: "off"]))
        try #require(saved.ok, "\(String(describing: saved.error))")
        draft["referenceStrength"] = .integer(61)
        let token = await router.securityStore.registerURL(ref)
        let edit = NativeIntentEdit.reference(fileToken: token, preserveDynamics: false)
        let stale = await router.dispatchIntentFromNative(req("intent.apply", 3, ["intent": .object(draft)]), edit: edit)
        #expect(!stale.ok)
        let first = await router.dispatchIntentFromNative(req("intent.apply", 4, ["intent": .object(draft)]), edit: edit)
        try #require(first.ok, "\(String(describing: first.error))")
        let bound = try await db.projectIntent(projectID: pid)
        let refID = try #require(bound.intent["referenceId"]?.string)
        let again = await router.dispatchIntentFromNative(req("intent.apply", 5, ["intent": bound.intent]), edit: edit)
        try #require(again.ok, "\(String(describing: again.error))")
        let same = try await db.projectIntent(projectID: pid)
        #expect(same.revision == 6 && same.intent["referenceId"] == .string(refID))
        let count = try await db.query("SELECT COUNT(*) FROM assets WHERE project_id=?", params: [.text(pid)])
        #expect(count == [[.int(2)]])
        let replacementToken = await router.securityStore.stageReferenceURL(replacement)
        let changed = await router.dispatchIntentFromNative(req("intent.apply", 6, ["intent": same.intent]),
            edit: .reference(fileToken: replacementToken, preserveDynamics: false))
        await router.securityStore.finishReferenceURL(replacementToken, committed: changed.ok)
        try #require(changed.ok, "\(String(describing: changed.error))")
        let replaced = try await db.projectIntent(projectID: pid)
        let active = try #require(replaced.intent["referenceId"]?.string)
        #expect(active != refID && replaced.revision == 7)
        let inspected = await router.dispatch(IPCRequestEnvelope(command: "project.inspect", projectId: pid, jsonPayload: ["projectId": .string(pid)]))
        let savedGraph = try #require(inspected.result?["graphJson"])
        try await MainActor.run {
            let state = StudioUIState()
            try state.hydrateLiveProject(id: pid, name: "QA", graphJSON: savedGraph)
            #expect(state.liveTracks.count == 1 && state.liveTracks.first?.offsetFrames == 4800)
            #expect(state.liveEffects.first { $0.id == eq }?.targetId == master)
            #expect(state.liveEffects.first { $0.id == eq }?.mode == "off")
            #expect(state.liveProjectPluginPolicy == "manual" && state.savedProcessingIntensity == 35)
            #expect(state.savedReferencePath == replacement.path && state.savedReferenceStrength == 61)
            #expect(!state.savedReferencePreserveDynamics)
            state.clearLiveProject()
            #expect(state.liveReferencePath == nil && state.savedReferencePath == nil)
            let player = AudioPlayerService()
            try player.loadFiles(originalURL: source, processedURL: ref)
            player.setSelectionLoop(400...1200)
            try player.loadFiles(originalURL: nil, processedURL: nil)
            #expect(player.lastMeter.totalFrames == 0 && !player.isPlaying)
        }
        let enabled = await router.dispatchIntentFromNative(req("intent.apply", replaced.revision, ["intent": replaced.intent]),
            edit: .advanced(policy: "manual", modes: [eq: "manual"]))
        try #require(enabled.ok)
        let gain = BackendTestFixtures.effectID("gain", target: tid)
        let revision = try await db.projectIntent(projectID: pid).revision
        let manual = await router.dispatch(req("effect.setMode", revision, ["effectId": .string(gain), "mode": .string("manual")]))
        try #require(manual.ok, "\(String(describing: manual.error))")
        for (index, value) in [-3, 0].enumerated() {
            let rev = revision + 1 + index
            let point: JSONValue = .object(["frame": .integer(Int64(index * 48000)), "value": .integer(Int64(value)), "locked": .bool(false)])
            let edit = req("automation.edit", rev, ["laneId": .string("monitor-gain"), "operation": .string("add"), "point": point])
            let outcome = await router.dispatchAutomationFromNative(edit, context: NativeAutomationEditContext(
                projectID: pid, expectedRevision: rev, effectID: gain, targetParam: "gain.db", interpolation: "linear", smoothingMs: 2000))
            try #require(outcome.ok, "\(String(describing: outcome.error))")
        }
        let final = try await db.projectIntent(projectID: pid)
        let missingIntent = await router.dispatch(req("processing.preview", final.revision, [:]))
        #expect(!missingIntent.ok)
        var selectedPCM: [[Float]] = []
        let region: JSONValue = .object(["startFrame": .integer(24000), "endFrame": .integer(48000)])
        for (payload, frames) in [(["intent": final.intent, "region": region], 24000), (["intent": final.intent], 76800)] {
            let preview = await router.dispatch(req("processing.preview", final.revision, payload))
            try #require(preview.ok, "\(String(describing: preview.error))")
            let path = try #require(preview.result?["previewPath"])
            let file = try AVAudioFile(forReading: URL(fileURLWithPath: path))
            #expect(file.length == Int64(frames))
            let pair = try #require(preview.previewPair)
            for (index, url) in [pair.baseline, pair.processed].enumerated() {
                let input = try AVAudioFile(forReading: url)
                let pcm = try #require(AVAudioPCMBuffer(pcmFormat: input.processingFormat, frameCapacity: 24000))
                if payload["region"] == nil { input.framePosition = 24000 }
                try input.read(into: pcm)
                try #require(pcm.frameLength == 24000 && pcm.format.channelCount == 2)
                let samples = [0, 1].flatMap { Array(UnsafeBufferPointer(start: pcm.floatChannelData![$0], count: 24000)) }
                #expect(samples.allSatisfy { $0.isFinite } && samples.contains { abs($0) > 0.001 })
                if payload["region"] != nil { selectedPCM.append(samples) }
                else {
                    let delta = zip(selectedPCM[index], samples).map { abs($0 - $1) }.max() ?? 1
                    print("Preview \(index == 0 ? "A" : "B") vs full interval [24000,48000): maxPCMDelta=\(delta)")
                    #expect(delta < 0.00001)
                }
            }
            try await MainActor.run {
                let player = AudioPlayerService()
                try player.loadFiles(originalURL: source, processedURL: nil)
                try player.loadPreview(response: preview, projectID: pid, revision: final.revision, sampleRate: 48000,
                    startFrame: payload["region"]?["startFrame"]?.integer ?? 0, endFrame: payload["region"]?["endFrame"]?.integer)
                #expect(player.lastMeter.totalFrames == Int64(frames))
                let half = Int64(frames) / 2
                try player.seek(toFrame: half)
                player.selectAB(.original)
                // Offset belongs to the rendered dry mix; never apply it a second time in the player.
                #expect(player.previewSegment(.original, at: half)?.start == half)
                player.selectAB(.processed)
                #expect(player.previewSegment(.processed, at: half)?.start == half)
                #expect(player.lastMeter.currentFrame == half)
                player.exitPreview()
                #expect(player.lastMeter.totalFrames == 72000)
            }
        }
        let start = await router.dispatch(req("processing.start", final.revision, ["intent": final.intent]))
        try #require(start.ok, "\(String(describing: start.error))")
        let job = try #require(start.result?["jobId"])
        let completed = try await proc.waitForJob(job, projectID: pid, timeout: 45)
        try #require(completed.ok, "\(String(describing: completed.error))")
        let version = try #require(completed.result?["versionId"])
        let destination = tmp.appendingPathComponent("result.mp3")
        let export = await router.dispatch(try await BackendTestFixtures.reviewedExport(router: router, db: db, projectID: pid, versionID: version, destination: destination))
        #expect(export.ok && FileManager.default.fileExists(atPath: destination.path))
        let frozen = try await db.scopedVersion(versionID: version, projectID: pid)
        let snapshots = try await db.query("SELECT document FROM snapshots WHERE hash=?", params: [.text(frozen.hash)])
        guard case .text(let raw) = snapshots.first?.first else { throw DatabaseError.scopeMismatch }
        let snapshot = try JSONValue.decode(Data(raw.utf8))
        #expect(snapshot["effects"]?.array?.contains { $0["id"] == .string(eq) && $0["mode"] == .string("manual") } == true)
        let lane = try #require(snapshot["automation"]?.array?.first { $0["effectId"] == .string(gain) })
        #expect(lane["targetParam"] == .string("gain.db") && lane["points"]?.array?.count == 2)
        #expect(lane["smoothingMs"]?.number == 2000)
        let qc = try await db.query("SELECT json_extract(document,'$.overall') FROM qc_reports WHERE version_id=?", params: [.text(version)])
        let warnings = try await db.query("""
            SELECT json_extract(g.value,'$.id'), json_extract(g.value,'$.detail')
            FROM qc_reports q, json_each(q.document,'$.gates') g
            WHERE q.version_id=? AND json_extract(g.value,'$.status')='WARN'
            """, params: [.text(version)])
        print("Measured QC warning details:", warnings)
        let bytes = try Data(contentsOf: destination).count
        #expect(bytes > 0)
        print("Linked automation: \(final.revision), 2 points, 2000 ms; QC: \(qc); MP3 bytes: \(bytes); snapshot: \(frozen.hash)")
        let ids = Set(snapshot["assets"]?.array?.compactMap { $0["id"]?.string } ?? [])
        #expect(ids.count == 2 && ids.contains(active) && !ids.contains(refID))
        let history = try await db.projectIntent(projectID: pid)
        var separate = try #require(final.intent.object)
        separate["task"] = .string("separate_only")
        let mode = await router.dispatch(req("intent.apply", history.revision, ["intent": .object(separate)]))
        try #require(mode.ok, "\(String(describing: mode.error))")
        let selected = try await db.projectIntent(projectID: pid)
        #expect(selected.intent["task"] == .string("separate_only"))
        let hash = try await db.versionRestoreConfirmationHash(versionID: version, projectID: pid, expectedRevision: selected.revision)
        let confirmation = await router.securityStore.registerConfirmation(action: "version.restore", entityID: version, contentHash: hash)
        let restored = await router.dispatch(req("version.restore", selected.revision, [
            "versionId": .string(version), "confirmationToken": .string(confirmation)]))
        try #require(restored.ok, "\(String(describing: restored.error))")
        let restoredIntent = try await db.projectIntent(projectID: pid)
        #expect(restoredIntent.intent["referenceId"] == .string(active))
        #expect(restoredIntent.intent["task"] == final.intent["task"])
        _ = try await db.moveDraftHistory(projectID: pid, expectedRevision: restoredIntent.revision, redo: false)
        let back = try await db.projectIntent(projectID: pid)
        #expect(back.intent["task"] == .string("separate_only"))
        _ = try await db.moveDraftHistory(projectID: pid, expectedRevision: back.revision, redo: true)
        let forward = try await db.projectIntent(projectID: pid)
        #expect(forward.intent == restoredIntent.intent)
        let current = try await db.scopedVersion(versionID: version, projectID: pid)
        #expect(current.hash == frozen.hash && current.document == frozen.document)
        let files = try await db.verifiedVersionAudioOutputs(versionID: version, projectID: pid)
        let mix = try #require(files.original)
        let masterPath = try #require(files.processed)
        let monitorURLs = [source, URL(fileURLWithPath: mix), URL(fileURLWithPath: masterPath), destination]
        let monitorHashes = try monitorURLs.map { try CanonicalJSON.sha256Hex(fileAt: $0) }
        let monitorArchive = try await db.projectArchive(projectID: pid).json()
        let monitor = await MainActor.run { AudioPlayerService() }
        let measurementRequest = try await MainActor.run {
            try monitor.loadFiles(originalURL: URL(fileURLWithPath: mix), processedURL: URL(fileURLWithPath: masterPath))
            return try #require(monitor.beginLoudnessMeasurement())
        }
        let measured = try await bridge.measurePlaybackPair(measurementRequest, projectID: pid, versionID: version)
        await MainActor.run {
            monitor.finishLoudnessMeasurement(measurementRequest, result: measured)
            for enabled in [true,false,true] { monitor.selectMatchedAB(.processed, enabled: enabled) }
        }
        #expect(try monitorURLs.map { try CanonicalJSON.sha256Hex(fileAt: $0) } == monitorHashes)
        #expect(try await db.projectArchive(projectID: pid).json() == monitorArchive)
        print("MONITOR_IMMUTABILITY_OK source mix master export revision", forward.revision, "measurement", measured.reason ?? "ready")
        try await MainActor.run {
            let player = AudioPlayerService()
            try player.loadFiles(originalURL: URL(fileURLWithPath: mix), processedURL: URL(fileURLWithPath: masterPath))
            #expect(player.lastMeter.totalFrames == 76800 && player.previewProjectID == nil)
            try player.seek(toFrame: 38400)
            player.selectAB(.original)
            player.selectAB(.processed)
            #expect(player.lastMeter.currentFrame == 38400)
        }
        let hashes = try [source, ref, replacement].map { try CanonicalJSON.sha256Hex(fileAt: $0) }
        #expect(hashes == originals)
        try await proc.shutdown()
        await bridge.stopWorker()
    }
}
