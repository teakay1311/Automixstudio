import Foundation
import Darwin
import XCTest
import StudioFixtures
@testable import StudioBackend

@MainActor
final class NativeEditorLifecycleTests: XCTestCase {
    private func fixture(locked: Bool = false) async throws -> (DatabaseStore, IPCCommandRouter, PluginCoordinator, URL) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("NativeEditorQA-\(UUID().uuidString)")
        let db = try DatabaseStore(dbURL: root.appendingPathComponent("studio.sqlite"))
        let router = try IPCCommandRouter(db: db, backupDirectory: root.appendingPathComponent("backup"))
        let created = await router.dispatch(IPCRequestEnvelope(command: "project.create", projectId: "A", idempotencyKey: UUID().uuidString, jsonPayload: ["name": .string("QA"), "type": .string("beat_vocal")]))
        XCTAssertTrue(created.ok)
        let plugin = root.appendingPathComponent("QA.vst3"), state = Data("baseline-state".utf8)
        try Data("QA isolated native plugin".utf8).write(to: plugin)
        let fingerprint = try CanonicalJSON.sha256Hex(fileAt: plugin), hash = CanonicalJSON.sha256Hex(data: state)
        let artifacts = root.appendingPathComponent("artifacts")
        try FileManager.default.createDirectory(at: artifacts, withIntermediateDirectories: true)
        try state.write(to: artifacts.appendingPathComponent("baseline.bin"))
        let pin: [String: Any] = ["pluginId": "plugin", "installationId": "installation", "fingerprint": fingerprint, "format": "VST3",
            "environmentHash": String(repeating: "b", count: 64), "stateArtifactId": "baseline", "stateHash": hash,
            "locked": locked, "required": true, "nativeParamLocks": [], "nativeParams": ["0": 0.25]]
        let pinJSON = try CanonicalJSON.serialize(pin)
        let effectJSON = try CanonicalJSON.serialize(["type": "external_plugin", "mode": "manual", "pluginPin": pin, "params": [String: String]()])
        try await db.executeBatch([
            ("INSERT INTO buses VALUES('master','A',NULL,'{}')", []),
            ("INSERT INTO effects VALUES('effect','A',NULL,'master',?)", [.text(effectJSON)]),
            ("INSERT INTO artifacts VALUES('baseline',?,'baseline.bin','plugin_state',?,'ready')", [.text(hash), .int(Int64(state.count))]),
            ("INSERT INTO plugin_catalog VALUES('plugin','qa','VST3','qa','{}')", []),
            ("INSERT INTO plugin_installations VALUES('installation','plugin',? ,?,'present','manual','manual_only','completed',0,0,'{}')", [.text(plugin.path), .text(fingerprint)]),
            ("INSERT INTO plugin_effect_pins VALUES('effect','installation',NULL,'baseline',?)", [.text(pinJSON)])
        ])
        let binary = root.appendingPathComponent("NativeWorkers/build/PluginWorker")
        try FileManager.default.createDirectory(at: binary.deletingLastPathComponent(), withIntermediateDirectories: true)
        let script = """
        #!/usr/bin/env python3
        import os,sys,json,struct,base64
        from pathlib import Path
        if os.getpgrp()!=os.getpid():os.setpgid(0,0)
        opened=False
        value=0.25
        while True:
            h=sys.stdin.buffer.read(4)
            if not h:break
            r=json.loads(sys.stdin.buffer.read(struct.unpack('<I',h)[0]))
            op=r['op']
            with open('\(root.appendingPathComponent("calls").path)','a') as f:f.write(op+'\\n')
            out={'ok':True}
            if op=='hello':out['version']='6.1'
            if op=='openEditor':opened=True;value=0.8
            if op=='setParams':
                for p in r.get('params',[]):value=p.get('normalized',value)
            if op=='getState':out.update(stateBase64=base64.b64encode(b'edited-state' if opened else b'baseline-state').decode())
            if op=='readParams':out['parameters']=[{'nativeParamId':'0','normalized':value,'readOnly':False,'hidden':False,'meter':False}]
            out.update(seq=r['seq'],launchToken=os.environ['AUDIOSTUDIO_LAUNCH_TOKEN'])
            raw=json.dumps(out).encode();sys.stdout.buffer.write(struct.pack('<I',len(raw))+raw);sys.stdout.buffer.flush()
            if op=='shutdown':break
        """
        try script.write(to: binary, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: binary.path)
        let coordinator = PluginCoordinator(db: db, bridge: AudioEngineBridge(db: db), repoRoot: root)
        await coordinator.registerHandlers(on: router)
        return (db, router, coordinator, root)
    }

    private func open(_ router: IPCCommandRouter, revision: Int = 0) async -> IPCResponseEnvelope {
        await router.dispatch(IPCRequestEnvelope(command: "plugin.editorOpen", projectId: "A", expectedRevision: revision, idempotencyKey: "open", jsonPayload: ["effectId": .string("effect")]))
    }

    func testFailedOpenReceiptStopsUnacknowledgedWorkerAndReleasesLease() async throws {
        let (db, router, coordinator, root) = try await fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        try await db.execute("CREATE TRIGGER fail_editor_receipt BEFORE INSERT ON request_dedup WHEN NEW.idempotency_key='open' BEGIN SELECT RAISE(ABORT,'QA dedup failure'); END")
        let response = await open(router)
        XCTAssertFalse(response.ok)
        let sessions = await coordinator.editorSessions.count
        let busy = try await db.pluginHostIsBusy()
        XCTAssertEqual(sessions, 0)
        XCTAssertFalse(busy)
        await coordinator.cancelNativeEditors()
    }

    func testApplyRechecksRevokedInstallationPolicy() async throws {
        let (db, router, _, root) = try await fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let opened = await open(router)
        guard let sid = opened.result?["editorSessionId"] else { XCTFail("Missing editor session"); return }
        try await db.execute("UPDATE plugin_installations SET policy='disabled' WHERE installation_id='installation'")
        let before = try await db.query("SELECT document FROM effects WHERE id='effect'")
        let applied = await close(router, id: sid, apply: true)
        XCTAssertFalse(applied.ok)
        let after = try await db.query("SELECT document FROM effects WHERE id='effect'")
        XCTAssertEqual(after, before)
        let cancelled = await close(router, id: sid, apply: false, key: "cancel-revoked")
        XCTAssertTrue(cancelled.ok)
    }

    func testExitedEditorWorkerReleasesLeaseWithoutAnotherUIRequest() async throws {
        let (db, router, coordinator, root) = try await fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let opened = await open(router)
        guard let sid = opened.result?["editorSessionId"], let session = await coordinator.editorSessions[sid] else { XCTFail("Missing editor session"); return }
        await session.worker.stop()
        let busy = try await db.pluginHostIsBusy()
        XCTAssertFalse(busy, "A dead worker must not keep the render/scan lease until the user makes another editor request")
        await coordinator.cancelNativeEditors()
    }

    func testCrashedEditorWorkerReleasesLeaseAndExpiresReplay() async throws {
        let (db, router, coordinator, root) = try await fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let opened = await open(router)
        guard let sid = opened.result?["editorSessionId"], let session = await coordinator.editorSessions[sid],
              let pid = await session.worker.processIdentifier else { XCTFail("Missing QA worker"); return }
        XCTAssertEqual(kill(pid, SIGKILL), 0)
        var busy = true
        for _ in 0..<100 {
            busy = try await db.pluginHostIsBusy()
            if !busy { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertFalse(busy)
        let replay = await open(router)
        XCTAssertEqual(replay.error?.code, "EDITOR_SESSION_EXPIRED")
        await coordinator.cancelNativeEditors()
    }

    func testRemovingOwnerEffectClosesItsEditorAndPreservesOtherEffects() async throws {
        let (db, router, coordinator, root) = try await fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        try await db.execute("INSERT INTO effects VALUES('unrelated','A',NULL,'master','{\"type\":\"gain\",\"params\":{}}')")
        let opened = await open(router)
        XCTAssertTrue(opened.ok)
        let token = await router.securityStore.registerConfirmation(action: "plugin.removeEffect", entityID: "effect", contentHash: "A")
        let removed = await router.dispatch(IPCRequestEnvelope(command: "plugin.removeEffect", projectId: "A", expectedRevision: 0, idempotencyKey: "remove-owner",
            jsonPayload: ["effectId": .string("effect"), "confirmationToken": .string(token)]))
        XCTAssertTrue(removed.ok, removed.error?.messageKey ?? "")
        let busy = try await db.pluginHostIsBusy()
        XCTAssertFalse(busy)
        let remaining = try await db.query("SELECT id FROM effects WHERE project_id='A'")
        XCTAssertEqual(remaining, [[.text("unrelated")]])
        await coordinator.cancelNativeEditors()
    }

    func testApplyReceiptFailureRollsBackDraftAndNewStateFile() async throws {
        let (db, router, coordinator, root) = try await fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let opened = await open(router)
        guard let sid = opened.result?["editorSessionId"] else { XCTFail("Missing editor session"); return }
        let before = try await db.query("SELECT revision,document FROM projects WHERE id='A' UNION ALL SELECT 0,document FROM effects WHERE id='effect'")
        try await db.execute("CREATE TRIGGER fail_apply_receipt BEFORE INSERT ON request_dedup WHEN NEW.idempotency_key='close' BEGIN SELECT RAISE(ABORT,'QA dedup failure'); END")
        let applied = await close(router, id: sid, apply: true)
        XCTAssertFalse(applied.ok)
        let after = try await db.query("SELECT revision,document FROM projects WHERE id='A' UNION ALL SELECT 0,document FROM effects WHERE id='effect'")
        XCTAssertEqual(after, before)
        let artifacts = try await db.query("SELECT COUNT(*) FROM artifacts")
        XCTAssertEqual(artifacts, [[.int(1)]])
        let published = root.appendingPathComponent("artifacts/plugin-states/" + CanonicalJSON.sha256Hex(data: Data("edited-state".utf8)) + ".bin")
        XCTAssertFalse(FileManager.default.fileExists(atPath: published.path))
        let alive = await coordinator.nativeEditorSessionIsAlive(id: sid, projectID: "A")
        XCTAssertTrue(alive)
        let cancelled = await close(router, id: sid, apply: false, key: "cancel-after-failure")
        XCTAssertTrue(cancelled.ok)
    }

    func testAppliedEditorStateUndoRedoKeepsImmutableArtifacts() async throws {
        let (db, router, _, root) = try await fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let opened = await open(router)
        guard let sid = opened.result?["editorSessionId"] else { XCTFail("Missing editor session"); return }
        let applied = await close(router, id: sid, apply: true)
        XCTAssertTrue(applied.ok)
        _ = try await db.moveDraftHistory(projectID: "A", expectedRevision: 1, redo: false)
        let undone = try await db.query("SELECT json_extract(document,'$.pluginPin.stateArtifactId'),json_extract(document,'$.pluginPin.nativeParams.\"0\"') FROM effects WHERE id='effect'")
        XCTAssertEqual(undone, [[.text("baseline"), .double(0.25)]])
        _ = try await db.moveDraftHistory(projectID: "A", expectedRevision: 2, redo: true)
        let redone = try await db.query("SELECT json_extract(document,'$.pluginPin.stateHash'),json_extract(document,'$.pluginPin.nativeParams.\"0\"') FROM effects WHERE id='effect'")
        XCTAssertEqual(redone, [[.text(CanonicalJSON.sha256Hex(data: Data("edited-state".utf8))), .double(0.8)]])
        let artifacts = try await db.query("SELECT COUNT(*) FROM artifacts")
        XCTAssertEqual(artifacts, [[.int(2)]])
        XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent("artifacts/baseline.bin")), Data("baseline-state".utf8))
        let fk = try await db.query("PRAGMA foreign_key_check")
        XCTAssertEqual(fk, [])
    }

    private func close(_ router: IPCCommandRouter, id: String, apply: Bool, revision: Int = 0, key: String = "close") async -> IPCResponseEnvelope {
        await router.dispatch(IPCRequestEnvelope(command: "plugin.editorClose", projectId: "A", expectedRevision: revision, idempotencyKey: key, jsonPayload: ["editorSessionId": .string(id), "apply": .bool(apply)]))
    }

    func testEditorOpenUsesIsolatedWorkerAndCancelPreservesDraft() async throws {
        let (db, router, _, root) = try await fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let before = try await db.query("SELECT revision,document FROM projects WHERE id='A' UNION ALL SELECT 0,document FROM effects WHERE id='effect'")
        let opened = await open(router)
        XCTAssertTrue(opened.ok, opened.error?.messageKey ?? "")
        guard let sid = opened.result?["editorSessionId"] else { XCTFail("Missing editor session"); return }
        let calls = (try? String(contentsOf: root.appendingPathComponent("calls"), encoding: .utf8)) ?? ""
        XCTAssertTrue(calls.contains("openEditor\n"), "Open must contact the native worker, not just create a RAM dictionary")
        let cancelled = await close(router, id: sid, apply: false)
        XCTAssertTrue(cancelled.ok)
        let after = try await db.query("SELECT revision,document FROM projects WHERE id='A' UNION ALL SELECT 0,document FROM effects WHERE id='effect'")
        XCTAssertEqual(after, before)
        let artifacts = try await db.query("SELECT COUNT(*) FROM artifacts")
        XCTAssertEqual(artifacts, [[.int(1)]])
    }

    func testEditorApplyReadsStateAndParamsCommitsCASAndReplaysWithoutDuplicate() async throws {
        let (db, router, _, root) = try await fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let opened = await open(router)
        guard let sid = opened.result?["editorSessionId"] else { XCTFail(opened.error?.messageKey ?? "Missing editor session"); return }
        let response = await close(router, id: sid, apply: true)
        XCTAssertTrue(response.ok, response.error?.messageKey ?? "")
        XCTAssertEqual(response.result?["revision"], "1")
        let rows = try await db.query("SELECT p.revision,json_extract(p.document,'$.renderStale'),json_extract(e.document,'$.pluginPin.stateHash'),json_extract(e.document,'$.pluginPin.nativeParams.\"0\"') FROM projects p JOIN effects e ON e.project_id=p.id WHERE e.id='effect'")
        XCTAssertEqual(rows, [[.int(1), .int(1), .text(CanonicalJSON.sha256Hex(data: Data("edited-state".utf8))), .double(0.8)]])
        let replay = await close(router, id: sid, apply: true)
        XCTAssertEqual(replay.result, response.result)
        let artifacts = try await db.query("SELECT COUNT(*) FROM artifacts")
        XCTAssertEqual(artifacts, [[.int(2)]])
        let source = try Data(contentsOf: root.appendingPathComponent("artifacts/baseline.bin"))
        XCTAssertEqual(source, Data("baseline-state".utf8))
        let fk = try await db.query("PRAGMA foreign_key_check")
        XCTAssertEqual(fk, [])
    }

    func testEditorApplyRejectsStaleRevisionAndLockedOpaqueChanges() async throws {
        for locked in [false, true] {
            let (db, router, _, root) = try await fixture(locked: locked)
            defer { try? FileManager.default.removeItem(at: root) }
            let opened = await open(router)
            guard let sid = opened.result?["editorSessionId"] else { XCTFail("Missing editor session"); continue }
            if !locked { try await db.execute("UPDATE projects SET revision=1,document=json_set(document,'$.revision',1,'$.name','keep') WHERE id='A'") }
            let before = try await db.query("SELECT document FROM effects WHERE id='effect'")
            let applied = await close(router, id: sid, apply: true)
            XCTAssertFalse(applied.ok, "Stale/locked editor state must never be silently committed")
            let after = try await db.query("SELECT document FROM effects WHERE id='effect'")
            XCTAssertEqual(after, before)
            let cancelled = await close(router, id: sid, apply: false, revision: locked ? 0 : 1, key: "cancel")
            XCTAssertTrue(cancelled.ok)
        }
    }

    func testEditorLeaseBlocksRenderAndScanClaimsAcrossConnectionsUntilCancel() async throws {
        let (db, router, _, root) = try await fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let opened = await open(router)
        guard let sid = opened.result?["editorSessionId"] else { XCTFail("Missing editor session"); return }
        let fp = try CanonicalJSON.sha256Hex(fileAt: root.appendingPathComponent("QA.vst3"))
        try await db.executeBatch([
            ("INSERT INTO snapshots VALUES(?,'A',0,'{}')", [.text(String(repeating: "e", count: 64))]),
            ("INSERT INTO jobs VALUES('waiting-render',?,NULL,'queued',0,'{}')", [.text(String(repeating: "e", count: 64))]),
            ("INSERT INTO plugin_installations VALUES('other-installation','plugin','other-qa',?,'present','manual','manual_only','unscanned',0,0,'{}')", [.text(fp)]),
            ("INSERT INTO plugin_scan_batches VALUES('other-batch','selected','running',0,'{}')", []),
            ("INSERT INTO plugin_scan_jobs VALUES('other-scan','other-batch','other-installation',?,'queued',0,0,0,'{}')", [.text(fp)])
        ])
        let other = try DatabaseStore(dbURL: root.appendingPathComponent("studio.sqlite"))
        let render = try await other.claimNextRenderJob(), scan = try await other.pluginClaimNextQueuedJobAtomic()
        XCTAssertNil(render)
        XCTAssertNil(scan.job)
        let cancelled = await close(router, id: sid, apply: false)
        XCTAssertTrue(cancelled.ok)
        let available = try await other.pluginHostIsBusy()
        XCTAssertFalse(available)
        let claimed = try await other.pluginClaimNextQueuedJobAtomic()
        XCTAssertEqual(claimed.job?.jobId, "other-scan")
        try await db.execute("UPDATE plugin_scan_jobs SET state='cancelled' WHERE job_id='other-scan'")
        let resumed = try await other.claimNextRenderJob()
        XCTAssertEqual(resumed?.id, "waiting-render")
    }

    func testEditorRejectsChangedStateAndBundleBeforeLaunchingWorker() async throws {
        for file in ["artifacts/baseline.bin", "QA.vst3"] {
            let (db, router, _, root) = try await fixture()
            defer { try? FileManager.default.removeItem(at: root) }
            try Data("changed QA bytes".utf8).write(to: root.appendingPathComponent(file))
            let result = await open(router)
            XCTAssertFalse(result.ok)
            XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("calls").path))
            let busy = try await db.pluginHostIsBusy()
            XCTAssertFalse(busy)
        }
    }

    func testEditorOpenReplayRejectsClosedSessionInsteadOfReportingItOpen() async throws {
        let (_, router, coordinator, root) = try await fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let first = await open(router), replay = await open(router)
        XCTAssertEqual(first.result, replay.result)
        guard let sid = first.result?["editorSessionId"] else { XCTFail("Missing editor session"); return }
        _ = await close(router, id: sid, apply: false)
        let expired = await open(router)
        XCTAssertFalse(expired.ok)
        XCTAssertEqual(expired.error?.code, "EDITOR_SESSION_EXPIRED")
        await coordinator.cancelNativeEditors()
    }

    func testBundleFingerprintMatchesPythonDirectoryOrder() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("PluginHashQA-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root.appendingPathComponent("a-dir"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try Data("root".utf8).write(to: root.appendingPathComponent("z.txt"))
        try Data("child".utf8).write(to: root.appendingPathComponent("a-dir/a.txt"))
        let expected = CanonicalJSON.sha256Hex(data: Data("z.txtroota-dir/a.txtchild".utf8))
        XCTAssertEqual(try PluginBundleFingerprint.hash(root), expected)
    }

    func testDeletingOwnerProjectClosesEditorAndReleasesItsLease() async throws {
        let (db, router, coordinator, root) = try await fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let opened = await open(router)
        XCTAssertTrue(opened.ok)
        let token = await router.securityStore.registerConfirmation(action: "project.delete", entityID: "A", contentHash: "A")
        let deleted = await router.dispatch(IPCRequestEnvelope(command: "project.delete", projectId: "A", expectedRevision: 0, idempotencyKey: "delete-owner",
            jsonPayload: ["projectId": .string("A"), "confirmationToken": .string(token)]))
        XCTAssertTrue(deleted.ok, deleted.error?.messageKey ?? "")
        let busy = try await db.pluginHostIsBusy()
        XCTAssertFalse(busy, "Deleting the owner cannot leave a hidden editor blocking all future renders")
        await coordinator.cancelNativeEditors()
    }
}
