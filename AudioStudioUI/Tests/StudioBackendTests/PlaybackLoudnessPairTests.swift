import AVFoundation
import Foundation
import Testing
import StudioFixtures
@testable import StudioBackend

@MainActor
struct PlaybackLoudnessPairTests {
    @Test func nativeMonitorAttenuatesActualPCMAndToggleDoesNotSeek() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let a = root.appendingPathComponent("A.wav"), b = root.appendingPathComponent("B.wav")
        try BackendTestFixtures.writeProgram(to: a, seconds: 1, seed: 42)
        try BackendTestFixtures.writeProgram(to: b, seconds: 1, seed: 42)
        // Each render uses a fresh engine so a prior crossfade cannot affect the measurement.
        func render(gain: Double) async throws -> [Float] {
            let engine = AVAudioEngine()
            let playback = AudioPlayerService(engine: engine)
            try playback.loadFiles(originalURL: a, processedURL: b)
            let request = try #require(playback.beginLoudnessMeasurement())
            playback.finishLoudnessMeasurement(request, result: .init(gainA: gain, gainB: 0, reason: nil, sourceHashes: try [a,b].map { try CanonicalJSON.sha256Hex(fileAt: $0) }))
            playback.selectMatchedAB(.original, enabled: true)
            let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2))
            try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 1024)
            defer { playback.stop(); engine.disableManualRenderingMode() }
            let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1024))
            try playback.seek(toFrame: 12000)
            try playback.play()
            #expect(playback.matchingGains.a == 0)
            let verification = try #require(playback.beginLoudnessMeasurement())
            #expect(verification.isVerification)
            playback.finishLoudnessMeasurement(verification, result: try #require(verification.cachedMeasurement))
            // Offline rendering advances the audio unit's gain ramp in frames;
            // yielding also lets the live crossfade complete under concurrent tests.
            for _ in 0..<20 {
                try #require(try engine.renderOffline(1024, to: buffer) == .success)
                try await Task.sleep(for: .milliseconds(10))
            }
            #expect(playback.matchingGains.a == gain)
            try #require(try engine.renderOffline(1024, to: buffer) == .success)
            playback.selectMatchedAB(.original, enabled: false, timeSync: false)
            #expect(playback.lastMeter.currentFrame >= 12000)
            return Array(UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength)))
        }
        let unity = try await render(gain: 0)
        let attenuated = try await render(gain: -6)
        let scale = Float(pow(10, -6.0 / 20))
        #expect(zip(unity, attenuated).map { abs($1 - $0 * scale) }.max()! < 0.00001)
        #expect(unity.contains { abs($0) > 0.001 })
    }

    @Test func verifiedLegacyVersionAndPreviewMeasureWithoutDatabaseMutation() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let db = try DatabaseStore(dbURL: root.appendingPathComponent("test.sqlite"))
        let router = try IPCCommandRouter(db: db, backupDirectory: root.appendingPathComponent("backups"))
        let bridge = AudioEngineBridge(db: db)
        let created = await router.dispatch(IPCRequestEnvelope(command: "project.create", projectId: "P", idempotencyKey: "create",
            jsonPayload: ["name": .string("Pair QA"), "type": .string("multitrack")]))
        try #require(created.ok)
        let artifacts = await db.artifactsRootURL()
        try FileManager.default.createDirectory(at: artifacts, withIntermediateDirectories: true)
        let a = artifacts.appendingPathComponent("A.wav"), b = artifacts.appendingPathComponent("B.wav")
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2))
        for (url, amplitude) in [(a, Float(0.1)), (b, Float(0.2))] {
            let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 48000))
            buffer.frameLength = 48000
            for channel in 0..<2 { for frame in 0..<48000 {
                buffer.floatChannelData![channel][frame] = amplitude * sin(Float(frame) * 2 * .pi * 440 / 48000)
            } }
            try AVAudioFile(forWriting: url, settings: format.settings).write(from: buffer)
        }
        let hashes = try [a,b].map { try CanonicalJSON.sha256Hex(fileAt: $0) }
        let snapshot = String(repeating: "a", count: 64)
        let document = try CanonicalJSON.serialize(["version": ["id": "old", "projectId": "P", "snapshotHash": snapshot,
            "task": "mix_master", "outputs": [["type": "mix", "artifactId": "A", "sha256": hashes[0]],
                                              ["type": "master", "artifactId": "B", "sha256": hashes[1]]]]])
        try await db.executeBatch([
            ("INSERT INTO snapshots(hash,project_id,revision,document) VALUES(?,'P',0,'{}')", [.text(snapshot)]),
            ("INSERT INTO render_versions(id,project_id,snapshot_hash,parent_id,document) VALUES('old','P',?,NULL,?)", [.text(snapshot), .text(document)]),
            ("INSERT INTO artifacts(id,sha256,relative_path,kind,bytes,state) VALUES('A',?,'A.wav','mix',100,'ready')", [.text(hashes[0])]),
            ("INSERT INTO artifacts(id,sha256,relative_path,kind,bytes,state) VALUES('B',?,'B.wav','master',100,'ready')", [.text(hashes[1])]),
            ("INSERT INTO version_artifacts VALUES('old','A','mix')", []),
            ("INSERT INTO version_artifacts VALUES('old','B','master')", [])])
        let before = try await db.projectArchive(projectID: "P").json()
        let player = AudioPlayerService()
        try player.loadFiles(originalURL: a, processedURL: b)
        let fullRequest = try #require(player.beginLoudnessMeasurement())
        let overBudget = try await bridge.measurePlaybackPair(fullRequest, projectID: "P", versionID: "old", memoryBudgetBytes: 1)
        #expect(overBudget.reason != nil && overBudget.gainA == 0 && overBudget.gainB == 0)
        let measured = try await bridge.measurePlaybackPair(fullRequest, projectID: "P", versionID: "old")
        #expect(measured.reason == nil && abs(measured.gainB + 6.0206) < 0.001 && measured.gainA == 0)
        player.selectMatchedAB(.processed, enabled: true)
        player.finishLoudnessMeasurement(fullRequest, result: measured)
        for enabled in [false,true,false,true] {
            player.selectMatchedAB(.original, enabled: enabled)
            if enabled {
                #expect(player.matchingGains.b == 0)
                let verification = try #require(player.beginLoudnessMeasurement())
                player.finishLoudnessMeasurement(verification, result: await bridge.verifyPlaybackPair(verification))
            }
        }
        var legacy = IPCRequestEnvelope(command: "playback.selectAB", jsonPayload: ["side": .string("B"), "loudnessMatchDB": .number(8)])
        // Native-only preference is never encoded or persisted in an IPC receipt.
        legacy.nativeLoudnessMatching = true
        let encoded = try JSONEncoder().encode(legacy)
        #expect(!String(decoding: encoded, as: UTF8.self).contains("nativeLoudnessMatching"))
        let queue = QueueManager(db: db, resourceManager: ResourceManager(), fsm: try StateMachineEngine())
        await queue.registerPlaybackAndQueueHandlers(on: router, player: player)
        let selected = await router.dispatch(legacy)
        #expect(selected.ok && player.matchingGains.b < -6 && player.usesNativeMatching)
        var previewResponse = IPCResponseEnvelope.success(requestId: "preview", result: ["snapshotHash": snapshot, "previewPath": b.path])
        previewResponse.previewPair = .init(project: "P", revision: 0, snapshotHash: snapshot, start: 24000,
            frames: 48000, rate: 48000, baseline: a, processed: b, baselineHash: hashes[0], processedHash: hashes[1])
        try player.loadPreview(response: previewResponse, projectID: "P", revision: 0, sampleRate: 48000, startFrame: 24000, endFrame: 72000)
        let preview = try #require(player.beginLoudnessMeasurement())
        let excerpt = try await bridge.measurePlaybackPair(preview, projectID: "P", versionID: nil)
        #expect(excerpt.reason == nil && abs(excerpt.gainB + 6.0206) < 0.001)
        player.exitPreview()
        #expect(player.matchingGains.b == 0)
        let restored = try #require(player.beginLoudnessMeasurement())
        player.finishLoudnessMeasurement(restored, result: await bridge.verifyPlaybackPair(restored))
        #expect(player.matchingGains.b < -6)
        #expect(try await db.projectArchive(projectID: "P").json() == before)
        #expect(try [a,b].map { try CanonicalJSON.sha256Hex(fileAt: $0) } == hashes)
        let badRequest = try #require({ () -> PlaybackLoudnessRequest? in
            try player.loadFiles(originalURL: a, processedURL: b)
            return player.beginLoudnessMeasurement()
        }())
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(10)], ofItemAtPath: b.path)
        do { _ = try await bridge.measurePlaybackPair(badRequest, projectID: "P", versionID: "old"); Issue.record("Accepted changed file identity") }
        catch { }
        await bridge.stopWorker()
        print("PAIR_BRIDGE_OK legacy-version preview read-only", measured.gainA, measured.gainB, "DB", (await db.dbURL).path)
    }

    @Test func nativeGainsStayWithPairAndDoNotMoveClockOrWriteAudio() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let a = root.appendingPathComponent("A.wav"), b = root.appendingPathComponent("B.wav")
        try BackendTestFixtures.writeProgram(to: a, seconds: 1, seed: 42)
        try BackendTestFixtures.writeProgram(to: b, seconds: 1, seed: 123)
        let before = try [a,b].map { try CanonicalJSON.sha256Hex(fileAt: $0) }
        let player = AudioPlayerService()
        try player.loadFiles(originalURL: a, processedURL: b)
        player.selectMatchedAB(.original, enabled: true)
        #expect(player.matchingGains.a == 0 && player.matchingGains.b == 0)
        let request = try #require(player.beginLoudnessMeasurement())
        #expect(player.loudnessStatus == "measuring")
        player.selectMatchedAB(.processed, enabled: false)
        player.finishLoudnessMeasurement(request, result: .init(gainA: -6, gainB: 0, reason: nil, sourceHashes: before))
        #expect(player.matchingGains.a == 0 && player.matchingGains.b == 0)
        player.selectMatchedAB(.original, enabled: true)
        #expect(player.matchingGains.a == 0)
        let enabledRequest = try #require(player.beginLoudnessMeasurement())
        player.finishLoudnessMeasurement(enabledRequest, result: try #require(enabledRequest.cachedMeasurement))
        #expect(player.matchingGains.a == -6 && player.matchingGains.b == 0)
        try player.seek(toFrame: 12000)
        player.setSelectionLoop(6000...18000)
        let clock = player.lastMeter.currentFrame, generation = player.fileGeneration
        player.selectMatchedAB(.processed, enabled: true, timeSync: true)
        #expect(player.lastMeter.currentFrame == clock && player.fileGeneration == generation)
        #expect(player.matchingGains.a == -6 && player.matchingGains.b == 0)
        try player.loadPreview(originalURL: a, processedURL: b, projectID: "P", sampleRate: 48000,
                               startFrame: 0, endFrame: 48000, originalOffsetFrames: 0)
        let preview = try #require(player.beginLoudnessMeasurement())
        player.finishLoudnessMeasurement(preview, result: .init(gainA: 0, gainB: -3, reason: nil, sourceHashes: before))
        #expect(player.matchingGains.b == -3)
        try player.setAuditionSource(a, trackID: "solo")
        #expect(player.matchingGains.b == -3)
        player.exitPreview()
        #expect(player.matchingGains.a == 0 && player.matchingGains.b == 0)
        try player.setAuditionSource(nil)
        #expect(player.matchingGains.a == 0)
        let returned = try #require(player.beginLoudnessMeasurement())
        player.finishLoudnessMeasurement(returned, result: try #require(returned.cachedMeasurement))
        #expect(player.matchingGains.a == -6 && player.matchingGains.b == 0)
        try player.loadFiles(originalURL: a, processedURL: b)
        let next = try #require(player.beginLoudnessMeasurement())
        player.finishLoudnessMeasurement(request, result: .init(gainA: 0, gainB: -9, reason: nil, sourceHashes: before))
        #expect(player.loudnessStatus == "measuring" && player.matchingGains.b == 0)
        player.cancelLoudnessMeasurement(next)
        player.finishLoudnessMeasurement(next, result: .init(gainA: 0, gainB: -9, reason: nil, sourceHashes: before))
        #expect(player.loudnessStatus == "pending")
        let retry = try #require(player.beginLoudnessMeasurement())
        player.finishLoudnessMeasurement(retry, result: .init(gainA: 1, gainB: 0, reason: nil, sourceHashes: before))
        #expect(player.loudnessStatus == "unavailable" && player.matchingGains.a == 0)
        #expect(try [a,b].map { try CanonicalJSON.sha256Hex(fileAt: $0) } == before)
        player.selectAB(.processed, loudnessMatchDB: -4)
        #expect(player.matchingGains.b == -4 && !player.usesNativeMatching)
        try player.loadFiles(originalURL: nil, processedURL: b)
        player.selectMatchedAB(.processed, enabled: true)
        #expect(player.loudnessStatus == "unavailable" && player.matchingGains.b == 0)
    }

    @Test func rangeReasonReachesLocalizedStatusWithoutChangingAudio() async throws {
        let base = ProcessInfo.processInfo.environment["AUTOMIX_QA_ROOT"].map { URL(fileURLWithPath: $0) }
            ?? FileManager.default.temporaryDirectory
        let root = base.appendingPathComponent("range-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let a = root.appendingPathComponent("A.wav"), b = root.appendingPathComponent("B.wav")
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2))
        for (url, amplitude) in [(a, Float(0.001)), (b, Float(0.1))] {
            let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 48000))
            buffer.frameLength = 48000
            for channel in 0..<2 { for frame in 0..<48000 {
                buffer.floatChannelData![channel][frame] = amplitude * sin(Float(frame) * 2 * .pi * 440 / 48000)
            } }
            try AVAudioFile(forWriting: url, settings: format.settings).write(from: buffer)
        }
        let hashes = try [a,b].map { try CanonicalJSON.sha256Hex(fileAt: $0) }
        let snapshot = String(repeating: "a", count: 64)
        var response = IPCResponseEnvelope.success(requestId: "range", result: ["snapshotHash": snapshot, "previewPath": b.path])
        response.previewPair = .init(project: "P", revision: 0, snapshotHash: snapshot, start: 0,
            frames: 48000, rate: 48000, baseline: a, processed: b, baselineHash: hashes[0], processedHash: hashes[1])
        let player = AudioPlayerService()
        try player.loadPreview(response: response, projectID: "P", revision: 0, sampleRate: 48000, startFrame: 0, endFrame: 48000)
        player.selectMatchedAB(.processed, enabled: true)
        let request = try #require(player.beginLoudnessMeasurement())
        let db = try DatabaseStore(dbURL: root.appendingPathComponent("studio.sqlite"))
        let router = try IPCCommandRouter(db: db, backupDirectory: root.appendingPathComponent("backups"))
        let created = await router.dispatch(IPCRequestEnvelope(command: "project.create", projectId: "P", idempotencyKey: "create-range",
            jsonPayload: ["name": .string("Range QA"), "type": .string("multitrack")]))
        try #require(created.ok)
        let before = try await db.projectArchive(projectID: "P").json()
        let bridge = AudioEngineBridge(db: db)
        let result = try await bridge.measurePlaybackPair(request, projectID: "P", versionID: nil)
        await bridge.stopWorker()
        try #require(result.reason == "range")
        player.finishLoudnessMeasurement(request, result: result)
        let state = StudioUIState()
        state.liveLoudnessStatus = player.loudnessStatus
        state.liveLoudnessReason = player.loudnessReason
        #expect(state.liveLoudnessReason == "range")
        state.language = .vi
        #expect(state.loudnessStatusText == "Chênh lệch quá lớn để cân độ to an toàn.")
        state.language = .en
        #expect(state.loudnessStatusText == "The loudness difference exceeds the safe matching range.")
        #expect(player.loudnessStatus == "unavailable" && player.matchingGains.a == 0 && player.matchingGains.b == 0)
        #expect(player.beginLoudnessMeasurement() == nil)
        #expect(try [a,b].map { try CanonicalJSON.sha256Hex(fileAt: $0) } == hashes)
        #expect(try await db.projectArchive(projectID: "P").json() == before)
        #expect(try await db.query("PRAGMA integrity_check") == [[.text("ok")]])
        #expect(try await db.query("PRAGMA foreign_key_check").isEmpty)
        print("RANGE_REASON_OK worker", result.reason ?? "nil", "player", player.loudnessReason,
              "status", player.loudnessStatus, "gains", player.matchingGains, "DB", (await db.dbURL).path)
    }

    @Test func rangeReasonStaysWithItsPairAcrossMonitorTransitions() throws {
        let base = ProcessInfo.processInfo.environment["AUTOMIX_QA_ROOT"].map { URL(fileURLWithPath: $0) }
            ?? FileManager.default.temporaryDirectory
        let root = base.appendingPathComponent("range-pair-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let a = root.appendingPathComponent("A.wav"), b = root.appendingPathComponent("B.wav")
        try BackendTestFixtures.writeProgram(to: a, seconds: 1, seed: 1)
        try BackendTestFixtures.writeProgram(to: b, seconds: 1, seed: 2)
        let player = AudioPlayerService()
        try player.loadFiles(originalURL: a, processedURL: b)
        player.selectMatchedAB(.processed, enabled: true)
        player.finishLoudnessMeasurement(try #require(player.beginLoudnessMeasurement()),
            result: .init(gainA: 0, gainB: 0, reason: "range"))
        try player.seek(toFrame: 12000)
        let generation = player.fileGeneration, clock = player.lastMeter.currentFrame
        let state = StudioUIState()
        for enabled in [false,true] {
            player.selectMatchedAB(.processed, enabled: enabled)
            state.isLoudnessMatched = enabled
            state.liveLoudnessStatus = player.loudnessStatus; state.liveLoudnessReason = player.loudnessReason
            #expect(state.loudnessStatusText == (enabled ? "Chênh lệch quá lớn để cân độ to an toàn." : "Đã tắt cân độ to"))
            #expect(player.loudnessStatus == "unavailable" && player.loudnessReason == "range")
            #expect(player.matchingGains.a == 0 && player.matchingGains.b == 0)
            #expect(player.beginLoudnessMeasurement() == nil)
            #expect(player.fileGeneration == generation && player.lastMeter.currentFrame == clock)
        }
        try player.loadPreview(originalURL: a, processedURL: b, projectID: "P", sampleRate: 48000,
            startFrame: 0, endFrame: 48000, originalOffsetFrames: 0)
        #expect(player.loudnessStatus == "pending" && player.loudnessReason == "unmeasured")
        player.finishLoudnessMeasurement(try #require(player.beginLoudnessMeasurement()), result: .unavailable)
        #expect(player.loudnessStatus == "unavailable" && player.loudnessReason == "unmeasured")
        player.exitPreview()
        #expect(player.loudnessReason == "range")
        try player.setAuditionSource(a, trackID: "solo")
        #expect(player.loudnessStatus == "unavailable" && player.loudnessReason == "solo")
        #expect(player.matchingGains.a == 0 && player.matchingGains.b == 0)
        try player.setAuditionSource(nil)
        #expect(player.loudnessReason == "range" && player.beginLoudnessMeasurement() == nil)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(10)], ofItemAtPath: b.path)
        player.selectMatchedAB(.processed, enabled: true)
        #expect(player.loudnessStatus == "unavailable" && player.loudnessReason == "unmeasured")
        #expect(player.matchingGains.a == 0 && player.matchingGains.b == 0)
        #expect(player.beginLoudnessMeasurement() == nil)
        print("RANGE_PAIR_LIFECYCLE_OK toggle preview solo identity-change")
    }

    @Test func obsoleteResultsCannotReplaceRangeReason() throws {
        let base = ProcessInfo.processInfo.environment["AUTOMIX_QA_ROOT"].map { URL(fileURLWithPath: $0) }
            ?? FileManager.default.temporaryDirectory
        let root = base.appendingPathComponent("range-stale-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let a = root.appendingPathComponent("A.wav"), b = root.appendingPathComponent("B.wav")
        try BackendTestFixtures.writeProgram(to: a, seconds: 1, seed: 1)
        try BackendTestFixtures.writeProgram(to: b, seconds: 1, seed: 2)
        let player = AudioPlayerService()
        try player.loadFiles(originalURL: a, processedURL: b)
        player.selectMatchedAB(.processed, enabled: true)
        let old = try #require(player.beginLoudnessMeasurement())
        let refused = PlaybackLoudnessMeasurement(gainA: 0, gainB: 0, reason: "range")
        player.finishLoudnessMeasurement(old, result: refused)
        try player.loadFiles(originalURL: a, processedURL: b)
        let generation = player.fileGeneration
        player.finishLoudnessMeasurement(old, result: refused)
        #expect(player.loudnessStatus == "pending" && player.loudnessReason == "unmeasured")
        let cancelled = try #require(player.beginLoudnessMeasurement())
        player.cancelLoudnessMeasurement(cancelled)
        player.finishLoudnessMeasurement(cancelled, result: refused)
        #expect(player.loudnessStatus == "pending" && player.loudnessReason == "unmeasured")
        let current = try #require(player.beginLoudnessMeasurement())
        player.finishLoudnessMeasurement(current, result: refused)
        player.finishLoudnessMeasurement(cancelled, result: .unavailable)
        #expect(player.loudnessStatus == "unavailable" && player.loudnessReason == "range")
        #expect(player.fileGeneration == generation && player.beginLoudnessMeasurement() == nil)
        #expect(player.matchingGains.a == 0 && player.matchingGains.b == 0)
        print("RANGE_STALE_RESULTS_OK old-pair cancelled late-result")
    }

    @Test func changedFileInvalidatesReadyMeasurement() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let a = root.appendingPathComponent("A.wav"), b = root.appendingPathComponent("B.wav")
        try BackendTestFixtures.writeProgram(to: a, seconds: 1, seed: 1)
        try BackendTestFixtures.writeProgram(to: b, seconds: 1, seed: 2)
        let before = try [a,b].map { try CanonicalJSON.sha256Hex(fileAt: $0) }
        let player = AudioPlayerService()
        try player.loadFiles(originalURL: a, processedURL: b)
        player.selectMatchedAB(.processed, enabled: true)
        let request = try #require(player.beginLoudnessMeasurement())
        player.finishLoudnessMeasurement(request, result: .init(gainA: 0, gainB: -6, reason: nil, sourceHashes: before))
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(10)], ofItemAtPath: b.path)
        #expect(player.beginLoudnessMeasurement() == nil)
        #expect(player.loudnessStatus == "unavailable" && player.matchingGains.b == 0)
    }
}
