import XCTest
import StudioFixtures
import StudioDesignSystem
@testable import StudioScreens

@MainActor
final class AntigravityPresentationTests: XCTestCase {
    func testR31ErrorsPersistTranslateAndRespectOperationOwnership() {
        let previous = StudioRenderEnvironment.isSnapshotMode
        defer { StudioRenderEnvironment.isSnapshotMode = previous }
        StudioRenderEnvironment.isSnapshotMode = false
        let state = StudioUIState()
        let owner = state.beginToastOperation()
        state.showError("export.cancelled",owner:owner)
        let id = state.toastID
        state.expireToast(id)
        XCTAssertTrue(state.modelToastIsError);XCTAssertNotNil(state.toastMessage)
        state.language = .en
        XCTAssertEqual(state.toastMessage,"Export cancelled.")
        let newer = state.beginToastOperation()
        state.showError("effect.invalidRegion",owner:newer)
        state.showError("export.cancelled",owner:owner)
        XCTAssertEqual(state.toastMessage,"The audio region must start before it ends.")
        state.toastMessage = "Đã lưu dự án."
        XCTAssertFalse(state.modelToastIsError)
        state.expireToast(state.toastID)
        XCTAssertNil(state.toastMessage)
    }

    func testR26PluginUIWaitsForActualBackendResponse() {
        let previous = StudioRenderEnvironment.isSnapshotMode
        defer { StudioRenderEnvironment.isSnapshotMode = previous }
        StudioRenderEnvironment.isSnapshotMode = false
        let state = StudioUIState()
        var command: String?
        state.liveCommandHandler = { name,_ in command = name }
        state.dispatchPluginUIAction("plugin.ui.setPolicy",payload:["installationId":"i","policy":"auto"],message:"Đã lưu")
        XCTAssertEqual(command,"plugin.ui.setPolicy");XCTAssertNil(state.toastMessage)
    }
}

extension AntigravityPresentationTests {
    func testRoutingRejectsCycleBeforeDispatchAndKeepsDraft() {
        let previous = StudioRenderEnvironment.isSnapshotMode
        defer { StudioRenderEnvironment.isSnapshotMode = previous }
        StudioRenderEnvironment.isSnapshotMode = false
        let state = StudioUIState()
        state.liveRoutingNodes = [("track","Track",true,"master"),("master","Master",false,nil)]
        state.liveRoutingEdges = [("edge","master","track",false,false,"{}")]
        XCTAssertTrue(LiveRoutingRows.isValid(state))
        state.liveRoutingEnabled["edge"] = true
        var commands = 0
        state.liveCommandHandler = { _,_ in commands += 1 }
        LiveRoutingRows.save(state)
        XCTAssertEqual(commands,0);XCTAssertTrue(state.modelToastIsError)
        XCTAssertEqual(state.liveRoutingEnabled["edge"],true)
    }

    func testSavedStructuredRegionsRemainAvailableToTheEditor() throws {
        let state = StudioUIState()
        let effect: [String:Any] = ["type":"pitch","mode":"manual","params":["pitch.region":["startFrame":100,"endFrame":500]],"paramLocks":["pitch.region"]]
        let json = String(decoding:try JSONSerialization.data(withJSONObject:effect),as:UTF8.self)
        let graph: [String:[[String:Any]]] = ["projects":[["id":"A","name":"A","type":"multitrack","sample_rate":48000,"revision":0,"document":"{}"]],"effects":[["id":"pitch","target_track_id":"track","document":json]]]
        try state.hydrateLiveProject(id:"A",name:"A",graphJSON:String(decoding:try JSONSerialization.data(withJSONObject:graph),as:UTF8.self))
        let saved = try XCTUnwrap(state.liveEffects.first?.params["pitch.region"])
        let region = try JSONSerialization.jsonObject(with:Data(saved.utf8)) as? [String:Int]
        XCTAssertEqual(region,["startFrame":100,"endFrame":500])
        XCTAssertTrue(state.liveEffects.first?.nativeParamLocks.contains("pitch.region") == true)
    }
}
