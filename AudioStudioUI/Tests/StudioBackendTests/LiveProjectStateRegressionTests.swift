import Foundation
import XCTest
import StudioFixtures
import StudioDesignSystem
@testable import StudioBackend

@MainActor
final class LiveProjectStateRegressionTests: XCTestCase {
    func testD27PluginEditorUsesSavedNativeValuesAndRealProfileDescriptors() throws {
        let state = StudioUIState()
        func encoded(_ value: [String: Any]) throws -> String {
            String(decoding: try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys]), as: UTF8.self)
        }
        let pin: [String: Any] = ["nativeParams": ["0": 0.75], "locked": false, "required": true, "nativeParamLocks": ["1"]]
        let profile: [String: Any] = ["nativeParameters": [
            ["nativeParamId": "0", "title": "Drive", "currentNormalized": 0.12, "readOnly": false, "hidden": false, "meter": false],
            ["nativeParamId": "1", "title": "Output", "currentNormalized": 0.4, "readOnly": false, "hidden": false, "meter": false],
            ["nativeParamId": "2", "title": "Hidden", "currentNormalized": 0.2, "readOnly": false, "hidden": true, "meter": false]
        ]]
        let graph: [String: [[String: Any]]] = [
            "projects": [["id": "A", "name": "QA", "type": "multitrack", "sample_rate": 48000, "revision": 0, "document": "{}"]],
            "effects": [["id": "plugin-effect", "target_track_id": "track", "document": try encoded(["type": "external_plugin", "mode": "manual", "pluginPin": pin, "params": [:]])]],
            "plugin_effect_pins": [["effect_id": "plugin-effect", "profile_id": "profile", "document": try encoded(pin)]],
            "plugin_profiles": [["profile_id": "profile", "document": try encoded(profile)]]
        ]
        try state.hydrateLiveProject(id: "A", name: "QA", graphJSON: String(decoding: try JSONSerialization.data(withJSONObject: graph), as: UTF8.self))
        let effect = try XCTUnwrap(state.liveEffects.first)
        XCTAssertEqual(effect.params["0"].flatMap(Double.init), 0.75, "Saved instance value must override the scan baseline")
        XCTAssertEqual(effect.params["1"].flatMap(Double.init), 0.4, "Unchanged parameter must use its actual baseline")
        XCTAssertEqual(effect.mode, "manual")
        XCTAssertNil(effect.params["2"], "Hidden native parameters must not become editable controls")
        XCTAssertEqual(effect.nativeParameterNames, ["0": "Drive", "1": "Output"])
        XCTAssertEqual(effect.nativeParamLocks, ["1"])
        XCTAssertTrue(effect.pluginRequired)
        XCTAssertFalse(effect.pluginLocked)
    }

    func testD22LiveImportExportUseCallbacksInsteadOfFixtureDialogs() {
        let previous = StudioRenderEnvironment.isSnapshotMode
        StudioRenderEnvironment.isSnapshotMode = false
        defer { StudioRenderEnvironment.isSnapshotMode = previous }
        let state = StudioUIState()
        var imports = 0, exports = 0
        state.onRequestImportAudio = { imports += 1 }
        state.onRequestExportAudio = { exports += 1 }
        state.requestImportAudio()
        state.requestExportAudio()
        XCTAssertEqual(imports, 1)
        XCTAssertEqual(exports, 1)
        XCTAssertNil(state.activeDialog)
    }

    func testD24EmptyLiveProjectCannotDispatchRenderOrRefineRender() {
        let previous = StudioRenderEnvironment.isSnapshotMode
        StudioRenderEnvironment.isSnapshotMode = false
        defer { StudioRenderEnvironment.isSnapshotMode = previous }
        let state = StudioUIState()
        var calls = 0
        state.liveCommandHandler = { _, _ in calls += 1 }
        state.dispatchAction("processing.start")
        state.dispatchAction("intent.apply", payload: ["processAfterApply": "true"])
        XCTAssertEqual(calls, 0)
        XCTAssertNotNil(state.toastMessage)
        XCTAssertEqual(state.currentRoute, .home)
    }
    func testD28ClearingProjectClearsItsNameAndSelection() {
        let state = StudioUIState()
        state.selectedProjectName = "Old project"
        state.liveProjectId = "old"
        state.clearLiveProject()
        XCTAssertEqual(state.selectedProjectName, "")
        XCTAssertNil(state.liveProjectId)
    }

    func testD28RefreshPrunesSoloStateForRemovedTrack() throws {
        let state = StudioUIState()
        state.liveProjectId = "A"
        state.trackSoloStates = ["deleted-track": true]
        let graph = #"{"projects":[{"id":"A","name":"A","type":"multitrack","sample_rate":48000,"revision":0,"document":"{}"}],"tracks":[],"assets":[],"buses":[],"effects":[],"render_versions":[]}"#
        try state.hydrateLiveProject(id: "A", name: "A", graphJSON: graph, resetPresentation: false)
        XCTAssertEqual(state.trackSoloStates, [:])
    }
}
