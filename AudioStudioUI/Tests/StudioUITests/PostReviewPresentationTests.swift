import XCTest
import StudioFixtures
import StudioDesignSystem
@testable import StudioScreens

@MainActor
final class PostReviewPresentationTests: XCTestCase {
    func state(route: StudioRoute = .mastering) -> StudioUIState {
        let state = StudioUIState()
        state.liveProjectId = "A"; state.currentRoute = route
        return state
    }

    func testExportSuccessAndFailureReturnToWorkingScreenAndClearActiveID() {
        let previous = StudioRenderEnvironment.isSnapshotMode
        defer { StudioRenderEnvironment.isSnapshotMode = previous }
        StudioRenderEnvironment.isSnapshotMode = false
        for route in [StudioRoute.timeline, .mixer, .mastering, .results(stale: false)] {
            for succeeds in [true, false] {
                let state = state(route: route)
                let context = state.beginLiveExport(projectID: "A", versionID: "version", selection: UUID())
                XCTAssertEqual(state.currentRoute, .tableOrDetail(.a104_export_rendering))
                let outcome: LiveExportOutcome = succeeds ? .completed("final.wav") : .failed("export.failed")
                XCTAssertTrue(state.finishLiveExport(context, outcome: outcome, selectionIsCurrent: true))
                XCTAssertEqual(state.currentRoute, route)
                XCTAssertTrue(state.liveExportIDs.isEmpty)
                XCTAssertEqual(state.modelToastIsError, !succeeds)
                XCTAssertNotNil(state.toastMessage)
                XCTAssertFalse(state.finishLiveExport(context, outcome: .cancelled, selectionIsCurrent: true))
                XCTAssertEqual(state.currentRoute, route)
                if !succeeds {
                    state.language = .en
                    XCTAssertEqual(state.toastMessage, "Could not export the file.")
                    state.expireToast(state.toastID)
                    XCTAssertNotNil(state.toastMessage)
                }
            }
        }
    }

    func testCancelledExportRetryKeepsOriginAndOldCallbackCannotCancelNewAttempt() {
        let state = state(route: .timeline)
        let first = state.beginLiveExport(projectID: "A", versionID: "v1", selection: UUID())
        XCTAssertTrue(state.finishLiveExport(first, outcome: .cancelled, selectionIsCurrent: true))
        XCTAssertEqual(state.currentRoute, .tableOrDetail(.a105_export_cancelled))
        XCTAssertTrue(state.liveExportIDs.isEmpty)
        let retry = state.beginLiveExport(projectID: "A", versionID: "v1", selection: UUID())
        XCTAssertEqual(retry.returnRoute, .timeline)
        XCTAssertFalse(state.finishLiveExport(first, outcome: .failed("export.cancelled"), selectionIsCurrent: true))
        XCTAssertEqual(state.liveExportIDs["A"], retry.id)
        XCTAssertEqual(state.currentRoute, .tableOrDetail(.a104_export_rendering))
        XCTAssertTrue(state.finishLiveExport(retry, outcome: .completed("retry.wav"), selectionIsCurrent: true))
        XCTAssertEqual(state.currentRoute, .timeline)
        // Leaving the cancelled flow discards its old origin.
        let cancelled = state.beginLiveExport(projectID: "A", versionID: "v1", selection: UUID())
        state.finishLiveExport(cancelled, outcome: .cancelled, selectionIsCurrent: true)
        state.currentRoute = .mastering
        state.currentRoute = .tableOrDetail(.a105_export_cancelled)
        let fallback = state.beginLiveExport(projectID: "A", versionID: "v1", selection: UUID())
        XCTAssertEqual(fallback.returnRoute, .results(stale: state.liveRenderStale))
    }

