import Foundation
import XCTest
@testable import AudioStudioApp
import StudioBackend
import StudioFixtures

@MainActor
final class SaveFreshnessReviewTests: XCTestCase {
    private func fixture() async throws -> (DatabaseStore, IPCCommandRouter, StudioBackendController, StudioUIState, URL) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("save-proof-review-\(UUID().uuidString)")
        let db = try DatabaseStore(dbURL: root.appendingPathComponent("studio.sqlite"))
        let router = try IPCCommandRouter(db: db, backupDirectory: root.appendingPathComponent("backups"))
        let response = await router.dispatch(IPCRequestEnvelope(command: "project.create", projectId: "A", idempotencyKey: UUID().uuidString, jsonPayload: ["name": .string("A"), "type": .string("multitrack")]))
        XCTAssertTrue(response.ok)
        let hash = String(repeating: "e", count: 64)
        try await db.execute("UPDATE projects SET document=json_remove(document,'$.renderStale','$.currentVersionId') WHERE id='A'")
        try await db.execute("INSERT INTO snapshots VALUES(?,'A',0,'{}')", params: [.text(hash)])
        try await db.execute("INSERT INTO render_versions VALUES('v','A',?,NULL,?)", params: [.text(hash), .text("{\"version\":{\"projectRevision\":0}}")])
        let controller = StudioBackendController(), state = StudioUIState()
        state.liveProjectId = "A"; state.liveSelectedVersionID = "v"
        let archive = try await db.projectArchive(projectID: "A")
        try state.hydrateLiveProject(id: "A", name: "A", graphJSON: archive.json(), resetPresentation: false)
        state.currentRoute = .results(stale: false)
        controller.configureForTesting(router: router, db: db, projectID: "A", revision: 0)
        return (db, router, controller, state, root)
    }

    func testRealIntentMutationCannotReusePriorSaveFreshness() async throws {
        let (db, router, controller, state, root) = try await fixture()
        let bridge = AudioEngineBridge(db: db)
        await bridge.registerHandlers(on: router)
        let before = try await db.query("SELECT * FROM render_versions")
        for revision in 1...2 {
            await controller.handleUICommand("project.save", state: state)
            XCTAssertFalse(state.liveRenderStale)
            XCTAssertEqual(state.liveProjectRevision, revision)
        }
        await controller.handleUICommand("intent.apply", extraPayload: ["task": "mix_only"], state: state)
        XCTAssertEqual(state.liveProjectRevision, 3)
        XCTAssertTrue(state.liveRenderStale)
        await controller.handleUICommand("project.save", state: state)
        XCTAssertEqual(state.liveProjectRevision, 4)
        XCTAssertTrue(state.liveRenderStale)
        XCTAssertEqual(state.currentRoute, .results(stale: true))
        XCTAssertEqual(state.liveSelectedVersionID, "v")
        let after = try await db.query("SELECT * FROM render_versions")
        XCTAssertEqual(before, after)
        let rows = try await db.query("SELECT revision,json_extract(document,'$.intent.task'),json_extract(document,'$.renderStale') FROM projects WHERE id='A'")
        XCTAssertEqual(rows, [[.int(4), .text("mix_only"), .int(1)]])
        let history = await db.draftHistory(projectID: "A")
        XCTAssertEqual(history.undo.count, 1)
        let integrity = try await db.query("PRAGMA integrity_check"), fk = try await db.query("PRAGMA foreign_key_check")
        XCTAssertEqual(integrity, [[.text("ok")]]); XCTAssertTrue(fk.isEmpty)
        print("REVIEW_PROOF_MUTATION DB_PATH", root.path, "ROWS", rows, "UI_STALE", state.liveRenderStale)
    }

    func testChangedSelectedVersionDuringSaveDoesNotRestoreLegacyFreshness() async throws {
        let (db, router, controller, state, root) = try await fixture()
        await controller.handleUICommand("project.save", state: state)
        XCTAssertFalse(state.liveRenderStale)
        let hash = String(repeating: "e", count: 64)
        try await db.execute("INSERT INTO render_versions VALUES('other','A',?,NULL,?)", params: [.text(hash), .text("{\"version\":{\"projectRevision\":0}}")])
        await router.registerHandler(for: "project.inspect") { request in
            await MainActor.run { state.liveSelectedVersionID = "other"; state.currentRoute = .mixer }
            let archive = try await db.projectArchive(projectID: "A")
            return .success(requestId: request.requestId, result: ["revision": "2", "graphJson": try archive.json()])
        }
        await controller.handleUICommand("project.save", state: state)
        XCTAssertTrue(state.liveRenderStale)
        XCTAssertEqual(state.liveSelectedVersionID, "other")
        XCTAssertEqual(state.currentRoute, .mixer)
        XCTAssertEqual(state.liveProjectRevision, 2)
        print("REVIEW_PROOF_SELECTION DB_PATH", root.path, "UI_STALE", state.liveRenderStale)
    }
}
