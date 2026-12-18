import Foundation
import XCTest
@testable import AudioStudioApp
import StudioBackend
import StudioFixtures

@MainActor
final class SaveProjectSelectionReviewTests: XCTestCase {
    func testProjectSwitchDuringSaveRefreshCannotClearNewProjectsStaleFlag() async throws {
        let root=FileManager.default.temporaryDirectory.appendingPathComponent("save-selection-review-\(UUID().uuidString)")
        let db=try DatabaseStore(dbURL:root.appendingPathComponent("studio.sqlite"))
        let router=try IPCCommandRouter(db:db,backupDirectory:root.appendingPathComponent("backups"))
        let controller=StudioBackendController(), state=StudioUIState()
        state.liveProjectId="A";state.liveProjectRevision=2;state.liveRenderStale=false
        controller.reviewConfigure(router:router,project:"A",revision:2)
        await router.registerHandler(for:"project.save") { request in
            .success(requestId:request.requestId,result:["revision":"3"])
        }
        await router.registerHandler(for:"project.inspect") { request in
            await MainActor.run {
                controller.reviewConfigure(router:router,project:"B",revision:3)
                state.liveProjectId="B";state.liveProjectRevision=3;state.liveRenderStale=true
            }
            return .success(requestId:request.requestId,result:["revision":"3","graphJson":"{}"])
        }
        await controller.handleUICommand("project.save",state:state)
        print("REVIEW_SAVE_SELECTION",state.liveProjectId as Any,state.liveRenderStale,state.toastMessage as Any)
        XCTAssertEqual(state.liveProjectId,"B")
        XCTAssertTrue(state.liveRenderStale,"Save completion for A changed the render validity of B after selection switched")
    }
}
