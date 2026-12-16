import Foundation
import XCTest
import StudioFixtures
@testable import StudioBackend

@MainActor
final class QueueRecoveryRegressionTests: XCTestCase {
    private func fixture() throws -> (DatabaseStore, IPCCommandRouter) {
        let base = ProcessInfo.processInfo.environment["AUTOMIX_QA_ROOT"].map { URL(fileURLWithPath: $0) } ?? FileManager.default.temporaryDirectory
        let root = base.appendingPathComponent("QueueRecovery-\(UUID().uuidString)")
        let db = try DatabaseStore(dbURL: root.appendingPathComponent("studio.sqlite"))
        return (db, try IPCCommandRouter(db: db, backupDirectory: root.appendingPathComponent("backup")))
    }

    private func seedScans(_ db: DatabaseStore) async throws {
        try await db.execute("INSERT INTO plugin_catalog VALUES('plugin','qa-plugin','VST3','qa-plugin','{}')")
        try await db.execute("INSERT INTO plugin_scan_batches VALUES('batch','all','running',0,'{}')")
        for (index, state) in ["running", "pause_requested", "cancel_requested", "queued"].enumerated() {
            let id = "installation-\(index)", hash = String(repeating: "a", count: 64)
            try await db.executeBatch([
                ("INSERT INTO plugin_installations VALUES(?,'plugin',?,?,'present','manual','manual_only','scanning',0,0,'{}')", [.text(id), .text(id), .text(hash)]),
                ("INSERT INTO plugin_scan_jobs VALUES(?,'batch',?,?,?,0,0,0,'{}')", [.text("job-\(index)"), .text(id), .text(hash), .text(state)])
            ])
        }
    }

    func testB05OwningSchedulerRecoversInterruptedScanBatch() async throws {
        let (db, router) = try fixture()
        try await seedScans(db)
        let coordinator = try ProcessingExportCoordinator(db: db, bridge: AudioEngineBridge(db: db))
        await coordinator.registerHandlers(on: router)
        let jobs = try await db.query("SELECT state FROM plugin_scan_jobs ORDER BY job_id")
        XCTAssertEqual(jobs, [[.text("paused")], [.text("paused")], [.text("cancelled")], [.text("paused")]])
        let batches = try await db.query("SELECT state FROM plugin_scan_batches WHERE batch_id='batch'")
        XCTAssertEqual(batches.first, [.text("paused")])
        let active = try await db.query("SELECT COUNT(*) FROM plugin_scan_jobs WHERE state IN ('queued','running','pause_requested','cancel_requested')")
        XCTAssertEqual(active.first, [.int(0)], "Recovered scans must not starve audio render scheduling")
    }

    func testB05SecondCoordinatorCannotRecoverAnotherOwnersScan() async throws {
        let (db, router) = try fixture()
        let owner = try ProcessingExportCoordinator(db: db, bridge: AudioEngineBridge(db: db))
        await owner.registerHandlers(on: router)
        try await seedScans(db)
        let second = try ProcessingExportCoordinator(db: db, bridge: AudioEngineBridge(db: db))
        await second.registerHandlers(on: router)
        let states = try await db.query("SELECT state FROM plugin_scan_jobs WHERE job_id='job-0'")
        XCTAssertEqual(states.first, [.text("running")])
        _ = owner
    }

    func testSafeTargetUsesPublishedJobAndCannotOverwriteANewerRevision() async throws {
        let (db, router) = try fixture()
        let created = await router.dispatch(IPCRequestEnvelope(command: "project.create", projectId: "A",
            idempotencyKey: "create", jsonPayload: ["name": .string("QA"), "type": .string("beat_vocal")]))
        XCTAssertTrue(created.ok)
        let coordinator = try ProcessingExportCoordinator(db: db, bridge: AudioEngineBridge(db: db))
        await coordinator.registerHandlers(on: router)
        let hash = String(repeating: "a", count: 64)
        let doc = """
        {"spec":{"revision":0,"projectId":"A"},"versionId":"v","publication":"committed",
         "result":{"versionId":"v","snapshotHash":"\(hash)","qcOverall":"WARN",
                   "master":{"steppedDown":true,"achievedLUFS":-16.2,"safeLoudnessTargetLUFS":-16}}}
        """
        try await db.execute("INSERT INTO snapshots VALUES(?,'A',0,'{}')", params: [.text(hash)])
        try await db.execute("INSERT INTO jobs VALUES('j',?,NULL,'partial',0,?)", params: [.text(hash), .text(doc)])
        try await db.execute("UPDATE projects SET document=json_set(document,'$.currentVersionId','v') WHERE id='A'")
        let request = IPCRequestEnvelope(command: "processing.acceptSafeLoudness", projectId: "A",
            idempotencyKey: "accept", jsonPayload: ["jobId": .string("j")])
        for _ in 0..<2 {
            let response = await router.dispatch(request)
            XCTAssertTrue(response.ok, response.error?.messageKey ?? "")
        }
        let stale = await router.dispatch(IPCRequestEnvelope(command: "processing.acceptSafeLoudness", projectId: "A",
            idempotencyKey: "stale", jsonPayload: ["jobId": .string("j")]))
        XCTAssertFalse(stale.ok)
        let saved = try await db.projectIntent(projectID: "A")
        XCTAssertEqual(saved.revision, 1)
        XCTAssertEqual(saved.intent["loudness"]?["targetLUFS"]?.number, -16)
        try await coordinator.shutdown()
    }

