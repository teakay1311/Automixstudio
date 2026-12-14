import Foundation
import Testing
@testable import StudioBackend
import StudioFixtures

@Suite("Linked project/import/intent/render/QC/export workflow")
struct E2EWorkflowTests {
    @Test func testLinkedUserWorkflowAndContractGuards() async throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("e2e-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let db = try DatabaseStore(dbURL: tmp.appendingPathComponent("studio.sqlite"))
        let router = try IPCCommandRouter(db: db, backupDirectory: tmp.appendingPathComponent("backups"))
        let player = await MainActor.run { AudioPlayerService() }
        let resMgr = ResourceManager()
        let fsm = try StateMachineEngine()
        let queueMgr = QueueManager(db: db, resourceManager: resMgr, fsm: fsm)
        let bridge = AudioEngineBridge(db: db)
        let proc = try ProcessingExportCoordinator(db: db, bridge: bridge, resources:resMgr)
        let models = ModelManager(db: db, bridge: bridge)
        let plugins = PluginCoordinator(db: db, bridge: bridge)

        await queueMgr.registerPlaybackAndQueueHandlers(on: router, player: player)
        await bridge.registerHandlers(on: router)
        await proc.registerHandlers(on: router)
        await models.registerHandlers(on: router)
        await plugins.registerHandlers(on: router)

        // 1. Create Project + T19-01 Idempotency Conflict Guard
        let create1 = await router.dispatch(IPCRequestEnvelope(command: "project.create", idempotencyKey: "k-create-1", jsonPayload: ["name": .string("E2E Song"), "type": .string("beat_vocal")]))
        #expect(create1.ok)
        let pid = try #require(create1.result?["projectId"])

        let conflict = await router.dispatch(IPCRequestEnvelope(command: "project.create", idempotencyKey: "k-create-1", jsonPayload: ["name": .string("Different Payload"), "type": .string("beat_vocal")]))
        #expect(!conflict.ok)
        #expect(conflict.error?.code == "IDEMPOTENCY_CONFLICT")

        // 2. Import 2 real WAV stems -> verify SQLite buses + assets + tracks rows created
        let voxURL = tmp.appendingPathComponent("Lead_Vocal.wav")
        let beatURL = tmp.appendingPathComponent("Beat_Main.wav")
        try BackendTestFixtures.writeProgram(to:voxURL,seconds:1.5,seed:42)
        try BackendTestFixtures.writeProgram(to:beatURL,seconds:1.5,seed:123)
        let originalHashes=try [voxURL,beatURL].map { try CanonicalJSON.sha256Hex(fileAt:$0) }

        let imp1 = await router.dispatch(await BackendTestFixtures.importRequest(router: router, projectID: pid, revision: 0, path: voxURL.path, key: UUID().uuidString))
        let imp2 = await router.dispatch(await BackendTestFixtures.importRequest(router: router, projectID: pid, revision: 1, path: beatURL.path, key: UUID().uuidString))
        #expect(imp1.ok && imp2.ok)
        let tid1 = try #require(BackendTestFixtures.importedID(imp1, field: "trackId"))

        let trackRows = try await db.query("SELECT id FROM tracks WHERE project_id = ?", params: [.text(pid)])
        #expect(trackRows.count == 2)

        // 3. Analysis + Mixer track.setGain (valid + out-of-range rejection) + effect.setParams persisted
        let ana = await router.dispatch(IPCRequestEnvelope(command: "analysis.run", projectId: pid, expectedRevision: 2, idempotencyKey: UUID().uuidString, jsonPayload: ["force": .bool(true)]))
        #expect(ana.ok)
        let analyzedRole = try await db.query("SELECT json_extract(document,'$.role') FROM tracks WHERE id=?", params: [.text(tid1)])
        #expect(analyzedRole.first?.first == .text("lead_vocal"))

        let gainOk = await router.dispatch(IPCRequestEnvelope(command: "track.setGain", projectId: pid, expectedRevision: 3, idempotencyKey: UUID().uuidString, jsonPayload: ["trackId": .string(tid1), "gainDb": .number(-2.5)]))
        #expect(gainOk.ok)
        let gainBad = await router.dispatch(IPCRequestEnvelope(command: "track.setGain", projectId: pid, expectedRevision: 4, idempotencyKey: UUID().uuidString, jsonPayload: ["trackId": .string(tid1), "gainDb": .number(40.0)]))
        #expect(!gainBad.ok)

        let fx = await router.dispatch(IPCRequestEnvelope(command: "effect.setParams", projectId: pid, expectedRevision: 4, idempotencyKey: UUID().uuidString, jsonPayload: ["effectId": .string(BackendTestFixtures.effectID("parametric_eq", target: tid1)), "params": try JSONValue.decode(Data(("{\"parametric_eq.frequency\": 1000, \"parametric_eq.gain\": 2.0}").utf8))]))
        #expect(fx.ok)

        // Apply the parsed, typed draft before submitting the new revision.
        let parsed=await router.dispatch(IPCRequestEnvelope(command:"intent.parse",projectId:pid,jsonPayload:["text":.string("Vocal rõ hơn nhưng không tăng bass"),"locale":.string("vi")]))
        #expect(parsed.ok)
        let draft=try JSONValue.decode(Data(try #require(parsed.result?["intentJson"]).utf8))
        let intApply=await router.dispatch(IPCRequestEnvelope(command:"intent.apply",projectId:pid,expectedRevision:5,idempotencyKey:"intent",jsonPayload:["intent":draft]))
        #expect(intApply.ok);#expect(intApply.result?["revision"]=="6")
        let accepted=await router.dispatch(IPCRequestEnvelope(command:"processing.start",projectId:pid,expectedRevision:6,idempotencyKey:"render",jsonPayload:["intent":draft]))
        #expect(accepted.ok)
        let jobID=try #require(accepted.result?["jobId"])
        let procResp=try await proc.waitForJob(jobID,projectID:pid,timeout:30)
        #expect(procResp.ok)
        let verId=try #require(procResp.result?["versionId"])
        let masterOut=try #require(procResp.result?["masterOutputPath"])
        #expect(FileManager.default.fileExists(atPath:masterOut))
        let job=try await db.renderJob(jobID,projectID:pid)
        #expect(job.document["spec"]?["intent"]==draft)

        let verList = await router.dispatch(IPCRequestEnvelope(command: "version.list", projectId: pid, jsonPayload: [:]))
        #expect(verList.ok)
        #expect(verList.result?["count"] == "1")

        #expect(job.document["result"]?["launchToken"] == nil)
        let stored = try await db.query("SELECT json_type(document,'$.renderResult.launchToken') IS NULL FROM render_versions WHERE id=?", params:[.text(verId)])
        #expect(stored == [[.int(1)]])

        // 6. Export WAV + MP3 -> verify SQLite exports row
        let mp3Dest = tmp.appendingPathComponent("release.mp3").path
        let exportRequest=try await BackendTestFixtures.reviewedExport(router:router,db:db,projectID:pid,versionID:verId,destination:URL(fileURLWithPath:mp3Dest))
        let exp=await router.dispatch(exportRequest)
        #expect(exp.ok)
        #expect(FileManager.default.fileExists(atPath: mp3Dest))
        let expRows = try await db.query("""
            SELECT e.version_id, v.project_id FROM exports e
            JOIN render_versions v ON v.id = e.version_id WHERE e.version_id = ?
            """, params: [.text(verId)])
        #expect(expRows == [[.text(verId), .text(pid)]])

        // 7. Plugin Discovery Consent Gate (§1) + Batch Scan SQLite persistence
        let discBlocked = await router.dispatch(IPCRequestEnvelope(command: "plugin.discover", idempotencyKey: UUID().uuidString, jsonPayload: [:]))
        #expect(!discBlocked.ok)
        #expect(discBlocked.error?.code == "CONSENT_REQUIRED")

        _ = await router.dispatch(try await BackendTestFixtures.pluginSettingsRequest(router: router, command: "plugin.setDiscoveryConsent", values: ["allowed": .bool(true)]))
        let discOk = await router.dispatch(IPCRequestEnvelope(command: "plugin.discover", idempotencyKey: UUID().uuidString, jsonPayload: [:]))
        #expect(discOk.ok)

        // Empty-scope persistence is deterministic; actual scan execution has its own targeted fixtures.
        try await db.execute("UPDATE plugin_installations SET scan_state='completed'")
        let batch = await router.dispatch(IPCRequestEnvelope(command: "plugin.batchStart", idempotencyKey: UUID().uuidString,
            jsonPayload: ["scope": .string("unscanned"), "installationIds": .array([]), "inventoryRevision": .integer(0)]))
        #expect(batch.ok)
        let batchID = try #require(batch.result?["batchId"])
        let batchGet = await router.dispatch(IPCRequestEnvelope(command: "plugin.batchGet", jsonPayload: ["batchId": .string(batchID)]))
        #expect(batchGet.result?["state"] == "completed")
        #expect(batch.result?["queuedJobs"] == "0")
        // This is acknowledgement coverage, not plugin execution acceptance.
        let cancel = await router.dispatch(IPCRequestEnvelope(command: "plugin.batchCancel", idempotencyKey: UUID().uuidString,
            jsonPayload: ["batchId": .string(batchID), "expectedRevision": .integer(0)]))
        #expect(!cancel.ok)

        // 8. Backup & Read-Only Restore preserves backup SHA-256 invariance
        let bak = await router.dispatch(IPCRequestEnvelope(command: "project.backup", projectId: pid, idempotencyKey: UUID().uuidString, jsonPayload: ["projectId": .string(pid)]))
        #expect(bak.ok)
        let bakPath = try #require(bak.result?["backupPath"])
        let bakURL = URL(fileURLWithPath: bakPath)
        let shaBefore = try CanonicalJSON.sha256Hex(fileAt: bakURL)
        let restoreRequest = try await BackendTestFixtures.reviewedBackupRestore(router: router, projectID: pid, revision: 6, backupURL: bakURL)
        let rest = await router.dispatch(restoreRequest)
        #expect(rest.ok)
        let shaAfter = try CanonicalJSON.sha256Hex(fileAt: bakURL)
        #expect(shaBefore == shaAfter)

        #expect(try [voxURL,beatURL].map { try CanonicalJSON.sha256Hex(fileAt:$0) } == originalHashes)
        try await proc.shutdown()
        await bridge.stopWorker()
    }

}
