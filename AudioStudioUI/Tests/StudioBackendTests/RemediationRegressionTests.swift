import AVFoundation
import Foundation
import StudioFixtures
import XCTest
@testable import StudioBackend

final class RemediationRegressionTests: XCTestCase {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("automix-rem-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func writeWav(to url: URL, freq: Double = 440.0, frames: Int = 12000, sr: Double = 48000) throws {
        let fmt = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sr, channels: 2, interleaved: false)!
        let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(frames))!
        buf.frameLength = AVAudioFrameCount(frames)
        for ch in 0..<2 {
            let ptr = buf.floatChannelData![ch]
            for i in 0..<frames { ptr[i] = Float(0.25 * sin(2.0 * Double.pi * freq * Double(i) / sr)) }
        }
        let file = try AVAudioFile(forWriting: url, settings: fmt.settings)
        try file.write(from: buf)
    }

    private func setupStack(in dir: URL) async throws -> (DatabaseStore, IPCCommandRouter, AudioEngineBridge, ProcessingExportCoordinator, PluginCoordinator) {
        let db = try DatabaseStore(dbURL: dir.appendingPathComponent("studio.sqlite"))
        let router = try IPCCommandRouter(db: db, backupDirectory: dir.appendingPathComponent("backups", isDirectory: true))
        let bridge = AudioEngineBridge(db: db)
        let proc = try ProcessingExportCoordinator(db: db, bridge: bridge)
        let plugins = PluginCoordinator(db: db, bridge: bridge)
        await bridge.registerHandlers(on: router)
        await proc.registerHandlers(on: router)
        await plugins.registerHandlers(on: router)
        return (db, router, bridge, proc, plugins)
    }

    func testExternalPluginSnapshotV2PinLocksAndConfirmation() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let (db, router, _, _, _) = try await setupStack(in: dir)

        let wav = dir.appendingPathComponent("vocal.wav")
        try writeWav(to: wav)
        let cResp = await router.dispatch(IPCRequestEnvelope(command: "project.create", idempotencyKey: UUID().uuidString, jsonPayload: ["name": .string("P1"), "type": .string("beat_vocal")]))
        let pid = try XCTUnwrap(cResp.result?["projectId"])
        let fTok = await router.securityStore.registerURL(wav)
        let iResp = await router.dispatch(IPCRequestEnvelope(command: "asset.import", projectId: pid, expectedRevision: 0, idempotencyKey: UUID().uuidString, jsonPayload: ["fileTokens": .array([.string(fTok)]), "policy": .string("same_song"), "duplicatePolicy": .string("skip")]))
        XCTAssertTrue(iResp.ok)
        var rev = Int(iResp.result?["revision"] ?? "1") ?? 1
        let trackRows = try await db.query("SELECT id FROM tracks WHERE project_id=?", params: [.text(pid)])
        guard case .text(let tid) = trackRows.first?.first else { return XCTFail("Missing track") }

        // Seed plugin catalog + installation
        let fp = String(repeating: "a", count: 64)
        try await db.executeBatch([
            ("INSERT INTO plugin_catalog(plugin_id, identity_key, format, native_id, document) VALUES ('plg-1','VST3:Demo','VST3','/tmp/Demo.vst3','{}')", []),
            ("INSERT INTO plugin_installations(installation_id, plugin_id, locator_token, fingerprint, availability, support, policy, scan_state, quarantined, revision, document) VALUES ('inst-1','plg-1','/tmp/Demo.vst3',?,'present','manual','manual_only','completed',0,3,'{}')", [.text(fp)]),
        ])

        // plugin.list must return revision
        let listResp = await router.dispatch(IPCRequestEnvelope(command: "plugin.list", jsonPayload: ["query": .string(""), "filter": .string("all"), "cursor": .null, "limit": .integer(200)]))
        XCTAssertTrue(listResp.ok)
        XCTAssertTrue((listResp.result?["pluginsJson"] ?? "").contains("\"revision\":\"3\""))

        // mode == auto without verified profile/stateArtifact must be rejected
        let autoReject = await router.dispatch(IPCRequestEnvelope(command: "plugin.addEffect", projectId: pid, expectedRevision: rev, idempotencyKey: UUID().uuidString, jsonPayload: [
            "targetId": .string(tid), "installationId": .string("inst-1"), "capabilityId": .null, "mode": .string("auto"), "required": .bool(false), "insertIndex": .integer(0),
        ]))
        XCTAssertFalse(autoReject.ok)

        // mode == manual creates schema-valid external_plugin + snapshotV2
        let addResp = await router.dispatch(IPCRequestEnvelope(command: "plugin.addEffect", projectId: pid, expectedRevision: rev, idempotencyKey: UUID().uuidString, jsonPayload: [
            "targetId": .string(tid), "installationId": .string("inst-1"), "capabilityId": .null, "mode": .string("manual"), "required": .bool(false), "insertIndex": .integer(0),
        ]))
        XCTAssertTrue(addResp.ok, "addEffect failed: \(String(describing: addResp.error))")
        let eid = try XCTUnwrap(addResp.result?["effectId"])
        rev = Int(addResp.result?["revision"] ?? "\(rev)") ?? rev

        let setP = await router.dispatch(IPCRequestEnvelope(command: "plugin.setParams", projectId: pid, expectedRevision: rev, idempotencyKey: UUID().uuidString, jsonPayload: [
            "effectId": .string(eid), "values": .object(["0": .number(0.65)]),
        ]))
        XCTAssertTrue(setP.ok)
        rev = Int(setP.result?["revision"] ?? "\(rev)") ?? rev

        let archive = try await db.projectArchive(projectID: pid)
        let ctx = try await db.snapshotPluginContextAndModels(projectID: pid)
        let snap = try ProjectSnapshot.build(archive: archive, intentJSON: nil, pluginContext: ctx.pluginContext, verifiedModelPins: ctx.verifiedModelPins)
        let snapVal = try JSONValue.decode(Data(snap.json.utf8))
        XCTAssertEqual(snapVal["schemaVersion"], .integer(2))
        XCTAssertEqual(snap.pluginSources["inst-1"]?["locatorToken"], "/tmp/Demo.vst3")
        XCTAssertEqual(snapVal["effects"]?.array?.first?["pluginPin"]?["nativeParams"]?["0"], .number(0.65))

        // Lock effect and ensure plugin.setParams rejects locked writes
        let lockResp = await router.dispatch(IPCRequestEnvelope(command: "plugin.setLocks", projectId: pid, expectedRevision: rev, idempotencyKey: UUID().uuidString, jsonPayload: [
            "effectId": .string(eid), "locked": .bool(true), "required": .bool(true), "nativeParamLocks": .array([.string("0")]),
        ]))
        XCTAssertTrue(lockResp.ok)
        rev = Int(lockResp.result?["revision"] ?? "\(rev)") ?? rev
        let blockedWrite = await router.dispatch(IPCRequestEnvelope(command: "plugin.setParams", projectId: pid, expectedRevision: rev, idempotencyKey: UUID().uuidString, jsonPayload: [
            "effectId": .string(eid), "values": .object(["0": .number(0.1)]),
        ]))
        XCTAssertFalse(blockedWrite.ok)

        // plugin.removeEffect must reject random UUID and accept real securityStore token
        let badRemove = await router.dispatch(IPCRequestEnvelope(command: "plugin.removeEffect", projectId: pid, expectedRevision: rev, idempotencyKey: UUID().uuidString, jsonPayload: [
            "effectId": .string(eid), "confirmationToken": .string(UUID().uuidString),
        ]))
        XCTAssertFalse(badRemove.ok)
        let realTok = await router.securityStore.registerConfirmation(action: "plugin.removeEffect", entityID: eid, contentHash: pid)
        let okRemove = await router.dispatch(IPCRequestEnvelope(command: "plugin.removeEffect", projectId: pid, expectedRevision: rev, idempotencyKey: UUID().uuidString, jsonPayload: [
            "effectId": .string(eid), "confirmationToken": .string(realTok),
        ]))
        XCTAssertTrue(okRemove.ok)
    }

    func testProcessingPlanConsentCASAndAnalysisCancel() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let (db, router, bridge, _, _) = try await setupStack(in: dir)

        let wav = dir.appendingPathComponent("lead.wav")
        try writeWav(to: wav)
        let cResp = await router.dispatch(IPCRequestEnvelope(command: "project.create", idempotencyKey: UUID().uuidString, jsonPayload: ["name": .string("P2"), "type": .string("beat_vocal")]))
        let pid = try XCTUnwrap(cResp.result?["projectId"])
        let fTok = await router.securityStore.registerURL(wav)
        let iResp = await router.dispatch(IPCRequestEnvelope(command: "asset.import", projectId: pid, expectedRevision: 0, idempotencyKey: UUID().uuidString, jsonPayload: ["fileTokens": .array([.string(fTok)]), "policy": .string("same_song"), "duplicatePolicy": .string("skip")]))
        var rev = Int(iResp.result?["revision"] ?? "1") ?? 1

        // processing.plan must resolve asset path and succeed
        let curIntent = try await db.projectIntent(projectID: pid).intent
        let planResp = await router.dispatch(IPCRequestEnvelope(command: "processing.plan", projectId: pid, jsonPayload: ["intent": curIntent]))
        XCTAssertTrue(planResp.ok, "processing.plan failed: \(String(describing: planResp.error))")
        await bridge.stopWorker()

        // consent.set with stale revision must NOT poison securityStore
        let rows = try await db.query("SELECT t.id, a.sha256 FROM tracks t JOIN assets a ON a.id=t.asset_id WHERE t.project_id=?", params: [.text(pid)])
        guard let row = rows.first, case .text(let tid) = row[0], case .text(let sha) = row[1] else { return XCTFail("Missing track/asset") }
        let staleConsent = await router.dispatch(IPCRequestEnvelope(command: "consent.set", projectId: pid, expectedRevision: rev + 99, idempotencyKey: UUID().uuidString, jsonPayload: [
            "trackId": .string(tid), "kind": .string("pitch"), "region": .object(["startFrame": .integer(0), "endFrame": .integer(4000)]), "allowed": .bool(true), "sourceHash": .string(sha),
        ]))
        XCTAssertFalse(staleConsent.ok)
        let leaked = await router.securityStore.isAllowed(trackId: tid, kind: .pitch, sourceHash: sha)
        XCTAssertFalse(leaked)

        // Valid consent.set succeeds and merges even when intent has allowed:false entry
        let okConsent = await router.dispatch(IPCRequestEnvelope(command: "consent.set", projectId: pid, expectedRevision: rev, idempotencyKey: UUID().uuidString, jsonPayload: [
            "trackId": .string(tid), "kind": .string("pitch"), "region": .object(["startFrame": .integer(0), "endFrame": .integer(4000)]), "allowed": .bool(true), "sourceHash": .string(sha),
        ]))
        XCTAssertTrue(okConsent.ok)
        rev = Int(okConsent.result?["revision"] ?? "\(rev)") ?? rev
        let archive = try await db.projectArchive(projectID: pid)
        let intentWithFalse = try CanonicalJSON.serialize([
            "permissions": [["trackId": tid, "kind": "pitch", "region": ["startFrame": 0, "endFrame": 4000], "sourceHash": sha, "allowed": false]],
        ])
        let snap = try ProjectSnapshot.build(archive: archive, intentJSON: intentWithFalse)
        let snapVal = try JSONValue.decode(Data(snap.json.utf8))
        XCTAssertEqual(snapVal["intent"]?["permissions"]?.array?.first?["allowed"], .bool(true))

        // Analysis cancellation must not operate on a persisted render job.
        let enq = try await db.enqueueRender(IPCRequestEnvelope(command: "processing.start", projectId: pid, expectedRevision: rev, idempotencyKey: UUID().uuidString, jsonPayload: [:]), intentJSON: nil)
        let jid = try XCTUnwrap(enq.result?["jobId"])
        let can = await router.dispatch(IPCRequestEnvelope(command: "analysis.cancel", idempotencyKey: UUID().uuidString, jsonPayload: ["jobId": .string(jid)]))
        XCTAssertFalse(can.ok)
        let jobAfter = try await db.renderJob(jid)
        XCTAssertEqual(jobAfter.state, "queued")
    }

    func testStorageMoveRuntimeCheckQuitTokenAndRegistryMapper() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let (_, router, _, _, _) = try await setupStack(in: dir)

        let destDir = dir.appendingPathComponent("moved-projects", isDirectory: true)
        let dTok = await router.securityStore.registerURL(destDir)
        let pluralReject = await router.dispatch(IPCRequestEnvelope(command: "storage.move", expectedRevision: 0, idempotencyKey: UUID().uuidString, jsonPayload: ["kind": .string("projects"), "destinationToken": .string(dTok)]))
        XCTAssertFalse(pluralReject.ok)
        let singularOk = await router.dispatch(IPCRequestEnvelope(command: "storage.move", expectedRevision: 0, idempotencyKey: UUID().uuidString, jsonPayload: ["kind": .string("project"), "destinationToken": .string(dTok)]))
        XCTAssertTrue(singularOk.ok)

        for command in ["appUpdate.check", "runtime.install"] {
            let reply = await router.dispatch(IPCRequestEnvelope(command: command,
                idempotencyKey: UUID().uuidString, jsonPayload: [:]))
            XCTAssertTrue(reply.ok)
            XCTAssertEqual(reply.result?["command"], command)
            XCTAssertEqual(reply.result?["status"], "offline_manual_required")
        }
        let rt = await router.dispatch(IPCRequestEnvelope(command: "runtime.check", jsonPayload: [:]))
        XCTAssertTrue(rt.ok)
        XCTAssertNotNil(rt.result?["pluginvalReady"])

        let badQuit = await router.dispatch(IPCRequestEnvelope(command: "app.quitSafely", idempotencyKey: UUID().uuidString, jsonPayload: ["confirmationToken": .string("fake")]))
        XCTAssertFalse(badQuit.ok)
        let qTok = await router.securityStore.registerConfirmation(action: "app.quitSafely", entityID: "app", contentHash: "quit")
        let okQuit = await router.dispatch(IPCRequestEnvelope(command: "app.quitSafely", idempotencyKey: UUID().uuidString, jsonPayload: ["confirmationToken": .string(qTok)]))
        XCTAssertTrue(okQuit.ok)

        let eqGroup = await MainActor.run { StudioRegistryStore.shared.effectGroup(forArtboardNumber: 10) }
        XCTAssertEqual(eqGroup?.id, "parametric_eq")
    }

    func testPluginAutoModeStateArtifactVersionRestoreV2AndPresetSkip() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let (db, router, _, _, _) = try await setupStack(in: dir)

        let wav = dir.appendingPathComponent("song.wav")
        try writeWav(to: wav)
        let cResp = await router.dispatch(IPCRequestEnvelope(command: "project.create", idempotencyKey: UUID().uuidString, jsonPayload: ["name": .string("AutoPlg"), "type": .string("beat_vocal")]))
        let pid = try XCTUnwrap(cResp.result?["projectId"])
        let fTok = await router.securityStore.registerURL(wav)
        let iResp = await router.dispatch(IPCRequestEnvelope(command: "asset.import", projectId: pid, expectedRevision: 0, idempotencyKey: UUID().uuidString, jsonPayload: ["fileTokens": .array([.string(fTok)]), "policy": .string("same_song"), "duplicatePolicy": .string("skip")]))
        var rev = Int(iResp.result?["revision"] ?? "1") ?? 1
        let trackRows = try await db.query("SELECT id FROM tracks WHERE project_id=?", params: [.text(pid)])
        guard case .text(let tid) = trackRows.first?.first else { return XCTFail("Missing track") }

        // H4: default plugin_settings.enabled=true -> effectivePluginAutoEnabled must be true for inherit
        let initCtx = try await db.snapshotPluginContextAndModels(projectID: pid)
        XCTAssertTrue(initCtx.pluginContext.effectivePluginAutoEnabled)

        // Seed verified plugin profile + ready state artifact on disk
        let stateBytes = Data("verified-vst3-state-bytes".utf8)
        let stateSha = CanonicalJSON.sha256Hex(data: stateBytes)
        let artifactsRoot = dir.appendingPathComponent("artifacts", isDirectory: true)
        let stateDir = artifactsRoot.appendingPathComponent("plugin-states", isDirectory: true)
        try FileManager.default.createDirectory(at: stateDir, withIntermediateDirectories: true)
        try stateBytes.write(to: stateDir.appendingPathComponent("art-state-demo.bin"))

        let fp = String(repeating: "c", count: 64)
        let envH = String(repeating: "d", count: 64)
        let profileWithoutHash: [String: Any] = [
            "profileId": "prof-demo", "installationId": "inst-auto-1", "fingerprint": fp, "environmentHash": envH,
            "capabilities": [["capabilityId": "cap-gain", "effectType": "gain", "state": "verified",
                "baseline": ["stateArtifactId": "art-state-demo", "stateHash": stateSha],
                "contexts": [["sampleRate": 48000, "channels": 2, "mainInputChannels": 2, "outputChannels": 2, "sidechain": false, "processingMode": "offline"]]]]]
        let profH = try CanonicalJSON.sha256Hex(of: profileWithoutHash)
        var profileObject = profileWithoutHash
        profileObject["profileHash"] = profH
        let profileDoc = try CanonicalJSON.serialize(profileObject)
        try await db.executeBatch([
            ("INSERT INTO artifacts(id,sha256,relative_path,kind,bytes,state) VALUES ('art-state-demo',?,'plugin-states/art-state-demo.bin','plugin_state',?,'ready')", [.text(stateSha), .int(Int64(stateBytes.count))]),
            ("INSERT INTO plugin_catalog(plugin_id,identity_key,format,native_id,document) VALUES ('plg-auto','VST3:AutoGain','VST3','/tmp/AutoGain.vst3','{}')", []),
            ("INSERT INTO plugin_installations(installation_id,plugin_id,locator_token,fingerprint,availability,support,policy,scan_state,quarantined,revision,document) VALUES ('inst-auto-1','plg-auto','/tmp/AutoGain.vst3',?,'present','auto','auto','completed',0,1,'{}')", [.text(fp)]),
            ("INSERT INTO plugin_profiles(profile_id,installation_id,fingerprint,environment_hash,profile_hash,created_at,document) VALUES ('prof-demo','inst-auto-1',?,?,?,'2026-01-01T00:00:00Z',?)", [.text(fp), .text(envH), .text(profH), .text(profileDoc)]),
            ("INSERT INTO plugin_active_profiles(installation_id,profile_id) VALUES ('inst-auto-1','prof-demo')", []),
        ])

        // C1: mode == "auto" must now succeed and wire statePath into pluginSources
        let addAuto = await router.dispatch(IPCRequestEnvelope(command: "plugin.addEffect", projectId: pid, expectedRevision: rev, idempotencyKey: UUID().uuidString, jsonPayload: [
            "targetId": .string(tid), "installationId": .string("inst-auto-1"), "capabilityId": .string("cap-gain"), "mode": .string("auto"), "required": .bool(false), "insertIndex": .integer(0),
        ]))
        XCTAssertTrue(addAuto.ok, "addEffect auto failed: \(String(describing: addAuto.error))")
        rev = Int(addAuto.result?["revision"] ?? "\(rev)") ?? rev

        let archive = try await db.projectArchive(projectID: pid)
        let snap = try ProjectSnapshot.build(archive: archive, intentJSON: nil, pluginContext: try await db.snapshotPluginContextAndModels(projectID: pid).pluginContext, verifiedModelPins: [], artifactsRoot: artifactsRoot)
        let autoEffectID = try XCTUnwrap(addAuto.result?["effectId"])
        XCTAssertTrue((snap.pluginSources["effect:" + autoEffectID]?["statePath"] ?? "").hasSuffix("plugin-states/art-state-demo.bin"))

        // H3: preset.save must skip external_plugin safely instead of throwing snapshot.pluginPinRequired
        let curIntent = try await db.projectIntent(projectID: pid).intent
        let pSave = await router.dispatch(IPCRequestEnvelope(command: "preset.save", projectId: pid, expectedRevision: rev, idempotencyKey: UUID().uuidString, jsonPayload: [
            "name": .string("WithPluginPreset"), "intent": curIntent,
        ]))
        XCTAssertTrue(pSave.ok, "preset.save failed with external_plugin: \(String(describing: pSave.error))")

        // H1: version.restore must succeed on snapshotV2 even after global plugin_settings changed
        let verId = "ver-v2-1"
        let verDoc = try CanonicalJSON.serialize(["version": ["id": verId, "projectId": pid, "snapshotHash": snap.hash, "task": "mix_master", "outputs": []]])
        try await db.executeBatch([
            ("INSERT INTO snapshots(hash,project_id,revision,document) VALUES (?,?,?,?)", [.text(snap.hash), .text(pid), .int(Int64(rev)), .text(snap.json)]),
            ("INSERT INTO render_versions(id,project_id,snapshot_hash,parent_id,document) VALUES (?,?,?,NULL,?)", [.text(verId), .text(pid), .text(snap.hash), .text(verDoc)]),
            ("UPDATE plugin_settings SET document='{\"enabled\":false,\"discoveryConsent\":false,\"customRootTokens\":[],\"revision\":1}', revision=1 WHERE key='global'", []),
        ])
        let cHash = try await db.versionRestoreConfirmationHash(versionID: verId, projectID: pid, expectedRevision: rev)
        let restored = try await db.restoreVersion(IPCRequestEnvelope(command: "version.restore", projectId: pid, expectedRevision: rev, idempotencyKey: UUID().uuidString, jsonPayload: ["versionId": .string(verId)]), confirmedHash: cHash)
        XCTAssertTrue(restored.ok, "version.restore snapshotV2 failed: \(String(describing: restored.error))")
        let pinCountRows = try await db.query("SELECT COUNT(*) FROM plugin_effect_pins")
        XCTAssertEqual(pinCountRows.first?.first, .int(1))
    }

    func testVersionPlaybackSupportsSeparateOnlyStems() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let (db, router, _, _, _) = try await setupStack(in: dir)

        let cResp = await router.dispatch(IPCRequestEnvelope(command: "project.create", idempotencyKey: UUID().uuidString, jsonPayload: ["name": .string("SepPlay"), "type": .string("full_song")]))
        let pid = try XCTUnwrap(cResp.result?["projectId"])
        let artifactsRoot = dir.appendingPathComponent("artifacts", isDirectory: true)
        let stemDir = artifactsRoot.appendingPathComponent("renders/sep1", isDirectory: true)
        try FileManager.default.createDirectory(at: stemDir, withIntermediateDirectories: true)
        let vPath = stemDir.appendingPathComponent("stem_vocals.wav")
        let iPath = stemDir.appendingPathComponent("stem_instrumental.wav")
        try writeWav(to: vPath, freq: 440)
        try writeWav(to: iPath, freq: 220)
        let vSha = try CanonicalJSON.sha256Hex(fileAt: vPath)
        let iSha = try CanonicalJSON.sha256Hex(fileAt: iPath)
        let sHash = String(repeating: "f", count: 64)
        let verDoc = try CanonicalJSON.serialize([
            "version": [
                "id": "ver-sep-1", "projectId": pid, "snapshotHash": sHash, "task": "separate_only",
                "outputs": [
                    ["type": "stem_vocals", "artifactId": "art-sv", "sha256": vSha],
                    ["type": "stem_instrumental", "artifactId": "art-si", "sha256": iSha],
                ],
            ],
        ])
        try await db.executeBatch([
            ("INSERT INTO snapshots(hash,project_id,revision,document) VALUES (?, ?, 0, '{}')", [.text(sHash), .text(pid)]),
            ("INSERT INTO render_versions(id,project_id,snapshot_hash,parent_id,document) VALUES ('ver-sep-1',?,?,NULL,?)", [.text(pid), .text(sHash), .text(verDoc)]),
            ("INSERT INTO artifacts(id,sha256,relative_path,kind,bytes,state) VALUES ('art-sv',?,'renders/sep1/stem_vocals.wav','stem_vocals',100,'ready')", [.text(vSha)]),
            ("INSERT INTO artifacts(id,sha256,relative_path,kind,bytes,state) VALUES ('art-si',?,'renders/sep1/stem_instrumental.wav','stem_instrumental',100,'ready')", [.text(iSha)]),
            ("INSERT INTO version_artifacts(version_id,artifact_id,output_type) VALUES ('ver-sep-1','art-sv','stem_vocals')", []),
            ("INSERT INTO version_artifacts(version_id,artifact_id,output_type) VALUES ('ver-sep-1','art-si','stem_instrumental')", []),
        ])
        let out = try await db.verifiedVersionAudioOutputs(versionID: "ver-sep-1", projectID: pid)
        XCTAssertEqual(out.preferredOutput, "stem_vocals")
        XCTAssertTrue((out.processed ?? "").hasSuffix("stem_vocals.wav"))
    }

    func testEffectParamCodecAllBrokenArtboardsMultiGroupAndBatchFSMAndAutomation2Params() async throws {
        // C2 + C3 + H10: All 5 previously broken artboards + a10_eq + a145_dereverb must encode valid types without 0.44 corruption
        await MainActor.run {
            let store = StudioRegistryStore.shared
            XCTAssertEqual(store.effectGroup(forArtboardID: .a145_dereverb)?.id, "dereverb")

            let eqSpec = EffectFixtures.all.first { $0.id == .a10_eq }!
            let eqGrouped = EffectParamCodec.buildGroupedParams(spec: eqSpec, store: store, keyFor: { $0.id }, sliders: [:], toggles: [:], selects: [:])
            XCTAssertEqual(eqGrouped["parametric_eq"]?["parametric_eq.frequency"] as? Double, 320.0)

            for id: ArtboardID in [.a14_space_stereo, .a85_delay, .a86_stereo, .a89_limiter, .a141_dehum, .a145_dereverb] {
                let spec = EffectFixtures.all.first { $0.id == id }!
                let grouped = EffectParamCodec.buildGroupedParams(spec: spec, store: store, keyFor: { $0.id }, sliders: [:], toggles: [:], selects: [:])
                XCTAssertFalse(grouped.isEmpty, "Empty grouped params for \(id)")
                for (_, bag) in grouped {
                    for (k, v) in bag {
                        if k == "reverb.highPass" || k == "reverb.lowPass" || k == "limiter.release" || k == "dehum.frequency" || k == "dehum.harmonics" {
                            XCTAssertTrue(v is Double || v is Int, "Expected numeric for \(k), got \(type(of: v))")
                        }
                        if k == "reverb.ducking" || k == "delay.ducking" || k == "stereo.monoBass" {
                            XCTAssertTrue(v is Bool, "Expected Bool for \(k), got \(type(of: v))")
                        }
                    }
                }
            }
            let derevSpec = EffectFixtures.all.first { $0.id == .a145_dereverb }!
            let derevGrouped = EffectParamCodec.buildGroupedParams(spec: derevSpec, store: store, keyFor: { $0.id }, sliders: [:], toggles: [:], selects: [:])
            XCTAssertNotNil(derevGrouped["dc_offset"], "Secondary dc_offset group on a145_dereverb must be preserved")
        }

        // H9 + M1: Batch FSM + 2-param automation on the same gain effect
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let (db, router, _, _, _) = try await setupStack(in: dir)
        try await db.executeBatch([
            ("INSERT INTO plugin_catalog(plugin_id,identity_key,format,native_id,document) VALUES ('plg-b','VST3:B','VST3','/tmp/B.vst3','{}')", []),
            ("INSERT INTO plugin_installations(installation_id,plugin_id,locator_token,fingerprint,availability,support,policy,scan_state,quarantined,revision,document) VALUES ('inst-b1','plg-b','/tmp/B.vst3',?,'present','unverified','auto','unscanned',0,0,'{}')", [.text(String(repeating: "1", count: 64))]),
            ("INSERT INTO plugin_scan_batches(batch_id,scope,state,revision,document) VALUES ('batch-test','all','paused',0,'{}')", []),
            ("INSERT INTO plugin_scan_jobs(job_id,batch_id,installation_id,fingerprint,state,queue_order,revision,seq,document) VALUES ('pjob-1','batch-test','inst-b1',?,'paused',0,0,0,'{}')", [.text(String(repeating: "1", count: 64))]),
        ])
        let cancelBatch = await router.dispatch(IPCRequestEnvelope(command: "plugin.batchCancel", idempotencyKey: UUID().uuidString, jsonPayload: ["batchId": .string("batch-test"), "expectedRevision": .integer(0)]))
        XCTAssertTrue(cancelBatch.ok)
        let badPauseAfterCancel = await router.dispatch(IPCRequestEnvelope(command: "plugin.jobPause", idempotencyKey: UUID().uuidString, jsonPayload: ["jobId": .string("pjob-1"), "expectedRevision": .integer(1)]))
        XCTAssertFalse(badPauseAfterCancel.ok, "Mutating cancelled terminal job must be rejected")

        // M1: 2 automation lanes on the same gain effect (gain.db and gain.pan)
        let wav = dir.appendingPathComponent("auto.wav")
        try writeWav(to: wav)
        let cResp = await router.dispatch(IPCRequestEnvelope(command: "project.create", idempotencyKey: UUID().uuidString, jsonPayload: ["name": .string("Auto2"), "type": .string("beat_vocal")]))
        let pid = try XCTUnwrap(cResp.result?["projectId"])
        let fTok = await router.securityStore.registerURL(wav)
        let iResp = await router.dispatch(IPCRequestEnvelope(command: "asset.import", projectId: pid, expectedRevision: 0, idempotencyKey: UUID().uuidString, jsonPayload: ["fileTokens": .array([.string(fTok)]), "policy": .string("same_song"), "duplicatePolicy": .string("skip")]))
        var rev = Int(iResp.result?["revision"] ?? "1") ?? 1
        let tRows = try await db.query("SELECT id FROM tracks WHERE project_id=?", params: [.text(pid)])
        guard case .text(let tid) = tRows.first?.first else { return XCTFail("Missing track") }
        let gResp = await router.dispatch(IPCRequestEnvelope(command: "effect.setMode", projectId: pid, expectedRevision: rev, idempotencyKey: UUID().uuidString, jsonPayload: ["effectId": .string("\(tid)::gain"), "mode": .string("manual")]))
        XCTAssertTrue(gResp.ok)
        let effId = try XCTUnwrap(gResp.result?["effectId"])
        rev = Int(gResp.result?["revision"] ?? "\(rev)") ?? rev

        let a1 = await router.dispatchAutomationFromNative(
            IPCRequestEnvelope(command: "automation.edit", projectId: pid, expectedRevision: rev, idempotencyKey: UUID().uuidString, jsonPayload: ["laneId": .string("lane-\(effId)-gain.db"), "operation": .string("add"), "point": .object(["frame": .integer(0), "value": .number(1.0), "locked": .bool(false)])]),
            context: NativeAutomationEditContext(projectID: pid, expectedRevision: rev, effectID: effId, targetParam: "gain.db")
        )
        XCTAssertTrue(a1.ok, "gain.db automation failed: \(String(describing: a1.error))")
        rev = Int(a1.result?["revision"] ?? "\(rev)") ?? rev

        let a2 = await router.dispatchAutomationFromNative(
            IPCRequestEnvelope(command: "automation.edit", projectId: pid, expectedRevision: rev, idempotencyKey: UUID().uuidString, jsonPayload: ["laneId": .string("lane-\(effId)-gain.pan"), "operation": .string("add"), "point": .object(["frame": .integer(0), "value": .number(0.25), "locked": .bool(false)])]),
            context: NativeAutomationEditContext(projectID: pid, expectedRevision: rev, effectID: effId, targetParam: "gain.pan")
        )
        XCTAssertTrue(a2.ok, "gain.pan automation on same effect failed: \(String(describing: a2.error))")
    }

    func testH01SeparateOnlyExportEndToEnd() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let (db, router, _, _, _) = try await setupStack(in: dir)

        let cResp = await router.dispatch(IPCRequestEnvelope(command: "project.create", idempotencyKey: UUID().uuidString, jsonPayload: ["name": .string("SepExport"), "type": .string("full_song")]))
        let pid = try XCTUnwrap(cResp.result?["projectId"])
        let stemDir = dir.appendingPathComponent("artifacts/renders/sep-exp", isDirectory: true)
        try FileManager.default.createDirectory(at: stemDir, withIntermediateDirectories: true)
        let vPath = stemDir.appendingPathComponent("stem_vocals.wav")
        let iPath = stemDir.appendingPathComponent("stem_instrumental.wav")
        try writeWav(to: vPath, freq: 440)
        try writeWav(to: iPath, freq: 220)
        let vSha = try CanonicalJSON.sha256Hex(fileAt: vPath)
        let iSha = try CanonicalJSON.sha256Hex(fileAt: iPath)
        let sHash = String(repeating: "a", count: 64)
        let verDoc = try CanonicalJSON.serialize([
            "exportEligible": true,
            "version": [
                "id": "ver-sep-exp", "projectId": pid, "snapshotHash": sHash, "task": "separate_only", "state": "valid",
                "outputs": [
                    ["type": "stem_vocals", "artifactId": "art-sv-e", "sha256": vSha],
                    ["type": "stem_instrumental", "artifactId": "art-si-e", "sha256": iSha],
                ],
            ],
        ])
        let qcDoc = try CanonicalJSON.serialize(["overall": "PASS", "gates": []])
        try await db.executeBatch([
            ("INSERT INTO snapshots(hash,project_id,revision,document) VALUES (?, ?, 0, '{}')", [.text(sHash), .text(pid)]),
            ("INSERT INTO render_versions(id,project_id,snapshot_hash,parent_id,document) VALUES ('ver-sep-exp',?,?,NULL,?)", [.text(pid), .text(sHash), .text(verDoc)]),
            ("INSERT INTO qc_reports(version_id,document) VALUES ('ver-sep-exp',?)", [.text(qcDoc)]),
            ("INSERT INTO artifacts(id,sha256,relative_path,kind,bytes,state) VALUES ('art-sv-e',?,'renders/sep-exp/stem_vocals.wav','stem_vocals',100,'ready')", [.text(vSha)]),
            ("INSERT INTO artifacts(id,sha256,relative_path,kind,bytes,state) VALUES ('art-si-e',?,'renders/sep-exp/stem_instrumental.wav','stem_instrumental',100,'ready')", [.text(iSha)]),
            ("INSERT INTO version_artifacts(version_id,artifact_id,output_type) VALUES ('ver-sep-exp','art-sv-e','stem_vocals')", []),
            ("INSERT INTO version_artifacts(version_id,artifact_id,output_type) VALUES ('ver-sep-exp','art-si-e','stem_instrumental')", []),
        ])

        for outType in ["vocal_only", "instrumental"] {
            let dest = dir.appendingPathComponent("out-\(outType).wav")
            let tok = await router.securityStore.registerExportDestination(dest)
            let resp = await router.dispatch(IPCRequestEnvelope(
                command: "export.start",
                projectId: pid,
                idempotencyKey: UUID().uuidString,
                jsonPayload: [
                    "versionId": .string("ver-sep-exp"),
                    "spec": .object([
                        "versionId": .string("ver-sep-exp"),
                        "outputTypes": .array([.string(outType)]),
                        "format": .string("wav"),
                        "rate": .integer(48000),
                        "channels": .integer(2),
                        "destinationToken": .string(tok),
                        "filename": .string(dest.lastPathComponent),
                        "collisionPolicy": .string("ask"),
                        "bitDepth": .integer(24),
                    ]),
                ]
            ))
            XCTAssertTrue(resp.ok, "export.start failed for \(outType): \(String(describing: resp.error))")
            XCTAssertTrue(FileManager.default.fileExists(atPath: dest.path), "Expected exported WAV for \(outType)")
        }

        // H-04: separated_stems expands to 2 stems -> single-file token MUST be rejected
        let singleDest = dir.appendingPathComponent("out-separated_stems.wav")
        let singleTok = await router.securityStore.registerExportDestination(singleDest)
        let rejectMulti = await router.dispatch(IPCRequestEnvelope(
            command: "export.start",
            projectId: pid,
            idempotencyKey: UUID().uuidString,
            jsonPayload: [
                "versionId": .string("ver-sep-exp"),
                "spec": .object([
                    "versionId": .string("ver-sep-exp"),
                    "outputTypes": .array([.string("separated_stems")]),
                    "format": .string("wav"),
                    "rate": .integer(48000),
                    "channels": .integer(2),
                    "destinationToken": .string(singleTok),
                    "filename": .string("out-separated_stems.wav"),
                    "collisionPolicy": .string("ask"),
                    "bitDepth": .integer(24),
                ]),
            ]
        ))
        XCTAssertFalse(rejectMulti.ok, "separated_stems with single-file token must be rejected")
        XCTAssertEqual(rejectMulti.error?.messageKey, "export.directoryTokenRequiredForMultiStem")

        // H-04: separated_stems with directory-token MUST export BOTH vocals and instrumental WAVs
        let multiDir = dir.appendingPathComponent("multi-stems-out", isDirectory: true)
        try FileManager.default.createDirectory(at: multiDir, withIntermediateDirectories: true)
        let dirTok = await router.securityStore.registerURL(multiDir)
        let okMulti = await router.dispatch(IPCRequestEnvelope(
            command: "export.start",
            projectId: pid,
            idempotencyKey: UUID().uuidString,
            jsonPayload: [
                "versionId": .string("ver-sep-exp"),
                "spec": .object([
                    "versionId": .string("ver-sep-exp"),
                    "outputTypes": .array([.string("separated_stems")]),
                    "format": .string("wav"),
                    "rate": .integer(48000),
                    "channels": .integer(2),
                    "destinationToken": .string(dirTok),
                    "filename": .string("out-separated_stems.wav"),
                    "collisionPolicy": .string("ask"),
                    "bitDepth": .integer(24),
                ]),
            ]
        ))
        XCTAssertTrue(okMulti.ok, "separated_stems directory-token export failed: \(String(describing: okMulti.error))")
        XCTAssertEqual(okMulti.result?["exportedCount"], "2")
        XCTAssertTrue(FileManager.default.fileExists(atPath: multiDir.appendingPathComponent("out-separated_stems_vocals.wav").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: multiDir.appendingPathComponent("out-separated_stems_instrumental.wav").path))
    }

    func testH02DraftHistoryUndoRedoAfterV2RestorePreservesPluginEffectPins() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let (db, router, _, _, _) = try await setupStack(in: dir)

        let wav = dir.appendingPathComponent("undo_v2.wav")
        try writeWav(to: wav)
        let cResp = await router.dispatch(IPCRequestEnvelope(command: "project.create", idempotencyKey: UUID().uuidString, jsonPayload: ["name": .string("UndoV2"), "type": .string("beat_vocal")]))
        let pid = try XCTUnwrap(cResp.result?["projectId"])
        let fTok = await router.securityStore.registerURL(wav)
        let iResp = await router.dispatch(IPCRequestEnvelope(command: "asset.import", projectId: pid, expectedRevision: 0, idempotencyKey: UUID().uuidString, jsonPayload: ["fileTokens": .array([.string(fTok)]), "policy": .string("same_song"), "duplicatePolicy": .string("skip")]))
        var rev = Int(iResp.result?["revision"] ?? "1") ?? 1
        let tRows = try await db.query("SELECT id FROM tracks WHERE project_id=?", params: [.text(pid)])
        guard case .text(let tid) = tRows.first?.first else { return XCTFail("Missing track") }

        let fp = String(repeating: "c", count: 64)
        let stateHash = String(repeating: "d", count: 64)
        try await db.executeBatch([
            ("INSERT INTO plugin_catalog(plugin_id,identity_key,format,native_id,document) VALUES ('plg-u2','VST3:U2','VST3','/tmp/U2.vst3','{}')", []),
            ("INSERT INTO plugin_installations(installation_id,plugin_id,locator_token,fingerprint,availability,support,policy,scan_state,quarantined,revision,document) VALUES ('inst-u2','plg-u2','/tmp/U2.vst3',?,'present','manual','manual_only','completed',0,0,'{}')", [.text(fp)]),
            ("INSERT INTO artifacts(id,sha256,relative_path,kind,bytes,state) VALUES ('art-u2',?,'plugin_states/art-u2.bin','plugin_state',4,'ready')", [.text(stateHash)]),
        ])
        let addResp = await router.dispatch(IPCRequestEnvelope(
            command: "plugin.addEffect",
            projectId: pid,
            expectedRevision: rev,
            idempotencyKey: UUID().uuidString,
            jsonPayload: ["targetId": .string(tid), "installationId": .string("inst-u2"), "capabilityId": .null, "mode": .string("manual"), "required": .bool(false), "insertIndex": .integer(0)]
        ))
        XCTAssertTrue(addResp.ok, "plugin.addEffect failed: \(String(describing: addResp.error))")
        rev = Int(addResp.result?["revision"] ?? "\(rev)") ?? rev

        let archive = try await db.projectArchive(projectID: pid)
        let initCtx = try await db.snapshotPluginContextAndModels(projectID: pid)
        let snap = try ProjectSnapshot.build(archive: archive, intentJSON: nil, pluginContext: initCtx.pluginContext, verifiedModelPins: [], artifactsRoot: dir.appendingPathComponent("artifacts", isDirectory: true))
        let verId = "ver-u2-1"
        let verDoc = try CanonicalJSON.serialize(["version": ["id": verId, "projectId": pid, "snapshotHash": snap.hash, "task": "mix_master", "outputs": []]])
        try await db.executeBatch([
            ("INSERT INTO snapshots(hash,project_id,revision,document) VALUES (?,?,?,?)", [.text(snap.hash), .text(pid), .int(Int64(rev)), .text(snap.json)]),
            ("INSERT INTO render_versions(id,project_id,snapshot_hash,parent_id,document) VALUES (?,?,?,NULL,?)", [.text(verId), .text(pid), .text(snap.hash), .text(verDoc)]),
        ])

        // Undo the plugin.addEffect (should cleanly remove plugin_effect_pins + effects with 0 FK errors)
        let undo1 = try await db.moveDraftHistory(projectID: pid, expectedRevision: rev, redo: false)
        XCTAssertTrue(undo1.ok, "moveDraftHistory(undo) failed on plugin_effect_pins: \(String(describing: undo1.error))")
        rev = Int(undo1.result?["revision"] ?? "\(rev)") ?? rev
        let pinsAfterUndo = try await db.query("SELECT COUNT(*) FROM plugin_effect_pins")
        XCTAssertEqual(pinsAfterUndo.first?.first, .int(0))

        // Redo restores both effects and plugin_effect_pins atomically
        let redo1 = try await db.moveDraftHistory(projectID: pid, expectedRevision: rev, redo: true)
        XCTAssertTrue(redo1.ok, "moveDraftHistory(redo) failed on plugin_effect_pins: \(String(describing: redo1.error))")
        rev = Int(redo1.result?["revision"] ?? "\(rev)") ?? rev
        let pinsAfterRedo = try await db.query("SELECT COUNT(*) FROM plugin_effect_pins")
        XCTAssertEqual(pinsAfterRedo.first?.first, .int(1))

        // Restore V2 version then undo again
        let cHash = try await db.versionRestoreConfirmationHash(versionID: verId, projectID: pid, expectedRevision: rev)
        let restored = try await db.restoreVersion(IPCRequestEnvelope(command: "version.restore", projectId: pid, expectedRevision: rev, idempotencyKey: UUID().uuidString, jsonPayload: ["versionId": .string(verId)]), confirmedHash: cHash)
        XCTAssertTrue(restored.ok)
        rev = Int(restored.result?["revision"] ?? "\(rev)") ?? rev
        let undoAfterRestore = try await db.moveDraftHistory(projectID: pid, expectedRevision: rev, redo: false)
        XCTAssertTrue(undoAfterRestore.ok, "moveDraftHistory(undo) after V2 version.restore failed: \(String(describing: undoAfterRestore.error))")
        let fkRows = try await db.query("PRAGMA foreign_key_check")
        XCTAssertTrue(fkRows.isEmpty)
    }

    func testH04H05H06M02PluginAutoDowngradeSchemaAndQueueUnionAndClearCacheGuard() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let (db, router, _, _, _) = try await setupStack(in: dir)

        // H-05: plugin.jobs with cursor: null passes schema; cursor: "" fails schema
        let jobsOk = await router.dispatch(IPCRequestEnvelope(command: "plugin.jobs", jsonPayload: ["cursor": .null, "limit": .integer(50)]))
        XCTAssertTrue(jobsOk.ok, "plugin.jobs with cursor: null must succeed: \(String(describing: jobsOk.error))")
        let jobsBad = await router.dispatch(IPCRequestEnvelope(command: "plugin.jobs", jsonPayload: ["cursor": .string(""), "limit": .integer(50)]))
        XCTAssertFalse(jobsBad.ok, "plugin.jobs with empty string cursor must fail schema validation")

        // H-06: plugin.diagnose strictness 5 fails schema; strictness 6 passes schema
        let diagBad = await router.dispatch(IPCRequestEnvelope(command: "plugin.diagnose", idempotencyKey: UUID().uuidString, jsonPayload: ["installationId": .string("inst-none"), "expectedRevision": .integer(0), "strictness": .integer(5)]))
        XCTAssertFalse(diagBad.ok)
        XCTAssertEqual(diagBad.error?.messageKey, "ipc.schemaMismatch")
        let diagValidSchema = await router.dispatch(IPCRequestEnvelope(command: "plugin.diagnose", idempotencyKey: UUID().uuidString, jsonPayload: ["installationId": .string("inst-none"), "expectedRevision": .integer(0), "strictness": .integer(6)]))
        XCTAssertNotEqual(diagValidSchema.error?.messageKey, "ipc.schemaMismatch")

        // H-04: installation with support='manual' cannot be added or switched to mode='auto'
        let wav = dir.appendingPathComponent("downgrade.wav")
        try writeWav(to: wav)
        let cResp = await router.dispatch(IPCRequestEnvelope(command: "project.create", idempotencyKey: UUID().uuidString, jsonPayload: ["name": .string("Downgrade"), "type": .string("beat_vocal")]))
        let pid = try XCTUnwrap(cResp.result?["projectId"])
        let fTok = await router.securityStore.registerURL(wav)
        let iResp = await router.dispatch(IPCRequestEnvelope(command: "asset.import", projectId: pid, expectedRevision: 0, idempotencyKey: UUID().uuidString, jsonPayload: ["fileTokens": .array([.string(fTok)]), "policy": .string("same_song"), "duplicatePolicy": .string("skip")]))
        var rev = Int(iResp.result?["revision"] ?? "1") ?? 1
        let tRows = try await db.query("SELECT id FROM tracks WHERE project_id=?", params: [.text(pid)])
        guard case .text(let tid) = tRows.first?.first else { return XCTFail("Missing track") }
        let fp = String(repeating: "e", count: 64)
        let stHash = String(repeating: "9", count: 64)
        try await db.executeBatch([
            ("INSERT INTO plugin_catalog(plugin_id,identity_key,format,native_id,document) VALUES ('plg-dg','VST3:DG','VST3','/tmp/DG.vst3','{}')", []),
            ("INSERT INTO plugin_installations(installation_id,plugin_id,locator_token,fingerprint,availability,support,policy,scan_state,quarantined,revision,document) VALUES ('inst-dg','plg-dg','/tmp/DG.vst3',?,'present','manual','auto','completed',0,0,'{}')", [.text(fp)]),
            ("INSERT INTO artifacts(id,sha256,relative_path,kind,bytes,state) VALUES ('art-dg',?,'plugin_states/art-dg.bin','plugin_state',4,'ready')", [.text(stHash)]),
            ("INSERT INTO plugin_scan_batches(batch_id,scope,state,revision,document) VALUES ('batch-q1','all','paused',0,'{}')", []),
            ("INSERT INTO plugin_scan_jobs(job_id,batch_id,installation_id,fingerprint,state,queue_order,revision,seq,document) VALUES ('pjob-q1','batch-q1','inst-dg',?,'paused',0,0,0,'{}')", [.text(fp)]),
        ])
        let addAuto = await router.dispatch(IPCRequestEnvelope(
            command: "plugin.addEffect", projectId: pid, expectedRevision: rev, idempotencyKey: UUID().uuidString,
            jsonPayload: ["targetId": .string(tid), "installationId": .string("inst-dg"), "capabilityId": .null, "mode": .string("auto"), "required": .bool(false), "insertIndex": .integer(0)]
        ))
        XCTAssertFalse(addAuto.ok, "Manual-only installation must not allow plugin.addEffect mode=auto")
        let addManual = await router.dispatch(IPCRequestEnvelope(
            command: "plugin.addEffect", projectId: pid, expectedRevision: rev, idempotencyKey: UUID().uuidString,
            jsonPayload: ["targetId": .string(tid), "installationId": .string("inst-dg"), "capabilityId": .null, "mode": .string("manual"), "required": .bool(false), "insertIndex": .integer(0)]
        ))
        XCTAssertTrue(addManual.ok)
        let effId = try XCTUnwrap(addManual.result?["effectId"])
        rev = Int(addManual.result?["revision"] ?? "\(rev)") ?? rev
        let switchAuto = await router.dispatch(IPCRequestEnvelope(
            command: "plugin.setEffectMode", projectId: pid, expectedRevision: rev, idempotencyKey: UUID().uuidString,
            jsonPayload: ["effectId": .string(effId), "mode": .string("auto")]
        ))
        XCTAssertFalse(switchAuto.ok, "Manual-only installation must not allow plugin.setEffectMode mode=auto")

        // H-05: QueueManager.listJobs unions plugin_scan_jobs
        let qm = QueueManager(db: db, resourceManager: ResourceManager(), fsm: try StateMachineEngine())
        let listed = try await qm.listJobs()
        XCTAssertTrue(listed.contains(where: { $0.id == "pjob-q1" && $0.kind == .plugin }), "QueueManager.listJobs must include plugin scan jobs")

        // M-02: storage.clearCache rejects bogus confirmationToken when jsonPayload != nil, accepts valid token
        let badClear = await router.dispatch(IPCRequestEnvelope(command: "storage.clearCache", idempotencyKey: UUID().uuidString, jsonPayload: ["confirmationToken": .string("bogus-token")]))
        XCTAssertFalse(badClear.ok, "storage.clearCache must reject invalid confirmationToken")
        let goodTok = await router.securityStore.registerConfirmation(action: "storage.clearCache", entityID: "cache", contentHash: "clearCache")
        let goodClear = await router.dispatch(IPCRequestEnvelope(command: "storage.clearCache", idempotencyKey: UUID().uuidString, jsonPayload: ["confirmationToken": .string(goodTok)]))
        XCTAssertTrue(goodClear.ok, "storage.clearCache must accept valid confirmationToken: \(String(describing: goodClear.error))")
    }

    func testH07H08H09M05VietnameseFoldAndRestorationAutomationTimingCodec() async throws {
        await MainActor.run {
            let store = StudioRegistryStore.shared

            // H-07: Vietnamese 'đ' folding ("Tự động" -> true, "Đảo pha" -> invert_all)
            XCTAssertTrue(EffectParamCodec.mapBoolean("Tự động"))
            XCTAssertFalse(EffectParamCodec.mapBoolean("Tắt"))
            XCTAssertEqual(EffectParamCodec.mapEnum("Đảo pha", allowed: ["normal", "invert_left", "invert_right", "invert_all"]), "invert_all")

            for (artboard, key) in [(ArtboardID.a14_space_stereo, "reverb.ducking"), (.a85_delay, "delay.ducking"), (.a86_stereo, "stereo.monoBass")] {
                let spec = EffectFixtures.all.first { $0.id == artboard }!
                let grouped = EffectParamCodec.buildGroupedParams(spec: spec, store: store, keyFor: { $0.id }, sliders: [:], toggles: [:], selects: [:])
                let val = grouped.values.compactMap { $0[key] }.first
                XCTAssertEqual(val as? Bool, true, "Expected true for 'Tự động' on \(key)")
            }

            // H-08: a12_restoration maps all 8 DSP groups cleanly and DC offset OFF stays >= min (1.0)
            let restSpec = EffectFixtures.all.first { $0.id == .a12_restoration }!
            let restGrouped = EffectParamCodec.buildGroupedParams(spec: restSpec, store: store, keyFor: { $0.id }, sliders: [:], toggles: ["DC offset": false], selects: [:])
            for expectedGroup in ["noise_reduction", "dehum", "declick", "declip", "dc_offset", "deplosive", "breath", "dereverb"] {
                XCTAssertNotNil(restGrouped[expectedGroup], "Missing group \(expectedGroup) on a12_restoration")
            }
            XCTAssertEqual(restGrouped["dehum"]?["dehum.mode"] as? String, "50")
            XCTAssertEqual(restGrouped["declick"]?["declick.amount"] as? Double, 50.0)
            XCTAssertEqual(restGrouped["declip"]?["declip.strength"] as? Double, 0.0)
            XCTAssertEqual(restGrouped["breath"]?["breath.amount"] as? Double, 25.0)
            XCTAssertEqual(restGrouped["dereverb"]?["dereverb.strength"] as? Double, 0.0)
            XCTAssertEqual(restGrouped["dc_offset"]?["dc_offset.cutoff"] as? Double, 1.0, "DC offset toggle OFF must clamp to min=1.0, never 0.0")

            // H-09: a16_automation maps "Giới hạn" -> gain_rider.range
            let autoSpec = EffectFixtures.all.first { $0.id == .a16_automation }!
            let autoGrouped = EffectParamCodec.buildGroupedParams(spec: autoSpec, store: store, keyFor: { $0.id }, sliders: [:], toggles: [:], selects: [:])
            XCTAssertEqual(autoGrouped["gain_rider"]?["gain_rider.range"] as? Double, 2.0)

            // M-05: ms -> frames conversion for offset_phase.offsetFrames
            let frames = EffectParamCodec.parsePhysicalNumber("10 ms", targetUnit: "frames", sampleRate: 48000)
            XCTAssertEqual(frames, 480.0)

            // M-05: a82_gate_expander routes consistently by selected "Kiểu", and a13_pitch_timing unlocks when pitch toggle is ON
            let gateSpec = EffectFixtures.all.first { $0.id == .a82_gate_expander }!
            let expGrouped = EffectParamCodec.buildGroupedParams(spec: gateSpec, store: store, keyFor: { $0.id }, sliders: [:], toggles: [:], selects: ["Kiểu": "Expander"])
            XCTAssertNotNil(expGrouped["expander"]?["expander.threshold"])
            XCTAssertNotNil(expGrouped["expander"]?["expander.ratio"])
            XCTAssertNil(expGrouped["gate"], "Expander mode must not split params into gate group")
            let gateGrouped = EffectParamCodec.buildGroupedParams(spec: gateSpec, store: store, keyFor: { $0.id }, sliders: [:], toggles: [:], selects: ["Kiểu": "Gate"])
            XCTAssertNotNil(gateGrouped["gate"]?["gate.threshold"])
            XCTAssertNil(gateGrouped["expander"], "Gate mode must not split params into expander group")

            let pitchSpec = EffectFixtures.all.first { $0.id == .a13_pitch_timing }!
            let pitchOn = EffectParamCodec.buildGroupedParams(spec: pitchSpec, store: store, keyFor: { $0.id }, sliders: [:], toggles: ["Cho phép chỉnh pitch": true], selects: [:])
            XCTAssertEqual(pitchOn["pitch"]?["pitch.key"] as? String, "C")
            XCTAssertEqual(pitchOn["pitch"]?["pitch.scale"] as? String, "major")
            XCTAssertNotNil(pitchOn["pitch"]?["pitch.strength"])
            XCTAssertNotNil(pitchOn["pitch"]?["pitch.retune"])
        }
    }

    func testH03M07ConcurrentBatchCancelAndSingleJobResumeAndLivePluginList() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let (db, router, _, _, plugins) = try await setupStack(in: dir)

        let fp1 = String(repeating: "1", count: 64)
        let fp2 = String(repeating: "2", count: 64)
        try await db.executeBatch([
            ("INSERT INTO plugin_catalog(plugin_id,identity_key,format,native_id,document) VALUES ('plg-h3a','VST3:H3A','VST3','/tmp/H3A.vst3','{}')", []),
            ("INSERT INTO plugin_catalog(plugin_id,identity_key,format,native_id,document) VALUES ('plg-h3b','VST3:H3B','VST3','/tmp/H3B.vst3','{}')", []),
            ("INSERT INTO plugin_installations(installation_id,plugin_id,locator_token,fingerprint,availability,support,policy,scan_state,quarantined,revision,document) VALUES ('inst-h3a','plg-h3a',?,?,'present','unverified','auto','unscanned',0,0,'{}')", [.text(dir.appendingPathComponent("H3A.vst3").path), .text(fp1)]),
            ("INSERT INTO plugin_installations(installation_id,plugin_id,locator_token,fingerprint,availability,support,policy,scan_state,quarantined,revision,document) VALUES ('inst-h3b','plg-h3b',?,?,'present','unverified','auto','unscanned',0,0,'{}')", [.text(dir.appendingPathComponent("H3B.vst3").path), .text(fp2)]),
            ("INSERT INTO plugin_scan_batches(batch_id,scope,state,revision,document) VALUES ('batch-h3-1','selected','running',0,'{}')", []),
            ("INSERT INTO plugin_scan_batches(batch_id,scope,state,revision,document) VALUES ('batch-h3-2','selected','paused',0,'{}')", []),
            ("INSERT INTO plugin_scan_jobs(job_id,batch_id,installation_id,fingerprint,state,queue_order,revision,seq,document) VALUES ('pjob-h3-1','batch-h3-1','inst-h3a',?,'queued',0,0,0,'{}')", [.text(fp1)]),
            ("INSERT INTO plugin_scan_jobs(job_id,batch_id,installation_id,fingerprint,state,queue_order,revision,seq,document) VALUES ('pjob-h3-2','batch-h3-2','inst-h3b',?,'paused',0,0,0,'{}')", [.text(fp2)]),
        ])

        // M-07: plugin.list must surface live queued / paused job states from plugin_scan_jobs
        let listResp = await router.dispatch(IPCRequestEnvelope(command: "plugin.list", jsonPayload: ["query": .string(""), "filter": .string("all"), "cursor": .null, "limit": .integer(200)]))
        XCTAssertTrue(listResp.ok)
        let listJson = try XCTUnwrap(listResp.result?["pluginsJson"])
        let rows = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(listJson.utf8)) as? [[String: String]])
        XCTAssertEqual(rows.first(where: { $0["installationId"] == "inst-h3a" })?["scanState"], "queued")
        XCTAssertEqual(rows.first(where: { $0["installationId"] == "inst-h3b" })?["scanState"], "paused")

        // Hold the first claim as an in-flight worker. Resuming batch 2 starts a
        // global runner, which otherwise may finish batch 1 before cancel arrives.
        let claim = try await db.pluginClaimNextQueuedJobAtomic()
        XCTAssertEqual(claim.job?.jobId, "pjob-h3-1")
        let resume = await router.dispatch(IPCRequestEnvelope(command: "plugin.jobResume", idempotencyKey: "resume-2",
            jsonPayload: ["jobId": .string("pjob-h3-2"), "expectedRevision": .integer(0)]))
        XCTAssertTrue(resume.ok)
        let active = try await db.query("SELECT state FROM plugin_scan_batches ORDER BY batch_id")
        XCTAssertEqual(active, [[.text("running")], [.text("running")]])

        let finished = expectation(description: "other batch drained")
        await plugins.setOnScansBecameIdle { finished.fulfill() }
        let cancel = IPCRequestEnvelope(command: "plugin.batchCancel", idempotencyKey: "cancel-1",
            jsonPayload: ["batchId": .string("batch-h3-1"), "expectedRevision": .integer(0)])
        let reply = await router.dispatch(cancel)
        XCTAssertTrue(reply.ok)
        let late = try await db.pluginCommitScanResultAtomic(jobId: "pjob-h3-1",
            statements: [("UPDATE plugin_scan_jobs SET state='succeeded' WHERE job_id='pjob-h3-1'", [])])
        XCTAssertFalse(late)
        let replay = await router.dispatch(cancel)
        XCTAssertTrue(replay.ok)
        await fulfillment(of: [finished], timeout: 10)
        await plugins.setOnScansBecameIdle(nil)

        // Completion won for batch 2. Neither a stale nor a current revision can undo it.
        let before = try await db.query("SELECT state,revision FROM plugin_scan_batches ORDER BY batch_id")
        XCTAssertEqual(before.first, [.text("cancelled"), .int(1)])
        XCTAssertEqual(before.last?.first, .text("completed"))
        guard case .int(let revision) = before.last?.last else { return XCTFail("Missing revision") }
        for rev in [0, revision] {
            let rejected = await router.dispatch(IPCRequestEnvelope(command: "plugin.batchCancel", idempotencyKey: UUID().uuidString,
                jsonPayload: ["batchId": .string("batch-h3-2"), "expectedRevision": .integer(rev)]))
            XCTAssertFalse(rejected.ok)
            XCTAssertEqual(rejected.error?.code, rev == 0 ? "CAS_CONFLICT" : "INVALID_ARGUMENT")
        }
        let after = try await db.query("SELECT state,revision FROM plugin_scan_batches ORDER BY batch_id")
        XCTAssertEqual(after, before)
        let children = try await db.query("SELECT state FROM plugin_scan_jobs ORDER BY job_id")
        XCTAssertEqual(children.first, [.text("cancelled")])
        XCTAssertEqual(children.last, [.text("failed")]) // nonexistent QA bundle
        let receipts = try await db.query("SELECT idempotency_key FROM request_dedup WHERE idempotency_key='cancel-1'")
        XCTAssertEqual(receipts, [[.text("cancel-1")]])
    }

    func testV3C01H02H03H06M01M03BatchIsolationPolicyUndoAndNativeProtection() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let (db, router, _, _, _) = try await setupStack(in: dir)

        // C-01 / H-02: Atomic CAS rejects stale revision & terminal batch, cross-batch cancel preserves running batch, pausing last job reconciles batch
        let fp1 = String(repeating: "a", count: 64)
        let fp2 = String(repeating: "b", count: 64)
        try await db.executeBatch([
            ("INSERT INTO plugin_catalog(plugin_id,identity_key,format,native_id,document) VALUES ('plg-v3a','VST3:V3A','VST3','/tmp/V3A.vst3','{}')", []),
            ("INSERT INTO plugin_catalog(plugin_id,identity_key,format,native_id,document) VALUES ('plg-v3b','VST3:V3B','VST3','/tmp/V3B.vst3','{}')", []),
            ("INSERT INTO plugin_installations(installation_id,plugin_id,locator_token,fingerprint,availability,support,policy,scan_state,quarantined,revision,document) VALUES ('inst-v3a','plg-v3a','/tmp/V3A.vst3',?,'present','manual','manual_only','completed',0,0,'{}')", [.text(fp1)]),
            ("INSERT INTO plugin_installations(installation_id,plugin_id,locator_token,fingerprint,availability,support,policy,scan_state,quarantined,revision,document) VALUES ('inst-v3b','plg-v3b','/tmp/V3B.vst3',?,'present','manual','manual_only','completed',0,0,'{}')", [.text(fp2)]),
            ("INSERT INTO plugin_scan_batches(batch_id,scope,state,revision,document) VALUES ('batch-v3-1','selected','running',2,'{}')", []),
            ("INSERT INTO plugin_scan_batches(batch_id,scope,state,revision,document) VALUES ('batch-v3-2','selected','paused',0,'{}')", []),
            ("INSERT INTO plugin_scan_batches(batch_id,scope,state,revision,document) VALUES ('batch-v3-done','selected','completed',5,'{}')", []),
            ("INSERT INTO plugin_scan_jobs(job_id,batch_id,installation_id,fingerprint,state,queue_order,revision,seq,document) VALUES ('pjob-v3-1','batch-v3-1','inst-v3a',?,'running',0,1,0,'{}')", [.text(fp1)]),
            ("INSERT INTO plugin_scan_jobs(job_id,batch_id,installation_id,fingerprint,state,queue_order,revision,seq,document) VALUES ('pjob-v3-2','batch-v3-2','inst-v3b',?,'paused',0,0,0,'{}')", [.text(fp2)]),
        ])

        // Stale revision on batch-v3-1 must fail
        let stalePause = await router.dispatch(IPCRequestEnvelope(command: "plugin.batchPause", idempotencyKey: UUID().uuidString, jsonPayload: ["batchId": .string("batch-v3-1"), "expectedRevision": .integer(0)]))
        XCTAssertFalse(stalePause.ok, "Stale expectedRevision must be rejected atomically")

        // Terminal completed batch cannot be paused or resumed
        let termPause = await router.dispatch(IPCRequestEnvelope(command: "plugin.batchPause", idempotencyKey: UUID().uuidString, jsonPayload: ["batchId": .string("batch-v3-done"), "expectedRevision": .integer(5)]))
        XCTAssertFalse(termPause.ok, "Terminal completed batch must reject batchPause")

        // Cancelling batch-v3-2 must leave batch-v3-1 and its running job untouched
        let cancel2 = await router.dispatch(IPCRequestEnvelope(command: "plugin.batchCancel", idempotencyKey: UUID().uuidString, jsonPayload: ["batchId": .string("batch-v3-2"), "expectedRevision": .integer(0)]))
        XCTAssertTrue(cancel2.ok)
        let b1Still = try await db.query("SELECT state FROM plugin_scan_batches WHERE batch_id='batch-v3-1'")
        XCTAssertEqual(b1Still.first?.first, .text("running"))
        let j1Still = try await db.query("SELECT state FROM plugin_scan_jobs WHERE job_id='pjob-v3-1'")
        XCTAssertEqual(j1Still.first?.first, .text("running"))

        // Pausing the only running job in batch-v3-1 must reconcile parent batch to 'paused'
        let pauseJ1 = await router.dispatch(IPCRequestEnvelope(command: "plugin.jobPause", idempotencyKey: UUID().uuidString, jsonPayload: ["jobId": .string("pjob-v3-1"), "expectedRevision": .integer(1)]))
        XCTAssertTrue(pauseJ1.ok, "plugin.jobPause failed: \(String(describing: pauseJ1.error))")
        let b1AfterPause = try await db.query("SELECT state FROM plugin_scan_batches WHERE batch_id='batch-v3-1'")
        XCTAssertEqual(b1AfterPause.first?.first, .text("paused"))

        // H-03 / H-06 / M-01 / M-03: Setup project with native EQ + external plugin
        let wav = dir.appendingPathComponent("v3.wav")
        try writeWav(to: wav)
        let cResp = await router.dispatch(IPCRequestEnvelope(command: "project.create", idempotencyKey: UUID().uuidString, jsonPayload: ["name": .string("V3Sys"), "type": .string("beat_vocal")]))
        let pid = try XCTUnwrap(cResp.result?["projectId"])
        let fTok = await router.securityStore.registerURL(wav)
        let iResp = await router.dispatch(IPCRequestEnvelope(command: "asset.import", projectId: pid, expectedRevision: 0, idempotencyKey: UUID().uuidString, jsonPayload: ["fileTokens": .array([.string(fTok)]), "policy": .string("same_song"), "duplicatePolicy": .string("skip")]))
        var rev = Int(iResp.result?["revision"] ?? "1") ?? 1
        let tRows = try await db.query("SELECT id FROM tracks WHERE project_id=?", params: [.text(pid)])
        guard case .text(let tid) = tRows.first?.first else { return XCTFail("Missing track") }

        // Create native EQ effect
        let eqResp = await router.dispatch(IPCRequestEnvelope(command: "effect.setMode", projectId: pid, expectedRevision: rev, idempotencyKey: UUID().uuidString, jsonPayload: ["effectId": .string("\(tid)::parametric_eq"), "mode": .string("manual")]))
        XCTAssertTrue(eqResp.ok)
        let nativeEqID = try XCTUnwrap(eqResp.result?["effectId"])
        rev = Int(eqResp.result?["revision"] ?? "\(rev)") ?? rev

        // H-06: plugin.setParams / plugin.setLocks / plugin.reorderEffect MUST reject native DSP effect IDs
        let badPlgParams = await router.dispatch(IPCRequestEnvelope(command: "plugin.setParams", projectId: pid, expectedRevision: rev, idempotencyKey: UUID().uuidString, jsonPayload: ["effectId": .string(nativeEqID), "values": .object(["0": .number(0.9)])]))
        XCTAssertFalse(badPlgParams.ok, "plugin.setParams must reject native DSP effect")
        let badPlgLocks = await router.dispatch(IPCRequestEnvelope(command: "plugin.setLocks", projectId: pid, expectedRevision: rev, idempotencyKey: UUID().uuidString, jsonPayload: ["effectId": .string(nativeEqID), "locked": .bool(true), "required": .bool(false), "nativeParamLocks": .array([])]))
        XCTAssertFalse(badPlgLocks.ok, "plugin.setLocks must reject native DSP effect")
        let badPlgReorder = await router.dispatch(IPCRequestEnvelope(command: "plugin.reorderEffect", projectId: pid, expectedRevision: rev, idempotencyKey: UUID().uuidString, jsonPayload: ["effectId": .string(nativeEqID), "insertIndex": .integer(0)]))
        XCTAssertFalse(badPlgReorder.ok, "plugin.reorderEffect must reject native DSP effect")

        // Add external plugin at insertIndex 0 (before native EQ)
        let addPlg = await router.dispatch(IPCRequestEnvelope(command: "plugin.addEffect", projectId: pid, expectedRevision: rev, idempotencyKey: UUID().uuidString, jsonPayload: [
            "targetId": .string(tid), "installationId": .string("inst-v3a"), "capabilityId": .null, "mode": .string("manual"), "required": .bool(false), "insertIndex": .integer(0),
        ]))
        XCTAssertTrue(addPlg.ok, "plugin.addEffect failed: \(String(describing: addPlg.error))")
        let extEffID = try XCTUnwrap(addPlg.result?["effectId"])
        rev = Int(addPlg.result?["revision"] ?? "\(rev)") ?? rev

        // M-03: Reorder external plugin and verify snapshot reflects insertIndex without leaking insertIndex into snapshot JSON
        let reorderPlg = await router.dispatch(IPCRequestEnvelope(command: "plugin.reorderEffect", projectId: pid, expectedRevision: rev, idempotencyKey: UUID().uuidString, jsonPayload: [
            "effectId": .string(extEffID), "insertIndex": .integer(0),
        ]))
        XCTAssertTrue(reorderPlg.ok, "plugin.reorderEffect failed: \(String(describing: reorderPlg.error))")
        rev = Int(reorderPlg.result?["revision"] ?? "\(rev)") ?? rev
        let snapAfterOrder = try ProjectSnapshot.build(archive: try await db.projectArchive(projectID: pid), intentJSON: nil, pluginContext: try await db.snapshotPluginContextAndModels(projectID: pid).pluginContext, verifiedModelPins: [])
        XCTAssertFalse(snapAfterOrder.json.contains("\"insertIndex\""), "insertIndex must not leak into canonical snapshot JSON")
        let snapVal = try JSONValue.decode(Data(snapAfterOrder.json.utf8))
        XCTAssertEqual(snapVal["effects"]?.array?.first?["id"], .string(extEffID), "insertIndex=0 must sort external plugin first")

        // H-03: plugin.setProjectPolicy records DraftHistory undo/redo AND VersionRestoration restores plugin_project_extensions
        let polResp = await router.dispatch(IPCRequestEnvelope(command: "plugin.setProjectPolicy", projectId: pid, expectedRevision: rev, idempotencyKey: UUID().uuidString, jsonPayload: ["policy": .string("manual")]))
        XCTAssertTrue(polResp.ok, "plugin.setProjectPolicy failed: \(String(describing: polResp.error))")
        rev = Int(polResp.result?["revision"] ?? "\(rev)") ?? rev
        let polRow1 = try await db.query("SELECT policy FROM plugin_project_extensions WHERE project_id=?", params: [.text(pid)])
        XCTAssertEqual(polRow1.first?.first, .text("manual"))

        // Save V2 snapshot with policy='manual'
        let ctxManual = try await db.snapshotPluginContextAndModels(projectID: pid)
        let snapManual = try ProjectSnapshot.build(archive: try await db.projectArchive(projectID: pid), intentJSON: nil, pluginContext: ctxManual.pluginContext, verifiedModelPins: [])
        let verId = "ver-v3-pol"
        let verDoc = try CanonicalJSON.serialize(["version": ["id": verId, "projectId": pid, "snapshotHash": snapManual.hash, "task": "mix_master", "outputs": []]])
        try await db.executeBatch([
            ("INSERT INTO snapshots(hash,project_id,revision,document) VALUES (?,?,?,?)", [.text(snapManual.hash), .text(pid), .int(Int64(rev)), .text(snapManual.json)]),
            ("INSERT INTO render_versions(id,project_id,snapshot_hash,parent_id,document) VALUES (?,?,?,NULL,?)", [.text(verId), .text(pid), .text(snapManual.hash), .text(verDoc)]),
        ])

        // Undo policy change -> should revert to no row / inherit
        let undoPol = try await db.moveDraftHistory(projectID: pid, expectedRevision: rev, redo: false)
        XCTAssertTrue(undoPol.ok, "Undo of plugin.setProjectPolicy failed: \(String(describing: undoPol.error))")
        rev = Int(undoPol.result?["revision"] ?? "\(rev)") ?? rev
        let polAfterUndo = try await db.query("SELECT policy FROM plugin_project_extensions WHERE project_id=?", params: [.text(pid)])
        XCTAssertTrue(polAfterUndo.isEmpty || polAfterUndo.first?.first == .text("inherit"))

        // Restore V2 version -> must restore plugin_project_extensions.policy = 'manual'
        let cHash = try await db.versionRestoreConfirmationHash(versionID: verId, projectID: pid, expectedRevision: rev)
        let restPol = try await db.restoreVersion(IPCRequestEnvelope(command: "version.restore", projectId: pid, expectedRevision: rev, idempotencyKey: UUID().uuidString, jsonPayload: ["versionId": .string(verId)]), confirmedHash: cHash)
        XCTAssertTrue(restPol.ok, "version.restore failed on pluginPolicy: \(String(describing: restPol.error))")
        rev = Int(restPol.result?["revision"] ?? "\(rev)") ?? rev
        let polAfterRestore = try await db.query("SELECT policy FROM plugin_project_extensions WHERE project_id=?", params: [.text(pid)])
        XCTAssertEqual(polAfterRestore.first?.first, .text("manual"))

        // M-01: Undo of plugin.setParams after pluginPin is locked MUST reject with history.lockChanged
        let setP1 = await router.dispatch(IPCRequestEnvelope(command: "plugin.setParams", projectId: pid, expectedRevision: rev, idempotencyKey: UUID().uuidString, jsonPayload: ["effectId": .string(extEffID), "values": .object(["0": .number(0.42)])]))
        XCTAssertTrue(setP1.ok)
        rev = Int(setP1.result?["revision"] ?? "\(rev)") ?? rev
        // Lock pluginPin directly (simulating out-of-band/prior lock guard check)
        try await db.executeBatch([
            ("UPDATE plugin_effect_pins SET document = json_set(document, '$.locked', json('true')) WHERE effect_id=?", [.text(extEffID)]),
        ])
        do {
            _ = try await db.moveDraftHistory(projectID: pid, expectedRevision: rev, redo: false)
            XCTFail("Undo must fail when pluginPin.locked == true")
        } catch DatabaseError.invalidMutation(let key) {
            XCTAssertEqual(key, "history.lockChanged")
        }
    }

    func testV3C02H07H08H09EffectCodecVariantsUnlockAndLimiterAuto() async throws {
        await MainActor.run {
            let store = StudioRegistryStore.shared

            // C-02: Variant selectors on a82_gate_expander, a142_declick, a144_plosive_breath
            func selectParam(_ id: ArtboardID, _ label: String) -> EffectParamSpec {
                EffectFixtures.all.first { $0.id == id }!.controls.first { $0.label == label }!
            }
            XCTAssertEqual(EffectParamCodec.selectOptions(for: selectParam(.a82_gate_expander, "Kiểu"), entry: nil, artboardID: .a82_gate_expander), ["Expander", "Gate"])
            XCTAssertEqual(EffectParamCodec.selectOptions(for: selectParam(.a142_declick, "Kiểu"), entry: nil, artboardID: .a142_declick), ["De-click", "De-crackle"])
            XCTAssertEqual(EffectParamCodec.selectOptions(for: selectParam(.a144_plosive_breath, "Kiểu"), entry: nil, artboardID: .a144_plosive_breath), ["De-plosive", "Breath"])

            let pbSpec = EffectFixtures.all.first { $0.id == .a144_plosive_breath }!
            let deplosive = EffectParamCodec.buildGroupedParams(spec: pbSpec, store: store, keyFor: { $0.id }, sliders: [:], toggles: [:], selects: ["Kiểu": "De-plosive"])
            XCTAssertNotNil(deplosive["deplosive"])
            XCTAssertNil(deplosive["breath"], "De-plosive variant must not emit orphan breath group")
            let breath = EffectParamCodec.buildGroupedParams(spec: pbSpec, store: store, keyFor: { $0.id }, sliders: [:], toggles: [:], selects: ["Kiểu": "Breath"])
            XCTAssertNotNil(breath["breath"])
            XCTAssertNil(breath["deplosive"], "Breath variant must not emit orphan deplosive group")

            let dcSpec = EffectFixtures.all.first { $0.id == .a142_declick }!
            let decrackle = EffectParamCodec.buildGroupedParams(spec: dcSpec, store: store, keyFor: { $0.id }, sliders: [:], toggles: [:], selects: ["Kiểu": "De-crackle"])
            XCTAssertNotNil(decrackle["decrackle"])
            XCTAssertNil(decrackle["declick"])

            // H-07: a88_timing unlocks when "Chỉnh biểu diễn" toggle is ON
            let timingSpec = EffectFixtures.all.first { $0.id == .a88_timing }!
            let timingOn = EffectParamCodec.buildGroupedParams(spec: timingSpec, store: store, keyFor: { $0.id }, sliders: [:], toggles: ["Chỉnh biểu diễn": true], selects: [:])
            XCTAssertNotNil(timingOn["timing"]?["timing.stretch"])
            XCTAssertNotNil(timingOn["timing"]?["timing.preserveFormant"])
            if let region = timingOn["timing"]?["timing.region"] { XCTAssertTrue(region is NSNull || region is [String:Int], "A region must be structured or null, never a label") }

            // H-08: a13_pitch_timing Key / scale options include "Auto" + keys, and "Auto" encodes key="auto" cleanly
            let keyOpts = EffectParamCodec.selectOptions(for: selectParam(.a13_pitch_timing, "Key / scale"), entry: nil, artboardID: .a13_pitch_timing)
            XCTAssertTrue(keyOpts.contains("Auto"))
            XCTAssertTrue(keyOpts.contains("C major"))
            let pitchSpec = EffectFixtures.all.first { $0.id == .a13_pitch_timing }!
            let pitchAuto = EffectParamCodec.buildGroupedParams(spec: pitchSpec, store: store, keyFor: { $0.id }, sliders: [:], toggles: ["Cho phép chỉnh pitch": true], selects: ["Key / scale": "Auto"])
            XCTAssertEqual(pitchAuto["pitch"]?["pitch.key"] as? String, "auto")
            XCTAssertNil(pitchAuto["pitch"]?["pitch.scale"])

            // H-09: a89_limiter Release "Auto" -> adaptiveRelease=true, numeric -> adaptiveRelease=false + release
            let limSpec = EffectFixtures.all.first { $0.id == .a89_limiter }!
            let limAuto = EffectParamCodec.buildGroupedParams(spec: limSpec, store: store, keyFor: { $0.id }, sliders: [:], toggles: [:], selects: ["Release": "Auto"])
            XCTAssertEqual(limAuto["limiter"]?["limiter.adaptiveRelease"] as? Bool, true)
            let limManual = EffectParamCodec.buildGroupedParams(spec: limSpec, store: store, keyFor: { $0.id }, sliders: [:], toggles: [:], selects: ["Release": "50 ms"])
            XCTAssertEqual(limManual["limiter"]?["limiter.adaptiveRelease"] as? Bool, false)
            XCTAssertEqual(limManual["limiter"]?["limiter.release"] as? Double, 50.0)
        }
    }

    func testV4AllBackendHydrationConsentAndMultiStemRegressions() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let (db, router, _, _, _) = try await setupStack(in: dir)

        // H-02: Typed plugin.batchStart with 0 eligible unscanned plugins must commit state='completed' (no orphan 'running' batch)
        let emptyBatch = await router.dispatch(IPCRequestEnvelope(
            command: "plugin.batchStart",
            idempotencyKey: UUID().uuidString,
            jsonPayload: ["scope": .string("unscanned"), "installationIds": .array([]), "inventoryRevision": .integer(0)]
        ))
        XCTAssertTrue(emptyBatch.ok, "Empty typed batchStart failed: \(String(describing: emptyBatch.error))")
        XCTAssertEqual(emptyBatch.result?["queuedJobs"], "0")
        XCTAssertEqual(emptyBatch.result?["state"], "completed")
        let emptyBid = try XCTUnwrap(emptyBatch.result?["batchId"])
        let emptyRow = try await db.query("SELECT state FROM plugin_scan_batches WHERE batch_id=?", params: [.text(emptyBid)])
        XCTAssertEqual(emptyRow.first?.first, .text("completed"))

        // C-02 & H-02: Active running job pause succeeds with expectedRevision; atomic scan commit guard rejects paused job; same-state batch transitions rejected
        let fp = String(repeating: "7", count: 64)
        try await db.executeBatch([
            ("INSERT INTO plugin_catalog(plugin_id,identity_key,format,native_id,document) VALUES ('plg-v4','VST3:V4','VST3','/tmp/V4.vst3','{}')", []),
            ("INSERT INTO plugin_installations(installation_id,plugin_id,locator_token,fingerprint,availability,support,policy,scan_state,quarantined,revision,document) VALUES ('inst-v4','plg-v4','/tmp/V4.vst3',?,'present','unverified','auto','unscanned',0,0,'{}')", [.text(fp)]),
            ("INSERT INTO plugin_scan_batches(batch_id,scope,state,revision,document) VALUES ('batch-v4-run','selected','running',0,'{}')", []),
            ("INSERT INTO plugin_scan_jobs(job_id,batch_id,installation_id,fingerprint,state,queue_order,revision,seq,document) VALUES ('pjob-v4-run','batch-v4-run','inst-v4',?,'running',0,1,0,'{}')", [.text(fp)]),
        ])
        // Illegal running -> running transition must fail
        let noopResume = await router.dispatch(IPCRequestEnvelope(
            command: "plugin.batchResume", idempotencyKey: UUID().uuidString,
            jsonPayload: ["batchId": .string("batch-v4-run"), "expectedRevision": .integer(0)]
        ))
        XCTAssertFalse(noopResume.ok)
        XCTAssertEqual(noopResume.error?.messageKey, "plugin.batch.invalidTransition")

        // Pausing actively running job with expectedRevision=1 must succeed (transition-first CAS)
        let pauseJob = await router.dispatch(IPCRequestEnvelope(
            command: "plugin.jobPause", idempotencyKey: UUID().uuidString,
            jsonPayload: ["jobId": .string("pjob-v4-run"), "expectedRevision": .integer(1)]
        ))
        XCTAssertTrue(pauseJob.ok, "plugin.jobPause failed: \(String(describing: pauseJob.error))")
        XCTAssertEqual(pauseJob.result?["revision"], "2")
        XCTAssertEqual(pauseJob.result?["state"], "paused")

        // Atomic scan commit guard must reject stale scan writeback for paused job
        let committedStale = try await db.pluginCommitScanResultAtomic(
            jobId: "pjob-v4-run",
            statements: [("UPDATE plugin_installations SET scan_state='completed' WHERE installation_id='inst-v4'", [])]
        )
        XCTAssertFalse(committedStale, "pluginCommitScanResultAtomic must abort when job is no longer running")
        let instState = try await db.query("SELECT scan_state FROM plugin_installations WHERE installation_id='inst-v4'")
        XCTAssertEqual(instState.first?.first, .text("unscanned"))

        // Illegal paused -> paused transition must fail
        let pausedBatchRevRow = try await db.query("SELECT revision FROM plugin_scan_batches WHERE batch_id='batch-v4-run'")
        guard case .int(let pausedRev) = pausedBatchRevRow.first?.first else { return XCTFail("Missing batch rev") }
        let noopPause = await router.dispatch(IPCRequestEnvelope(
            command: "plugin.batchPause", idempotencyKey: UUID().uuidString,
            jsonPayload: ["batchId": .string("batch-v4-run"), "expectedRevision": .integer(pausedRev)]
        ))
        XCTAssertFalse(noopPause.ok)
        XCTAssertEqual(noopPause.error?.messageKey, "plugin.batch.invalidTransition")

        // H-01: consent.set(kind: "timing") persists into ProjectSnapshot intent.permissions
        let wav = dir.appendingPathComponent("v4_timing.wav")
        try writeWav(to: wav)
        let cResp = await router.dispatch(IPCRequestEnvelope(command: "project.create", idempotencyKey: UUID().uuidString, jsonPayload: ["name": .string("V4Timing"), "type": .string("full_song")]))
        let pid = try XCTUnwrap(cResp.result?["projectId"])
        let fTok = await router.securityStore.registerURL(wav)
        let iResp = await router.dispatch(IPCRequestEnvelope(command: "asset.import", projectId: pid, expectedRevision: 0, idempotencyKey: UUID().uuidString, jsonPayload: ["fileTokens": .array([.string(fTok)]), "policy": .string("same_song"), "duplicatePolicy": .string("skip")]))
        var rev = Int(iResp.result?["revision"] ?? "1") ?? 1
        let tRows = try await db.query("SELECT t.id, a.sha256 FROM tracks t JOIN assets a ON a.id=t.asset_id WHERE t.project_id=?", params: [.text(pid)])
        guard let tRow = tRows.first, case .text(let tid) = tRow[0], case .text(let sha) = tRow[1] else { return XCTFail("Missing track") }
        let timingConsent = await router.dispatch(IPCRequestEnvelope(
            command: "consent.set", projectId: pid, expectedRevision: rev, idempotencyKey: UUID().uuidString,
            jsonPayload: ["trackId": .string(tid), "kind": .string("timing"), "region": .object(["startFrame": .integer(0), "endFrame": .integer(12000)]), "allowed": .bool(true), "sourceHash": .string(sha)]
        ))
        XCTAssertTrue(timingConsent.ok)
        rev = Int(timingConsent.result?["revision"] ?? "\(rev)") ?? rev
        let snapTiming = try ProjectSnapshot.build(archive: try await db.projectArchive(projectID: pid), intentJSON: nil)
        let snapTimingVal = try JSONValue.decode(Data(snapTiming.json.utf8))
        XCTAssertTrue((snapTimingVal["intent"]?["permissions"]?.array ?? []).contains(where: { $0["kind"] == .string("timing") && $0["allowed"] == .bool(true) }))

        // M-02: StudioUIState.hydrateLiveProject preserves JSON Bool vs numeric 0/1 cleanly
        let mockGraph = """
        {"projects":[{"id":"p-m02","name":"M02","type":"beat_vocal","sample_rate":48000,"revision":1,"document":"{}"}],"assets":[],"tracks":[],"buses":[{"id":"b-m","parent_id":null,"document":"{\\"type\\":\\"master\\"}"}],"effects":[{"id":"eff-lim","target_track_id":null,"target_bus_id":"b-m","document":"{\\"type\\":\\"limiter\\",\\"mode\\":\\"manual\\",\\"params\\":{\\"limiter.adaptiveRelease\\":true,\\"limiter.ceiling\\":0,\\"dehum.harmonics\\":1}}"}],"render_versions":[]}
        """
        await MainActor.run {
            let uiState = StudioUIState()
            try? uiState.hydrateLiveProject(id: "p-m02", name: "M02", graphJSON: mockGraph)
            let eff = uiState.liveEffects.first(where: { $0.id == "eff-lim" })
            XCTAssertEqual(eff?.params["limiter.adaptiveRelease"], "true")
            XCTAssertEqual(eff?.params["limiter.ceiling"], "0")
            XCTAssertEqual(eff?.params["dehum.harmonics"], "1")
        }

        // M-03: Repeated multi-stem exports into same directory with distinct stem base names both succeed cleanly
        let stemDir = dir.appendingPathComponent("artifacts/renders/v4-stems", isDirectory: true)
        try FileManager.default.createDirectory(at: stemDir, withIntermediateDirectories: true)
        let vPath = stemDir.appendingPathComponent("stem_vocals.wav")
        let iPath = stemDir.appendingPathComponent("stem_instrumental.wav")
        try writeWav(to: vPath, freq: 440)
        try writeWav(to: iPath, freq: 220)
        let vSha = try CanonicalJSON.sha256Hex(fileAt: vPath)
        let iSha = try CanonicalJSON.sha256Hex(fileAt: iPath)
        let sHash = String(repeating: "8", count: 64)
        let verDoc = try CanonicalJSON.serialize([
            "exportEligible": true,
            "version": [
                "id": "ver-v4-stems", "projectId": pid, "snapshotHash": sHash, "task": "separate_only", "state": "valid",
                "outputs": [
                    ["type": "stem_vocals", "artifactId": "art-v4-v", "sha256": vSha],
                    ["type": "stem_instrumental", "artifactId": "art-v4-i", "sha256": iSha],
                ],
            ],
        ])
        let qcDoc = try CanonicalJSON.serialize(["overall": "PASS", "gates": []])
        try await db.executeBatch([
            ("INSERT INTO snapshots(hash,project_id,revision,document) VALUES (?, ?, 0, '{}')", [.text(sHash), .text(pid)]),
            ("INSERT INTO render_versions(id,project_id,snapshot_hash,parent_id,document) VALUES ('ver-v4-stems',?,?,NULL,?)", [.text(pid), .text(sHash), .text(verDoc)]),
            ("INSERT INTO qc_reports(version_id,document) VALUES ('ver-v4-stems',?)", [.text(qcDoc)]),
            ("INSERT INTO artifacts(id,sha256,relative_path,kind,bytes,state) VALUES ('art-v4-v',?,'renders/v4-stems/stem_vocals.wav','stem_vocals',100,'ready')", [.text(vSha)]),
            ("INSERT INTO artifacts(id,sha256,relative_path,kind,bytes,state) VALUES ('art-v4-i',?,'renders/v4-stems/stem_instrumental.wav','stem_instrumental',100,'ready')", [.text(iSha)]),
            ("INSERT INTO version_artifacts(version_id,artifact_id,output_type) VALUES ('ver-v4-stems','art-v4-v','stem_vocals')", []),
            ("INSERT INTO version_artifacts(version_id,artifact_id,output_type) VALUES ('ver-v4-stems','art-v4-i','stem_instrumental')", []),
        ])
        let outFolder = dir.appendingPathComponent("repeat-stems", isDirectory: true)
        try FileManager.default.createDirectory(at: outFolder, withIntermediateDirectories: true)
        let folderTok = await router.securityStore.registerURL(outFolder)
        for fname in ["AutoMix_separated_stems_ver-v4.wav", "AutoMix_separated_stems_ver-v4_2.wav"] {
            let resp = await router.dispatch(IPCRequestEnvelope(
                command: "export.start", projectId: pid, idempotencyKey: UUID().uuidString,
                jsonPayload: [
                    "versionId": .string("ver-v4-stems"),
                    "spec": .object([
                        "versionId": .string("ver-v4-stems"), "outputTypes": .array([.string("separated_stems")]),
                        "format": .string("wav"), "rate": .integer(48000), "channels": .integer(2),
                        "destinationToken": .string(folderTok), "filename": .string(fname),
                        "collisionPolicy": .string("ask"), "bitDepth": .integer(24),
                    ]),
                ]
            ))
            XCTAssertTrue(resp.ok, "Multi-stem export failed for \(fname): \(String(describing: resp.error))")
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: outFolder.appendingPathComponent("AutoMix_separated_stems_ver-v4_vocals.wav").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: outFolder.appendingPathComponent("AutoMix_separated_stems_ver-v4_2_vocals.wav").path))
    }
}