    func testB16CancelWaitingAndUnownedPausingJobsEndsInCancelled() async throws {
        let (db, router) = try fixture()
        let created = await router.dispatch(IPCRequestEnvelope(command: "project.create", projectId: "A", idempotencyKey: UUID().uuidString, jsonPayload: ["name": .string("QA"), "type": .string("beat_vocal")]))
        XCTAssertTrue(created.ok)
        let coordinator = try ProcessingExportCoordinator(db: db, bridge: AudioEngineBridge(db: db))
        await coordinator.registerHandlers(on: router)
        try await db.execute("INSERT INTO snapshots VALUES(?,'A',0,'{}')", params: [.text(String(repeating: "a", count: 64))])
        for state in ["waitingForConsent", "waitingForModel", "pausing"] {
            try await db.execute("INSERT INTO jobs VALUES(?,?,NULL,?,0,'{}')", params: [.text(state), .text(String(repeating: "a", count: 64)), .text(state)])
            let request = IPCRequestEnvelope(command: "processing.cancel", projectId: "A", idempotencyKey: "cancel-" + state, jsonPayload: ["jobId": .string(state)])
            let result = await router.dispatch(request)
            XCTAssertTrue(result.ok, result.error?.messageKey ?? "")
            let job = try await db.renderJob(state, projectID: "A")
            XCTAssertEqual(job.state, "cancelled")
            let replay = await router.dispatch(request)
            XCTAssertTrue(replay.ok)
        }
    }

    func testB16AnalysisCancelCannotModifyARenderJob() async throws {
        let (db, router) = try fixture()
        let created = await router.dispatch(IPCRequestEnvelope(command: "project.create", projectId: "A", idempotencyKey: UUID().uuidString, jsonPayload: ["name": .string("QA"), "type": .string("beat_vocal")]))
        XCTAssertTrue(created.ok)
        let bridge = AudioEngineBridge(db: db)
        await bridge.registerHandlers(on: router)
        try await db.execute("INSERT INTO snapshots VALUES(?,'A',0,'{}')", params: [.text(String(repeating: "a", count: 64))])
        try await db.execute("INSERT INTO jobs VALUES('render',?,NULL,'running',0,'{}')", params: [.text(String(repeating: "a", count: 64))])
        let result = await router.dispatch(IPCRequestEnvelope(command: "analysis.cancel", projectId: "A", idempotencyKey: "cancel-analysis", jsonPayload: ["jobId": .string("render")]))
        XCTAssertFalse(result.ok)
        let job = try await db.renderJob("render", projectID: "A")
        XCTAssertEqual(job.state, "running")
    }

    func testB16AnalysisCancellationOwnsItsSessionAndProject() async throws {
        let (db, router) = try fixture()
        let root = (await db.dbURL).deletingLastPathComponent()
        let executable = root.appendingPathComponent("AudioEngine/.venv/bin/python")
        let started = root.appendingPathComponent("analysis-started")
        try FileManager.default.createDirectory(at: executable.deletingLastPathComponent(), withIntermediateDirectories: true)
        let script = """
        #!/usr/bin/env python3
        import json,os,struct,sys,time
        from pathlib import Path
        if os.getpgrp()!=os.getpid():os.setpgid(0,0)
        while True:
            header=sys.stdin.buffer.read(4)
            if not header:break
            request=json.loads(sys.stdin.buffer.read(struct.unpack('<I',header)[0]))
            if request['op']=='analysis.run':
                Path('\(started.path)').write_text('started')
                time.sleep(30)
            reply={'ok':True,'version':'6.0','seq':request.get('seq'),'launchToken':os.environ['AUDIOSTUDIO_LAUNCH_TOKEN']}
            raw=json.dumps(reply).encode()
            sys.stdout.buffer.write(struct.pack('<I',len(raw))+raw)
            sys.stdout.buffer.flush()
        """
        try script.write(to: executable, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
        let created = await router.dispatch(IPCRequestEnvelope(command: "project.create", projectId: "A", idempotencyKey: UUID().uuidString, jsonPayload: ["name": .string("QA"), "type": .string("beat_vocal")]))
        XCTAssertTrue(created.ok)
        try await db.executeBatch([
            ("INSERT INTO assets VALUES('asset','A',?,'source',?)", [.text(String(repeating: "a", count: 64)), .text(#"{"path":"qa.wav"}"#)]),
            ("INSERT INTO buses VALUES('bus','A',NULL,'{}')", []),
            ("INSERT INTO tracks VALUES('track','A','asset','bus','{}')", [])
        ])
        let bridge = AudioEngineBridge(db: db, repoRoot: root)
        await bridge.registerHandlers(on: router)
        let request = IPCRequestEnvelope(requestId: "qa-analysis", command: "analysis.run", projectId: "A", expectedRevision: 0, idempotencyKey: "analysis", jsonPayload: ["force": .bool(true)])
        let analysis = Task { await router.dispatch(request) }
        let deadline = Date().addingTimeInterval(5)
        while !FileManager.default.fileExists(atPath: started.path), Date() < deadline { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(FileManager.default.fileExists(atPath: started.path))
        let foreign = await router.dispatch(IPCRequestEnvelope(command: "analysis.cancel", projectId: "B", idempotencyKey: "foreign-cancel", jsonPayload: ["jobId": .string(request.requestId)]))
        XCTAssertFalse(foreign.ok)
        let began = Date()
        let cancelled = await router.dispatch(IPCRequestEnvelope(command: "analysis.cancel", projectId: "A", idempotencyKey: "cancel", jsonPayload: ["jobId": .string(request.requestId)]))
        XCTAssertTrue(cancelled.ok)
        XCTAssertEqual(cancelled.result?["cancelled"], "true")
        let finished = await analysis.value
        XCTAssertFalse(finished.ok)
        XCTAssertEqual(finished.error?.code, "CANCELLED")
        XCTAssertLessThan(Date().timeIntervalSince(began), 2)
        let revision = try await db.query("SELECT revision FROM projects WHERE id='A'")
        XCTAssertEqual(revision.first, [.int(0)])
    }
}
