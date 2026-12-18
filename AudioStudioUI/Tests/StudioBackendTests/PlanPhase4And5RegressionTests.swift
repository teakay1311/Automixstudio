import Foundation
import XCTest
import StudioFixtures
@testable import StudioBackend

@MainActor
final class PlanPhase4And5RegressionTests: XCTestCase {
    private func makeTempDir(_ name: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("\(name)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    func testBug15SecurityBookmarkStorePersistsAcrossRestart() async throws {
        let dir = try makeTempDir("BookmarkPersist")
        defer { try? FileManager.default.removeItem(at: dir) }
        let targetDir = dir.appendingPathComponent("PickedFolder", isDirectory: true)
        try FileManager.default.createDirectory(at: targetDir, withIntermediateDirectories: true)

        let db = try DatabaseStore(dbURL: dir.appendingPathComponent("studio.sqlite"))
        let store1 = SecurityBookmarkStore()
        await store1.attachDatabase(db)
        let token = await store1.registerURL(targetDir)
        let resolved1 = await store1.resolveURL(token: token)
        XCTAssertEqual(resolved1?.standardizedFileURL.resolvingSymlinksInPath().path, targetDir.standardizedFileURL.resolvingSymlinksInPath().path)

        // Simulate restart with a fresh SecurityBookmarkStore instance bound to the same DB
        let store2 = SecurityBookmarkStore()
        await store2.attachDatabase(db)
        let resolved2 = await store2.resolveURL(token: token)
        XCTAssertEqual(resolved2?.standardizedFileURL.resolvingSymlinksInPath().path, targetDir.standardizedFileURL.resolvingSymlinksInPath().path)
    }

    func testBug15CacheManagerEvictsOwnedPreviewAndRetainsUnmanagedFiles() async throws {
        let dir = try makeTempDir("CacheEvict")
        defer { try? FileManager.default.removeItem(at: dir) }
        let db = try DatabaseStore(dbURL: dir.appendingPathComponent("studio.sqlite"))
        let artifactsRoot = await db.artifactsRootURL()
        let previewsDir = artifactsRoot.appendingPathComponent("previews", isDirectory: true)
        try FileManager.default.createDirectory(at: previewsDir, withIntermediateDirectories: true)

        let staleFile = previewsDir.appendingPathComponent("old_preview.wav")
        try Data(repeating: 0x55, count: 4096).write(to: staleFile)
        let oldDate = Date().addingTimeInterval(-40 * 86_400)
        try FileManager.default.setAttributes([.modificationDate: oldDate], ofItemAtPath: staleFile.path)

        let owned = previewsDir.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:owned,withIntermediateDirectories:true)
        let file = owned.appendingPathComponent("b.wav"), data = Data(repeating:0x55,count:4096)
        try data.write(to:file)
        let lease = try DatabaseStore.acquirePreviewLease(directory:owned);lease.closeOnce()
        try await db.registerManagedPreview(directory:owned,projectID:"qa",snapshotHash:String(repeating:"a",count:64),files:["b.wav":CanonicalJSON.sha256Hex(data:data)])
        try await db.execute("UPDATE settings SET document=json_set(document,'$.createdAt',?) WHERE key LIKE 'preview.manifest.v1.%'",params:[.double(oldDate.timeIntervalSince1970)])
        let mgr = CacheManager(db: db)
        try await mgr.configure(maxGB: 10, maxAgeDays: 7)
        let evicted = try await mgr.evictIfNeeded()
        XCTAssertGreaterThanOrEqual(evicted.freedBytes, 4096)
        XCTAssertFalse(FileManager.default.fileExists(atPath: owned.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: staleFile.path))
    }

