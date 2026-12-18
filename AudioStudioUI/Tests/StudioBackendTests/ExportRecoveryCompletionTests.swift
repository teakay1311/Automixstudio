import Foundation
import XCTest
@testable import StudioBackend
import StudioFixtures

@MainActor
final class ExportRecoveryCompletionTests: XCTestCase {
    private let snapshot = String(repeating: "a", count: 64)

    private func fixture() async throws -> (DatabaseStore, IPCCommandRouter, URL) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("export-recovery-\(UUID().uuidString)")
        let db = try DatabaseStore(dbURL: root.appendingPathComponent("studio.sqlite"))
        let router = try IPCCommandRouter(db: db, backupDirectory: root.appendingPathComponent("backups"))
        let response = await router.dispatch(IPCRequestEnvelope(command: "project.create", projectId: "A", idempotencyKey: "create", jsonPayload: ["name": .string("Recovery"), "type": .string("multitrack")]))
        XCTAssertTrue(response.ok)
        try await db.execute("INSERT INTO snapshots VALUES(?,'A',0,'{}')", params: [.text(snapshot)])
        try await db.execute("INSERT INTO render_versions VALUES('version','A',?,NULL,'{}')", params: [.text(snapshot)])
        return (db, router, root)
    }

    private func seed(_ db: DatabaseStore, id: String = "job", state: String = "completed", enabled: Bool = true, publication: Bool = true, version: String = "version", spec: JSONValue? = nil) async throws {
        let spec = spec ?? .object(["outputTypes": .array([.string("master")]), "format": .string("wav"), "rate": .integer(48000), "channels": .integer(2), "bitDepth": .integer(24), "destinationToken": .string("frozen-token"), "filename": .string("automatic.wav"), "collisionPolicy": .string("ask")])
        var doc: [String: JSONValue] = ["spec": .object(["projectId": .string("A")]), "versionId": .string(version), "outputRequirements": .object(["enabled": .bool(enabled), "spec": spec])]
        if publication { doc["publication"] = .string("committed") }
        try await db.execute("INSERT INTO jobs VALUES(?,?,NULL,?,0,?)", params: [.text(id), .text(snapshot), .text(state), .text(try CanonicalJSON.serialize(JSONValue.object(doc).foundation))])
    }

    private func request(_ db: DatabaseStore, id: String = "job") async throws -> IPCRequestEnvelope {
        let job = try await db.renderJob(id)
        var spec = try XCTUnwrap(job.document["outputRequirements"]?["spec"]?.object)
        spec["versionId"] = .string("version")
        return IPCRequestEnvelope(command: "export.start", projectId: "A", idempotencyKey: "auto-export-" + id,
            jsonPayload: ["exportId": .string("auto-" + id), "versionId": .string("version"), "spec": .object(spec)])
    }

    func testUnclaimedRecoveryIsDurableIdempotentAndPreservesRenderData() async throws {
        let (db, _, root) = try await fixture()
        try await seed(db)
        let versions = try await db.query("SELECT * FROM render_versions")
        let projects = try await db.query("SELECT * FROM projects")
        try await db.recoverInterruptedExports()
        let job = try await db.renderJob("job"), attempt = try await db.exportDocument("auto-job")
        XCTAssertEqual(job.state, "completed")
        XCTAssertEqual(job.document["outputExport"]?["state"], .string("failed"))
        XCTAssertEqual(attempt["error"], .string("export.interrupted"))
        XCTAssertEqual(attempt["spec"]?["destinationToken"], .string("frozen-token"))
        XCTAssertEqual(attempt["spec"]?["versionId"], .string("version"))
        let before = try await db.query("SELECT * FROM request_dedup ORDER BY rowid")
        let reopened = try DatabaseStore(dbURL: root.appendingPathComponent("studio.sqlite"))
        try await reopened.recoverInterruptedExports()
        let after = try await db.query("SELECT * FROM request_dedup ORDER BY rowid")
        let exports = try await db.query("SELECT count(*) FROM exports")
        let versionsAfter = try await db.query("SELECT * FROM render_versions"), projectsAfter = try await db.query("SELECT * FROM projects")
        XCTAssertEqual(before, after); XCTAssertEqual(exports, [[.int(1)]])
        XCTAssertEqual(versions, versionsAfter); XCTAssertEqual(projects, projectsAfter)
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("automatic.wav").path))
        let integrity = try await db.query("PRAGMA integrity_check"), foreignKeys = try await db.query("PRAGMA foreign_key_check")
        XCTAssertEqual(integrity, [[.text("ok")]]); XCTAssertTrue(foreignKeys.isEmpty)
    }

    func testRecoveryRollsBackTheWholeAttemptWhenJobProjectionFails() async throws {
        let (db, _, _) = try await fixture(); try await seed(db)
        try await db.execute("CREATE TRIGGER reject_projection BEFORE UPDATE ON jobs BEGIN SELECT RAISE(ABORT,'projection failure'); END")
        do { try await db.recoverInterruptedExports(); XCTFail("Expected failed transaction") } catch { }
        let exports = try await db.query("SELECT * FROM exports")
        let dedup = try await db.query("SELECT * FROM request_dedup WHERE idempotency_key='auto-export-job'")
        let job = try await db.renderJob("job")
        XCTAssertTrue(exports.isEmpty); XCTAssertTrue(dedup.isEmpty); XCTAssertNil(job.document["outputExport"])
        try await db.execute("DROP TRIGGER reject_projection")
        try await db.recoverInterruptedExports()
        let recovered = try await db.exportDocument("auto-job")
        XCTAssertEqual(recovered["state"], .string("failed"))
    }

    func testEligibilityAndNonPassingQCDoNotLoseOrInventRequests() async throws {
        let (db, _, _) = try await fixture()
        try await seed(db, id: "disabled", enabled: false)
        try await seed(db, id: "uncommitted", publication: false)
        try await seed(db, id: "wrong-version", version: "missing")
        try await seed(db, id: "malformed", spec: .string("invalid"))
        for qc in ["WARN", "FAIL"] {
            try await seed(db, id: qc, state: "partial")
            try await db.execute("UPDATE jobs SET document=json_set(document,'$.result.qcOverall',?) WHERE id=?", params: [.text(qc), .text(qc)])
        }
        try await db.recoverInterruptedExports()
        let ids = try await db.query("SELECT id FROM exports ORDER BY id")
        XCTAssertEqual(ids, [[.text("auto-FAIL")], [.text("auto-WARN")]])
        for qc in ["WARN", "FAIL"] {
            let job = try await db.renderJob(qc)
            XCTAssertEqual(job.state, "partial"); XCTAssertEqual(job.document["outputExport"]?["state"], .string("failed"))
        }
    }

    func testTerminalOutcomesAndDedupAreNeverReplacedWithInterruption() async throws {
        let (db, _, _) = try await fixture()
        for terminal in ["completed", "partial", "cancelled", "failed"] {
            try await seed(db, id: terminal)
            _ = try await db.claimQueuedAutoExport(jobID: terminal, versionID: "version")
            let req = try await request(db, id: terminal)
            _ = try await db.admitExport(req, id: "auto-" + terminal, versionID: "version", spec: try XCTUnwrap(req.jsonPayload?["spec"]))
            try await db.execute("UPDATE exports SET document=json_set(document,'$.state',?,'$.error','original-outcome') WHERE id=?", params: [.text(terminal), .text("auto-" + terminal)])
            let response = terminal == "completed" || terminal == "partial"
                ? IPCResponseEnvelope.success(requestId: "old", result: ["state": terminal])
                : IPCResponseEnvelope.failure(requestId: "old", code: "EXPORT_FAILED", messageKey: "original-outcome")
            try await db.storeDedupResponse(sessionID: req.sessionId, idempotencyKey: "auto-export-" + terminal, requestHash: req.semanticHash(), responseJSON: String(decoding: JSONEncoder().encode(response), as: UTF8.self))
        }
        let before = try await db.query("SELECT * FROM exports ORDER BY id"), dedupBefore = try await db.query("SELECT * FROM request_dedup ORDER BY rowid")
        try await db.recoverInterruptedExports()
        let after = try await db.query("SELECT * FROM exports ORDER BY id"), dedupAfter = try await db.query("SELECT * FROM request_dedup ORDER BY rowid")
        XCTAssertEqual(before, after); XCTAssertEqual(dedupBefore, dedupAfter)
        for terminal in ["completed", "partial", "cancelled", "failed"] {
            let job = try await db.renderJob(terminal)
            XCTAssertEqual(job.document["outputExport"]?["state"], .string(terminal))
            XCTAssertEqual(job.document["outputExport"]?["error"], .string("original-outcome"))
        }
    }

    func testBusyLeaseAndMalformedFirstPageDoNotStarveLaterJobs() async throws {
        let (db, _, _) = try await fixture(); try await seed(db, id: "busy")
        let held = try await db.exportOperationLease(IPCRequestEnvelope(command: "export.start", idempotencyKey: "auto-export-busy"))
        defer { held.closeOnce() }
        try await seed(db, id: "malformed", spec: .string("invalid"))
        let doc = try await db.renderJob("malformed").document
        try await db.execute("""
            WITH RECURSIVE n(x) AS (VALUES(1) UNION ALL SELECT x+1 FROM n WHERE x<1000)
            INSERT INTO jobs SELECT 'malformed-'||x,?,NULL,'completed',0,? FROM n
            """, params: [.text(snapshot), .text(try CanonicalJSON.serialize(doc.foundation))])
        try await seed(db, id: "after-page")
        try await db.recoverInterruptedExports()
        let ids = try await db.query("SELECT id FROM exports")
        XCTAssertEqual(ids, [[.text("auto-after-page")]])
        held.closeOnce()
        try await db.recoverInterruptedExports()
        let busy = try await db.exportDocument("auto-busy")
        XCTAssertEqual(busy["state"], .string("failed"))
    }

    func testConflictingInitialAttemptIsPreservedWithoutBlockingOtherJobs() async throws {
        let (db, _, _) = try await fixture(); try await seed(db)
        let req = IPCRequestEnvelope(command: "export.start", projectId: "A", idempotencyKey: "another-key", jsonPayload: [:])
        _ = try await db.admitExport(req, id: "auto-job", versionID: "version", spec: .object([:]))
        let before = try await db.exportDocument("auto-job")
        try await seed(db, id: "valid")
        try await db.recoverInterruptedExports()
        let after = try await db.exportDocument("auto-job"), valid = try await db.exportDocument("auto-valid")
        let job = try await db.renderJob("job")
        XCTAssertEqual(before["_operation"], after["_operation"]); XCTAssertNil(job.document["outputExport"])
        XCTAssertEqual(valid["state"], .string("failed"))
    }

    func testManualRetryUsesRecoveredParentAndFrozenVersionAfterProjectChanges() async throws {
        let (db, router, root) = try await fixture(); try await seed(db)
        try await db.recoverInterruptedExports()
        let parent = try await db.exportDocument("auto-job")
        try await db.execute("UPDATE projects SET document=json_set(document,'$.currentVersionId','new-version','$.renderStale',json('true')) WHERE id='A'")
        let token = await router.securityStore.registerExportDestination(root.appendingPathComponent("automatic.wav"))
        let coordinator = try ProcessingExportCoordinator(db: db, bridge: AudioEngineBridge(db: db))
        await coordinator.registerHandlers(on: router)
        let response = await router.dispatch(IPCRequestEnvelope(sessionId: "retry-session", command: "export.retry", projectId: "A", idempotencyKey: "retry-recovered", jsonPayload: ["exportId": .string("auto-job"), "destinationToken": .string(token)]))
        XCTAssertFalse(response.ok, "Missing QC/output must still prevent export")
        let children = try await db.query("SELECT version_id,json_extract(document,'$.parentExportId'),json_extract(document,'$.spec.filename'),json_extract(document,'$._operation.session'),json_extract(document,'$._operation.key') FROM exports WHERE id<>'auto-job'")
        XCTAssertEqual(children, [[.text("version"), .text("auto-job"), .text("automatic.wav"), .text("retry-session"), .text("retry-child-retry-recovered")]])
        let parentAfter = try await db.exportDocument("auto-job"), job = try await db.renderJob("job")
        XCTAssertEqual(parent, parentAfter); XCTAssertEqual(job.document["outputExport"]?["exportId"], .string("auto-job"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("automatic.wav").path))
        try await coordinator.shutdown()
    }
}
