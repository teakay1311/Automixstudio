import Foundation
import XCTest
@testable import AudioStudioApp
import StudioBackend
import StudioFixtures

#if DEBUG
@MainActor
final class SaveCompletionTests: XCTestCase {
    private func fixture() async throws -> (DatabaseStore, IPCCommandRouter, StudioBackendController, StudioUIState) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("save-completion-\(UUID().uuidString)")
        let db = try DatabaseStore(dbURL: root.appendingPathComponent("studio.sqlite"))
        let router = try IPCCommandRouter(db: db, backupDirectory: root.appendingPathComponent("backups"))
        let created = await router.dispatch(IPCRequestEnvelope(command: "project.create", projectId: "A", idempotencyKey: "create", jsonPayload: ["name": .string("A"), "type": .string("multitrack")]))
        XCTAssertTrue(created.ok)
        let controller = StudioBackendController(), state = StudioUIState()
        state.liveProjectId = "A"; state.liveProjectRevision = 2; state.liveRenderStale = false
        controller.configureForTesting(router: router, db: db, projectID: "A", revision: 2)
        return (db, router, controller, state)
    }

    nonisolated private static func graph(revision: Int, stale: Bool = true) -> String {
        "{\"projects\":[{\"id\":\"A\",\"name\":\"A\",\"type\":\"multitrack\",\"sample_rate\":48000,\"revision\":\(revision),\"document\":\"{\\\"renderStale\\\":\(stale)}\"}]}"
    }

    private func stubSave(_ router: IPCCommandRouter) async {
        await router.registerHandler(for: "project.save") { request in
            .success(requestId: request.requestId, result: ["revision": "3"])
        }
    }

    func testSwitchDuringInspectAndSwitchBackCannotApplyOldCompletion() async throws {
        for returnToA in [false, true] {
            let (db, router, controller, state) = try await fixture()
            await stubSave(router)
            await router.registerHandler(for: "project.inspect") { request in
                await MainActor.run {
                    controller.configureForTesting(router: router, db: db, projectID: "B", revision: 3)
                    if returnToA { controller.configureForTesting(router: router, db: db, projectID: "A", revision: 3) }
                    state.liveProjectId = returnToA ? "A" : "B"; state.liveProjectRevision = 3
                    state.liveRenderStale = true; state.toastMessage = "New context"
                }
                return .success(requestId: request.requestId, result: ["revision": "3", "graphJson": "{}"])
            }
            await controller.handleUICommand("project.save", state: state)
            XCTAssertEqual(state.liveProjectId, returnToA ? "A" : "B")
            XCTAssertTrue(state.liveRenderStale); XCTAssertEqual(state.toastMessage, "New context")
        }
    }

    func testSwitchDuringHistoryAwaitCannotApplyOldCompletion() async throws {
        let (db, router, controller, state) = try await fixture(); await stubSave(router)
        let entered = AsyncStream<Void>.makeStream(), release = DispatchSemaphore(value: 0)
        defer { release.signal() }
        await router.registerHandler(for: "project.inspect") { request in
            Task.detached {
                do {
                    try await db.inTransaction {
                        entered.continuation.yield(())
                        _ = release.wait(timeout: .now() + 10)
                    }
                } catch { entered.continuation.finish() }
            }
            guard await entered.stream.first(where: { _ in true }) != nil else {
                return .failure(requestId: request.requestId, code: "TEST_TIMEOUT", messageKey: "project.saveFailed")
            }
            return .success(requestId: request.requestId, result: ["revision": "3", "graphJson": Self.graph(revision: 3)])
        }
        let save = Task { await controller.handleUICommand("project.save", state: state) }
        let deadline = ContinuousClock.now + .seconds(5)
        while state.liveProjectRevision != 3 && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(state.liveProjectRevision, 3, "Save must reach hydration before the history barrier is released")
        controller.configureForTesting(router: router, db: db, projectID: "B", revision: 3)
        state.liveProjectId = "B"; state.liveRenderStale = true; state.toastMessage = "B context"
        release.signal()
        await save.value
        XCTAssertEqual(state.liveProjectId, "B"); XCTAssertTrue(state.liveRenderStale)
        XCTAssertEqual(state.toastMessage, "B context")
    }

    func testNewerRevisionHydratesWithoutRestoringOldStaleState() async throws {
        let (_, router, controller, state) = try await fixture(); await stubSave(router)
        await router.registerHandler(for: "project.inspect") { request in
            .success(requestId: request.requestId, result: ["revision": "4", "graphJson": Self.graph(revision: 4)])
        }
        await controller.handleUICommand("project.save", state: state)
        XCTAssertEqual(state.liveProjectRevision, 4); XCTAssertEqual(controller.activeProjectRevision, 4)
        XCTAssertTrue(state.liveRenderStale); XCTAssertNil(state.toastMessage)
    }

    func testNewNoticeAndChangedPresentationArePreserved() async throws {
        for selectedVersion in [nil, "historical-version"] as [String?] {
            let (_, router, controller, state) = try await fixture(); await stubSave(router)
            await router.registerHandler(for: "project.inspect") { request in
                await MainActor.run {
                    _ = state.beginToastOperation(); state.toastMessage = "Newer action"
                    state.liveSelectedVersionID = selectedVersion
                    state.updateRenderStatus(selectedID: selectedVersion, currentID: "current-version", invalidated: true, projectRevision: 3, versionRevision: 2)
                    state.currentRoute = .results(stale: true)
                }
                return .success(requestId: request.requestId, result: ["revision": "3", "graphJson": Self.graph(revision: 3)])
            }
            await controller.handleUICommand("project.save", state: state)
            XCTAssertEqual(state.toastMessage, "Newer action"); XCTAssertTrue(state.liveRenderStale)
            XCTAssertEqual(state.currentRoute, .results(stale: true))
        }
    }

    func testInspectFailureDoesNotReportSuccessfulSynchronization() async throws {
        let (_, router, controller, state) = try await fixture(); await stubSave(router)
        await router.registerHandler(for: "project.inspect") { request in
            .failure(requestId: request.requestId, code: "READ_FAILED", messageKey: "project.saveFailed")
        }
        await controller.handleUICommand("project.save", state: state)
        XCTAssertNotEqual(state.toastMessage, state.t("Đã lưu dự án."))
        XCTAssertEqual(state.liveProjectRevision, 2)
    }

    func testMalformedRefreshCannotReplaceANewerNotice() async throws {
        let (_, router, controller, state) = try await fixture(); await stubSave(router)
        await router.registerHandler(for: "project.inspect") { request in
            await MainActor.run { _ = state.beginToastOperation(); state.toastMessage = "Newer notice" }
            return .success(requestId: request.requestId, result: ["revision": "3", "graphJson": "{}"])
        }
        await controller.handleUICommand("project.save", state: state)
        XCTAssertEqual(state.toastMessage, "Newer notice")
    }

    func testRealSavePreservesStoredRenderStateAndDoesNotAddUndoEntry() async throws {
        let (db, router, controller, state) = try await fixture()
        try await db.execute("UPDATE projects SET document=json_set(document,'$.renderStale',json('true')) WHERE id='A'")
        let archive = try await db.projectArchive(projectID: "A")
        try state.hydrateLiveProject(id: "A", name: "A", graphJSON: archive.json())
        controller.configureForTesting(router: router, db: db, projectID: "A", revision: 0)
        let before = try await db.query("SELECT document FROM projects WHERE id='A'")
        await controller.handleUICommand("project.save", state: state)
        let after = try await db.query("SELECT document,revision FROM projects WHERE id='A'")
        guard case .text(let beforeJSON) = before.first?.first, case .text(let afterJSON) = after.first?.first else { return XCTFail("Missing project document") }
        var beforeDocument = try XCTUnwrap(JSONValue.decode(Data(beforeJSON.utf8)).object)
        var afterDocument = try XCTUnwrap(JSONValue.decode(Data(afterJSON.utf8)).object)
        beforeDocument.removeValue(forKey: "revision"); afterDocument.removeValue(forKey: "revision")
        XCTAssertEqual(afterDocument, beforeDocument)
        XCTAssertEqual(after.first?.last, .int(1)); XCTAssertEqual(state.liveProjectRevision, 1)
        XCTAssertTrue(state.liveRenderStale); XCTAssertEqual(state.toastMessage, state.t("Đã lưu dự án."))
        XCTAssertTrue(state.undoStack.isEmpty); XCTAssertTrue(state.redoStack.isEmpty)
    }

    nonisolated private static func renderGraph(revision: Int64, document: [String: JSONValue], versionRevision: Int64 = 2, snapshot: String = "unchanged", owner: String = "A") throws -> String {
        let version: JSONValue = .object(["version": .object(["projectRevision": .integer(versionRevision)])])
        let graph: JSONValue = .object([
            "projects": .array([.object(["id": .string("A"), "revision": .integer(revision), "type": .string("multitrack"), "document": .string(try CanonicalJSON.serialize(document.mapValues(\.foundation)))])]),
            "render_versions": .array([.object(["id": .string("v"), "project_id": .string(owner), "snapshot_hash": .string(snapshot), "document": .string(try CanonicalJSON.serialize(version.foundation))])])
        ])
        return try CanonicalJSON.serialize(graph.foundation)
    }

    func testSaveKeepsFreshLegacyVersionAcrossSaveOnlyRevisionBump() async throws {
        let documents: [[String: JSONValue]] = [[:], ["currentVersionId": .string("v")], ["renderStale": .bool(false)],
            ["currentVersionId": .null, "renderStale": .null], ["currentVersionId": .string("v"), "renderStale": .null]]
        for document in documents {
            for results in [false, true] {
                let (_, router, controller, state) = try await fixture(); await stubSave(router)
                state.liveSelectedVersionID = "v"
                try state.hydrateLiveProject(id: "A", name: "A", graphJSON: Self.renderGraph(revision: 2, document: document), resetPresentation: false)
                state.currentRoute = results ? .results(stale: false) : .overview(state.liveOverviewVariant)
                XCTAssertFalse(state.liveRenderStale)
                await router.registerHandler(for: "project.inspect") { request in
                    .success(requestId: request.requestId, result: ["revision": "3", "graphJson": try Self.renderGraph(revision: 3, document: document)])
                }
                await controller.handleUICommand("project.save", state: state)
                XCTAssertFalse(state.liveRenderStale, "Save-only invalidated legacy publication: \(document), results=\(results)")
                XCTAssertEqual(state.liveSelectedVersionID, "v")
                if results { XCTAssertEqual(state.currentRoute, .results(stale: false)) }
                else { XCTAssertEqual(state.currentRoute, .overview(state.liveOverviewVariant)) }
            }
        }
    }

    func testSavedPublicationAlwaysWinsOverPreviousUIState() async throws {
        let cases: [([String: JSONValue], [String: JSONValue], String?, Bool)] = [
            (["renderStale": .bool(true)], ["renderStale": .bool(false), "currentVersionId": .string("new")], nil, true),
            (["renderStale": .bool(false)], ["renderStale": .bool(true)], nil, false),
            (["currentVersionId": .string("v"), "renderStale": .bool(false)], ["currentVersionId": .string("v"), "renderStale": .bool(false)], "v", true),
            (["currentVersionId": .string("v"), "renderStale": .bool(true)], ["currentVersionId": .string("v"), "renderStale": .bool(true)], "v", false)
        ]
        for (before, after, selected, oldUIStale) in cases {
            let (_, router, controller, state) = try await fixture(); await stubSave(router)
            state.liveSelectedVersionID = selected
            try state.hydrateLiveProject(id: "A", name: "A", graphJSON: Self.renderGraph(revision: 2, document: before), resetPresentation: false)
            state.liveRenderStale = oldUIStale
            state.currentRoute = .overview(state.liveOverviewVariant)
            await router.registerHandler(for: "project.inspect") { request in
                .success(requestId: request.requestId, result: ["revision": "3", "graphJson": try Self.renderGraph(revision: 3, document: after)])
            }
            await controller.handleUICommand("project.save", state: state)
            XCTAssertEqual(state.liveRenderStale, after["renderStale"] == .bool(true), "Persisted publication lost to old UI state")
        }
    }

    func testLegacyFallbackRequiresKnownUnchangedPublicationAndWorkspace() async throws {
        for scenario in ["snapshot", "presence", "malformed", "owner", "unknown", "navigation"] {
            let (_, router, controller, state) = try await fixture(); await stubSave(router)
            var document: [String: JSONValue] = [:]
            if scenario == "malformed" { document["renderStale"] = .string("invalid") }
            state.liveSelectedVersionID = "v"
            try state.hydrateLiveProject(id: "A", name: "A", graphJSON: Self.renderGraph(revision: 2, document: document, owner: scenario == "owner" ? "B" : "A"), resetPresentation: false)
            state.liveRenderStale = false
            state.currentRoute = .overview(state.liveOverviewVariant)
            if scenario == "unknown" { state.liveProjectGraphJSON = nil }
            var changedDocument = document
            if scenario == "presence" { changedDocument["currentVersionId"] = .null }
            let afterDocument = changedDocument
            await router.registerHandler(for: "project.inspect") { request in
                if scenario == "navigation" { await MainActor.run { state.currentRoute = .mixer } }
                return .success(requestId: request.requestId, result: ["revision": "3", "graphJson": try Self.renderGraph(revision: 3, document: afterDocument, snapshot: scenario == "snapshot" ? "new-source" : "unchanged", owner: scenario == "owner" ? "B" : "A")])
            }
            await controller.handleUICommand("project.save", state: state)
            XCTAssertTrue(state.liveRenderStale, "Unexpected legacy restoration for \(scenario)")
            if scenario == "navigation" { XCTAssertEqual(state.currentRoute, .mixer) }
        }
    }

    func testLegacyStaleAndHistoricalSelectionsStayStale() async throws {
        for historical in [false, true] {
            let (_, router, controller, state) = try await fixture(); await stubSave(router)
            let doc: [String: JSONValue] = historical ? ["currentVersionId": .string("another-version"), "renderStale": .bool(false)] : [:]
            state.liveSelectedVersionID = "v"
            try state.hydrateLiveProject(id: "A", name: "A", graphJSON: Self.renderGraph(revision: 2, document: doc, versionRevision: 1), resetPresentation: false)
            state.currentRoute = .results(stale: true)
            XCTAssertTrue(state.liveRenderStale)
            await router.registerHandler(for: "project.inspect") { request in
                .success(requestId: request.requestId, result: ["revision": "3", "graphJson": try Self.renderGraph(revision: 3, document: doc, versionRevision: 1)])
            }
            await controller.handleUICommand("project.save", state: state)
            XCTAssertTrue(state.liveRenderStale); XCTAssertEqual(state.viewingHistoricalVersion, historical)
            XCTAssertEqual(state.liveSelectedVersionID, "v"); XCTAssertEqual(state.currentRoute, .results(stale: true))
        }
    }

    func testRenderCommitDuringSaveRefreshStaysFreshAcrossWorkspaces() async throws {
        for workspace in ["overview", "mixer", "mastering", "results"] {
            let (db, router, controller, state) = try await fixture()
            try await db.execute("UPDATE projects SET document=json_set(document,'$.renderStale',json('true')) WHERE id='A'")
            let archive = try await db.projectArchive(projectID: "A")
            try state.hydrateLiveProject(id: "A", name: "A", graphJSON: archive.json())
            controller.configureForTesting(router: router, db: db, projectID: "A", revision: 0)
            switch workspace {
            case "mixer": state.currentRoute = .mixer
            case "mastering": state.currentRoute = .mastering
            case "results": state.currentRoute = .results(stale: true)
            default: state.currentRoute = .overview(state.liveOverviewVariant)
            }
            await router.registerHandler(for: "project.inspect") { request in
                // Controlled publication timing; admission/DSP/GUI reachability is a separate concern.
                let hash = String(repeating: "b", count: 64)
                try await db.execute("INSERT INTO snapshots VALUES(?,'A',1,'{}')", params: [.text(hash)])
                let job: JSONValue = .object(["spec": .object(["projectId": .string("A"), "revision": .integer(1)])])
                try await db.execute("INSERT INTO jobs VALUES('render-after-save',?,NULL,'running',0,?)", params: [.text(hash), .text(try CanonicalJSON.serialize(job.foundation))])
                try await db.finishRenderJob("render-after-save", versionID: "fresh-version", versionJSON: "{}", qcJSON: "{\"overall\":\"PASS\"}", resultJSON: "{\"qcOverall\":\"PASS\"}", artifacts: [], overall: "PASS")
                let fresh = try await db.projectArchive(projectID: "A")
                return .success(requestId: request.requestId, result: ["revision": "1", "graphJson": try fresh.json()])
            }
            await controller.handleUICommand("project.save", state: state)
            let rows = try await db.query("SELECT revision,json_extract(document,'$.renderStale'),json_extract(document,'$.currentVersionId') FROM projects WHERE id='A'")
            XCTAssertEqual(rows, [[.int(1), .int(0), .text("fresh-version")]])
            XCTAssertFalse(state.liveRenderStale, workspace)
            switch workspace {
            case "mixer": XCTAssertEqual(state.currentRoute, .mixer)
            case "mastering": XCTAssertEqual(state.currentRoute, .mastering)
            case "results": XCTAssertEqual(state.currentRoute, .results(stale: false))
            default: XCTAssertEqual(state.currentRoute, .overview(state.liveOverviewVariant))
            }
            state.selectProjectTab(.results)
            XCTAssertEqual(state.currentRoute, .results(stale: false))
            let integrity = try await db.query("PRAGMA integrity_check"), foreignKeys = try await db.query("PRAGMA foreign_key_check")
            XCTAssertEqual(integrity, [[.text("ok")]]); XCTAssertTrue(foreignKeys.isEmpty)
        }
    }

    func testConsecutiveRealLegacySavesKeepVerifiedFreshness() async throws {
        let (db, router, controller, state) = try await fixture()
        let hash = String(repeating: "c", count: 64)
        try await db.execute("UPDATE projects SET document=json_remove(document,'$.renderStale','$.currentVersionId') WHERE id='A'")
        try await db.execute("INSERT INTO snapshots VALUES(?,'A',0,'{}')", params: [.text(hash)])
        try await db.execute("INSERT INTO render_versions VALUES('v','A',?,NULL,?)", params: [.text(hash), .text("{\"version\":{\"projectRevision\":0}}")])
        state.liveSelectedVersionID = "v"
        let archive = try await db.projectArchive(projectID: "A")
        try state.hydrateLiveProject(id: "A", name: "A", graphJSON: archive.json(), resetPresentation: false)
        state.currentRoute = .results(stale: false)
        controller.configureForTesting(router: router, db: db, projectID: "A", revision: 0)
        let versionBefore = try await db.query("SELECT * FROM render_versions")
        for revision in 1...3 {
            await controller.handleUICommand("project.save", state: state)
            XCTAssertEqual(state.liveProjectRevision, revision)
            XCTAssertFalse(state.liveRenderStale, "Legacy fresh status lost on consecutive Save \(revision)")
            XCTAssertEqual(state.currentRoute, .results(stale: false))
        }
        let versions = try await db.query("SELECT * FROM render_versions")
        let flags = try await db.query("SELECT json_type(document,'$.renderStale'),json_type(document,'$.currentVersionId') FROM projects WHERE id='A'")
        XCTAssertEqual(versionBefore, versions); XCTAssertEqual(flags, [[.null, .null]])
        // A new project selection cannot inherit a previous selection's in-memory proof.
        controller.configureForTesting(router: router, db: db, projectID: "A", revision: 3)
        await controller.handleUICommand("project.save", state: state)
        XCTAssertTrue(state.liveRenderStale)
    }
}
#endif

#if DEBUG
extension SaveCompletionTests {
    func testUndoRedoRenameRefreshesSidebarHeaderAndSelectedNameFromDatabase() async throws {
        let (db,router,controller,state)=try await fixture()
        let rename=await router.dispatch(IPCRequestEnvelope(command:"project.rename",projectId:"A",expectedRevision:0,idempotencyKey:UUID().uuidString,jsonPayload:["name":.string("B")]))
        XCTAssertTrue(rename.ok)
        controller.configureForTesting(router:router,db:db,projectID:"A",revision:1)
        state.liveProjectId="A";state.liveProjectRevision=1;state.selectedProjectName="B"
        state.liveProjects=[.init(id:"A",name:"B")]
        for (command,expected) in [("edit.undo","A"),("edit.redo","B")] {
            await controller.handleUICommand(command,state:state)
            XCTAssertEqual(state.selectedProjectName,expected)
            XCTAssertEqual(state.liveProjects.first { $0.id=="A" }?.name,expected)
            let names=try await db.query("SELECT name FROM projects WHERE id='A'")
            XCTAssertEqual(names,[[.text(expected)]])
        }
    }
}
#endif