    func testReg04ReconcilePreservesDiagnoseScanStateAndAvoidsSeqCollision() async throws {
        let dir = try makeTempDir("Reg04Reconcile")
        defer { try? FileManager.default.removeItem(at: dir) }
        let db = try DatabaseStore(dbURL: dir.appendingPathComponent("studio.sqlite"))
        let fp = String(repeating: "a", count: 64)
        try await db.executeBatch([
            ("INSERT INTO plugin_catalog(plugin_id,identity_key,format,native_id,document) VALUES('plug-1','VST3:Test','VST3','/tmp/fake.vst3','{}')", []),
            ("INSERT INTO plugin_installations(installation_id,plugin_id,locator_token,fingerprint,availability,support,policy,scan_state,quarantined,revision,document) VALUES('inst-1','plug-1','/tmp/fake.vst3',?,'present','auto','auto','completed',0,1,'{}')", [.text(fp)]),
            ("INSERT INTO plugin_scan_jobs(job_id,batch_id,installation_id,fingerprint,state,queue_order,revision,seq,document) VALUES('job-diag',NULL,'inst-1',?,'running',0,1,1,?)", [.text(fp), .text(#"{"kind":"diagnose"}"#)]),
            ("INSERT INTO plugin_scan_events(job_id,seq,document) VALUES('job-diag',0,'{}')", []),
            ("INSERT INTO plugin_scan_events(job_id,seq,document) VALUES('job-diag',1,'{}')", []),
        ])
        try await db.reconcilePluginScanRecords()

        let instRows = try await db.query("SELECT scan_state FROM plugin_installations WHERE installation_id='inst-1'")
        XCTAssertEqual(instRows.first, [.text("completed")], "Interrupted diagnose job must not wipe completed scan_state")

        let jobRows = try await db.query("SELECT state FROM plugin_scan_jobs WHERE job_id='job-diag'")
        XCTAssertEqual(jobRows.first, [.text("paused")])

        let seqRows = try await db.query("SELECT MAX(seq) FROM plugin_scan_events WHERE job_id='job-diag'")
        XCTAssertEqual(seqRows.first, [.int(2)], "Reconciliation event must append at MAX(seq) + 1")
    }

    func testBug15PluginPickerAndSetPolicyGuards() async throws {
        let dir = try makeTempDir("PluginGuards")
        defer { try? FileManager.default.removeItem(at: dir) }
        let db = try DatabaseStore(dbURL: dir.appendingPathComponent("studio.sqlite"))
        let router = try IPCCommandRouter(db: db, backupDirectory: dir.appendingPathComponent("backups"))
        let bridge = AudioEngineBridge(db: db)
        let coord = PluginCoordinator(db: db, bridge: bridge)
        await coord.registerHandlers(on: router)

        let created = await router.dispatch(IPCRequestEnvelope(command: "project.create", projectId: "P1", idempotencyKey: UUID().uuidString, jsonPayload: ["name": .string("P1"), "type": .string("beat_vocal")]))
        XCTAssertTrue(created.ok)

        let fpOk = String(repeating: "b", count: 64)
        let fpQ = String(repeating: "c", count: 64)
        let envHash = String(repeating: "e", count: 64)
        let profHash = String(repeating: "f", count: 64)
        try await db.executeBatch([
            ("INSERT INTO plugin_catalog(plugin_id,identity_key,format,native_id,document) VALUES('plug-ok','VST3:CleanEQ','VST3','/tmp/ok.vst3','{}')", []),
            ("INSERT INTO plugin_catalog(plugin_id,identity_key,format,native_id,document) VALUES('plug-q','VST3:BadEQ','VST3','/tmp/q.vst3','{}')", []),
            ("INSERT INTO plugin_installations(installation_id,plugin_id,locator_token,fingerprint,availability,support,policy,scan_state,quarantined,revision,document) VALUES('inst-ok','plug-ok','/tmp/ok.vst3',?,'present','auto','manual_only','completed',0,1,'{}')", [.text(fpOk)]),
            ("INSERT INTO plugin_installations(installation_id,plugin_id,locator_token,fingerprint,availability,support,policy,scan_state,quarantined,revision,document) VALUES('inst-q','plug-q','/tmp/q.vst3',?,'present','unverified','manual_only','unscanned',1,1,'{}')", [.text(fpQ)]),
            ("INSERT INTO plugin_profiles(profile_id,installation_id,fingerprint,environment_hash,profile_hash,created_at,document) VALUES('prof-ok','inst-ok',?,?,?,'2026-12-11T00:00:00Z',?)", [.text(fpOk), .text(envHash), .text(profHash), .text(#"{"support":"auto","capabilities":[{"capabilityId":"cap-eq","effectType":"parametric_eq","state":"verified"}]}"#)]),
            ("INSERT INTO plugin_active_profiles(installation_id,profile_id) VALUES('inst-ok','prof-ok')", []),
        ])

        // setPolicy must reject enabling auto on quarantined/unverified plugin
        let badPol = await router.dispatch(IPCRequestEnvelope(
            command: "plugin.setPolicy",
            idempotencyKey: UUID().uuidString,
            jsonPayload: ["installationId": .string("inst-q"), "policy": .string("auto"), "expectedRevision": .integer(1)]
        ))
        XCTAssertFalse(badPol.ok)

        // setPolicy succeeds on verified present non-quarantined plugin
        let goodPol = await router.dispatch(IPCRequestEnvelope(
            command: "plugin.setPolicy",
            idempotencyKey: UUID().uuidString,
            jsonPayload: ["installationId": .string("inst-ok"), "policy": .string("auto"), "expectedRevision": .integer(1)]
        ))
        XCTAssertTrue(goodPol.ok)

        // plugin.picker returns inst-ok and excludes quarantined inst-q
        let picker = await router.dispatch(IPCRequestEnvelope(
            command: "plugin.picker",
            projectId: "P1",
            expectedRevision: 0,
            jsonPayload: ["targetId": .string("master"), "effectType": .string("parametric_eq"), "mode": .string("auto")]
        ))
        XCTAssertTrue(picker.ok)
        let itemsJson = picker.result?["itemsJson"] ?? ""
        XCTAssertTrue(itemsJson.contains("inst-ok"))
        XCTAssertFalse(itemsJson.contains("inst-q"))
    }

    func testBug17LicenseAcceptRollsBackOnDedupFailure() async throws {
        let dir = try makeTempDir("LicenseAtomic")
        defer { try? FileManager.default.removeItem(at: dir) }
        let db = try DatabaseStore(dbURL: dir.appendingPathComponent("studio.sqlite"))
        let router = try IPCCommandRouter(db: db, backupDirectory: dir.appendingPathComponent("backups"))
        try await db.execute("CREATE TRIGGER fail_license_dedup BEFORE INSERT ON request_dedup WHEN NEW.idempotency_key='fail-lic' BEGIN SELECT RAISE(ABORT,'dedup fail'); END")

        let resp = await router.dispatch(IPCRequestEnvelope(
            command: "license.accept",
            idempotencyKey: "fail-lic",
            jsonPayload: ["modelId": .string("htdemucs-mlx"), "licenseHash": .string(String(repeating: "a", count: 64))]
        ))
        XCTAssertFalse(resp.ok)
        let rows = try await db.query("SELECT key FROM settings WHERE key LIKE 'license.accepted.%'")
        XCTAssertTrue(rows.isEmpty, "Failed license.accept must roll back settings row")
    }
}
