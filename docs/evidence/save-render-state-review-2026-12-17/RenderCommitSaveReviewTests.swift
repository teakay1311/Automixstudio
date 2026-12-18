import Foundation
import XCTest
@testable import AudioStudioApp
import StudioBackend
import StudioFixtures

@MainActor
final class RenderCommitSaveReviewTests: XCTestCase {
    private func exercise(renderDuringRefresh: Bool, resultsRoute: Bool = false) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("render-save-review-\(UUID().uuidString)")
        let db = try DatabaseStore(dbURL: root.appendingPathComponent("studio.sqlite"))
        let router = try IPCCommandRouter(db: db, backupDirectory: root.appendingPathComponent("backups"))
        let created = await router.dispatch(IPCRequestEnvelope(command: "project.create", projectId: "A", idempotencyKey: "create", jsonPayload: ["name": .string("A"), "type": .string("multitrack")]))
        XCTAssertTrue(created.ok)
        try await db.execute("UPDATE projects SET document=json_set(document,'$.renderStale',json('true')) WHERE id='A'")
        let archive = try await db.projectArchive(projectID: "A")
        let state = StudioUIState(), controller = StudioBackendController()
        try state.hydrateLiveProject(id: "A", name: "A", graphJSON: archive.json())
        state.currentRoute = resultsRoute ? .results(stale: true) : .overview(state.liveOverviewVariant)
        controller.configureForTesting(router: router, db: db, projectID: "A", revision: 0)
        XCTAssertTrue(state.liveRenderStale)
        await router.registerHandler(for: "project.inspect") { request in
            if renderDuringRefresh {
                let hash = String(repeating: "b", count: 64)
                try await db.execute("INSERT INTO snapshots VALUES(?,'A',1,'{}')", params: [.text(hash)])
                let job: JSONValue = .object(["spec": .object(["projectId": .string("A"), "revision": .integer(1)])])
                try await db.execute("INSERT INTO jobs VALUES('render-after-save',?,NULL,'running',0,?)", params: [.text(hash), .text(try CanonicalJSON.serialize(job.foundation))])
                let version: JSONValue = .object(["id": .string("fresh-version"), "projectId": .string("A"), "projectRevision": .integer(1), "snapshotHash": .string(hash)])
                try await db.finishRenderJob("render-after-save", versionID: "fresh-version", versionJSON: CanonicalJSON.serialize(version.foundation), qcJSON: "{\"overall\":\"PASS\"}", resultJSON: "{\"qcOverall\":\"PASS\"}", artifacts: [], overall: "PASS")
            }
            let archive = try await db.projectArchive(projectID: "A")
            return .success(requestId: request.requestId, result: ["revision": "1", "graphJson": try archive.json()])
        }
        await controller.handleUICommand("project.save", state: state)
        let rows = try await db.query("SELECT revision,json_extract(document,'$.renderStale'),json_extract(document,'$.currentVersionId') FROM projects WHERE id='A'")
        let integrity = try await db.query("PRAGMA integrity_check"), fk = try await db.query("PRAGMA foreign_key_check")
        print("REVIEW_SAME_REV_RENDER", renderDuringRefresh, "DB", rows, "UI_STALE", state.liveRenderStale, "ROUTE", state.currentRoute, "DB_PATH", root.path)
        XCTAssertEqual(state.liveProjectRevision, 1)
        XCTAssertEqual(integrity, [[.text("ok")]]); XCTAssertTrue(fk.isEmpty)
        if renderDuringRefresh {
            XCTAssertEqual(rows, [[.int(1), .int(0), .text("fresh-version")]])
            XCTAssertFalse(state.liveRenderStale, "Save completion restored stale=true over the newly committed render at the SAME project revision")
            if resultsRoute { XCTAssertEqual(state.currentRoute, .results(stale: false)) }
        } else {
            XCTAssertTrue(state.liveRenderStale)
            if resultsRoute { XCTAssertEqual(state.currentRoute, .results(stale: true)) }
        }
    }
    func testRenderCommitDuringSaveRefreshMustRemainFresh() async throws { try await exercise(renderDuringRefresh: true) }
    func testResultsRouteControlRetainsFreshRender() async throws { try await exercise(renderDuringRefresh: true, resultsRoute: true) }
    func testControlSaveWithoutRenderKeepsStaleState() async throws { try await exercise(renderDuringRefresh: false) }
}
