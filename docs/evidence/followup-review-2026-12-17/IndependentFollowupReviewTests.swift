import Foundation
import XCTest
@testable import StudioBackend
import StudioFixtures

@MainActor
final class IndependentFollowupReviewTests: XCTestCase {
    func fixture(claimed: Bool) async throws -> (DatabaseStore, IPCCommandRouter, String) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("followup-review-\(UUID().uuidString)")
        let db = try DatabaseStore(dbURL:root.appendingPathComponent("studio.sqlite"))
        let router = try IPCCommandRouter(db:db,backupDirectory:root.appendingPathComponent("backups"))
        let made = await router.dispatch(IPCRequestEnvelope(command:"project.create",projectId:"A",idempotencyKey:"create",jsonPayload:["name":.string("QA"),"type":.string("multitrack")]))
        XCTAssertTrue(made.ok)
        let hash = String(repeating:"a",count:64)
        try await db.execute("INSERT INTO snapshots VALUES(?,'A',0,'{}')",params:[.text(hash)])
        try await db.execute("INSERT INTO render_versions VALUES('version','A',?,NULL,'{}')",params:[.text(hash)])
        let token = await router.securityStore.registerExportDestination(root.appendingPathComponent("automatic.wav"))
        let exportSpec: JSONValue = .object(["outputTypes":.array([.string("master")]),"format":.string("wav"),"rate":.integer(48000),"channels":.integer(2),"bitDepth":.integer(24),"destinationToken":.string(token),"filename":.string("automatic.wav"),"collisionPolicy":.string("ask")])
        let metadata: JSONValue = .object(["spec":.object(["projectId":.string("A")]),"versionId":.string("version"),"publication":.string("committed"),"outputRequirements":.object(["enabled":.bool(true),"spec":exportSpec])])
        try await db.execute("INSERT INTO jobs VALUES('job',?,NULL,'completed',0,?)",params:[.text(hash),.text(try CanonicalJSON.serialize(metadata.foundation))])
        if claimed { _ = try await db.claimQueuedAutoExport(jobID:"job",versionID:"version") }
        return (db,router,"job")
    }
    func testCommittedAutoExportCannotDisappearBeforeClaim() async throws {
        let (db,_,jobID) = try await fixture(claimed:false)
        try await db.recoverInterruptedExports()
        let job = try await db.renderJob(jobID)
        let exports = try await db.query("SELECT id FROM exports")
        print("REVIEW_UNCLAIMED",job.state,job.document["outputExport"] as Any,"exports",exports)
        XCTAssertNotNil(job.document["outputExport"],"Committed render with auto-export enabled is silently forgotten after restart before claim")
        XCTAssertEqual(exports.count,1,"Recovery must preserve a retryable attempt or resume the requested export")
    }
    func testClaimedAutoExportRecoveryStillWorks() async throws {
        let (db,_,jobID) = try await fixture(claimed:true)
        try await db.recoverInterruptedExports()
        let job = try await db.renderJob(jobID)
        let exports = try await db.query("SELECT id FROM exports")
        XCTAssertEqual(job.document["outputExport"]?["state"],.string("failed"))
        XCTAssertEqual(exports.count,1)
    }
    func testLegacyReadRemainsPureAndPreservesOtherProjects() async throws {
        let (db,_,_) = try await fixture(claimed:false)
        try await db.execute("UPDATE projects SET document=json_set(document,'$.intent.fallbackDSP',json('true')) WHERE id='A'")
        let before = try await db.query("SELECT revision,document FROM projects")
        for _ in 0..<3 { let intent = try await db.projectIntent(projectID:"A");XCTAssertEqual(intent.revision,0);XCTAssertNil(intent.intent["fallbackDSP"]) }
        let after = try await db.query("SELECT revision,document FROM projects")
        XCTAssertEqual(before,after)
        let integrity = try await db.query("PRAGMA integrity_check")
        let fk = try await db.query("PRAGMA foreign_key_check")
        XCTAssertEqual(integrity,[[.text("ok")]]);XCTAssertTrue(fk.isEmpty)
    }
}
