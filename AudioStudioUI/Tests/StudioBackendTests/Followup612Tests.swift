import Foundation
import XCTest
@testable import StudioBackend
import StudioFixtures

@MainActor final class Followup612Tests: XCTestCase {
    func testSchedulerRecoveryFailureReleasesOwnershipAndCanRetry() async throws {
        let root=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:root) }
        let db=try DatabaseStore(dbURL:root.appendingPathComponent("test.sqlite"))
        let bridge=AudioEngineBridge(db:db)
        let owner=try ProcessingExportCoordinator(db:db,bridge:bridge)
        try await db.execute("ALTER TABLE exports RENAME TO qa_exports")
        do { try await owner.initializeScheduler(); XCTFail("Expected recovery failure") } catch {}
        let fd=await owner.schedulerLockFD, ready=await owner.schedulerReady
        XCTAssertNil(fd);XCTAssertFalse(ready)
        try await db.execute("ALTER TABLE qa_exports RENAME TO exports")
        try await owner.initializeScheduler()
        let retried=await owner.schedulerReady;XCTAssertTrue(retried)
        let other=try ProcessingExportCoordinator(db:db,bridge:bridge)
        do { try await other.initializeScheduler();XCTFail("Two owners") } catch {}
        try await owner.shutdown()
        try await other.initializeScheduler();try await other.shutdown()
    }

    func testInventoryCursorRoundTripAndMalformedInput() throws {
        let token=PluginInventoryCursor.encode(pluginID:"p.á",installationID:"installation:two")
        let pair=try XCTUnwrap(PluginInventoryCursor.decode(token))
        XCTAssertEqual(pair.pluginID,"p.á");XCTAssertEqual(pair.installationID,"installation:two")
        XCTAssertEqual(try PluginInventoryCursor.decode("legacy")?.pluginID,"legacy")
        for raw in ["v1..", "v1.?.bad", "v1.Zg"] { XCTAssertThrowsError(try PluginInventoryCursor.decode(raw)) }
    }
}