    func testNavigationProjectChangeAndNewerExportOwnTheirPresentation() {
        let state = state()
        let first = state.beginLiveExport(projectID: "A", versionID: "v1", selection: UUID())
        let newer = state.beginLiveExport(projectID: "A", versionID: "v2", selection: UUID())
        XCTAssertFalse(state.finishLiveExport(first, outcome: .cancelled, selectionIsCurrent: true))
        XCTAssertEqual(state.liveExportIDs["A"], newer.id)
        state.currentRoute = .versions
        state.toastMessage = "new notice"
        XCTAssertFalse(state.finishLiveExport(newer, outcome: .failed("export.failed"), selectionIsCurrent: true))
        XCTAssertEqual(state.currentRoute, .versions); XCTAssertEqual(state.toastMessage, "new notice")
        XCTAssertTrue(state.liveExportIDs.isEmpty)
        let background = state.beginLiveExport(projectID: "A", versionID: "v1", selection: UUID())
        state.clearLiveProject(); state.liveProjectId = "B"; state.currentRoute = .mixer
        let projectB = state.beginLiveExport(projectID: "B", versionID: "vB", selection: UUID())
        XCTAssertFalse(state.finishLiveExport(background, outcome: .completed("A.wav"), selectionIsCurrent: false))
        XCTAssertEqual(state.liveExportIDs["B"], projectB.id)
        XCTAssertNil(state.liveExportIDs["A"])
        XCTAssertEqual(state.currentRoute, .tableOrDetail(.a104_export_rendering))
    }

    func testExportCompletionPreservesNewNoticeAndCurrentRenderStaleness() {
        let state = state(route: .results(stale: false))
        let context = state.beginLiveExport(projectID: "A", versionID: "v", selection: UUID())
        state.liveRenderStale = true
        state.showError("effect.invalidRegion")
        let newer = state.toastMessage
        state.finishLiveExport(context, outcome: .completed("final.wav"), selectionIsCurrent: true)
        XCTAssertEqual(state.currentRoute, .results(stale: true))
        XCTAssertEqual(state.toastMessage, newer)
        XCTAssertTrue(state.modelToastIsError)
    }

    func testLateCancellationNoticeStillBelongsToTheSameExport() {
        let state = state(route: .timeline)
        let context = state.beginLiveExport(projectID: "A", versionID: "v", selection: UUID())
        let cancelOwner = state.beginToastOperation()
        state.claimExportNotice(context, owner: cancelOwner)
        // The backend reports completed before cancel can win.
        state.finishLiveExport(context, outcome: .completed("final.wav"), selectionIsCurrent: true)
        XCTAssertEqual(state.currentRoute, .timeline)
        XCTAssertTrue(state.toastMessage?.contains("final.wav") == true)
        XCTAssertTrue(state.liveExportIDs.isEmpty)
    }

    func testRoutingPartialNoticeTranslatesAndRetainsError() {
        let state = state()
        state.showError("routing.partial|1|3|project.staleRevision")
        XCTAssertTrue(state.toastMessage?.contains("1/3") == true)
        XCTAssertTrue(state.modelToastIsError)
        state.language = .en
        XCTAssertTrue(state.toastMessage?.contains("Saved 1/3 routing changes") == true)
        XCTAssertTrue(state.toastMessage?.contains("Project has changed") == true)
        state.expireToast(state.toastID)
        XCTAssertNotNil(state.toastMessage)
    }

    func testRoutingCycleAndLockedOrMissingTargetsNeverDispatch() {
        let state = state()
        state.liveRoutingNodes = [("track", "Track", true, "master"), ("master", "Master", false, nil)]
        state.liveRoutingEdges = [("edge", "master", "track", false, false, "{}")]
        state.liveRoutingEnabled["edge"] = true
        var commands = 0
        state.liveCommandHandler = { _,_ in commands += 1 }
        LiveRoutingRows.save(state)
        XCTAssertEqual(commands, 0); XCTAssertNil(state.liveRoutingSave)
        state.liveRoutingEdges = [("edge", "track", "master", true, true, "{}")]
        state.liveRoutingEnabled["edge"] = false
        LiveRoutingRows.save(state)
        XCTAssertEqual(commands, 0); XCTAssertNil(state.liveRoutingSave)
        state.liveRoutingEnabled = [:]; state.liveRoutingDestinations["missing-track"] = "master"
        LiveRoutingRows.save(state)
        XCTAssertEqual(commands, 0); XCTAssertNil(state.liveRoutingSave)
    }
}
