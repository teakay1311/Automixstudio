import XCTest
import StudioFixtures
@testable import StudioScreens

@MainActor
final class LivePluginPickerRegressionTests: XCTestCase {
    func testD27PickerIncludesManualPluginAndUsesExplicitTargetID() {
        let state = StudioUIState()
        state.liveMasterBusID = "master-bus"
        state.pluginItems = [
            PluginRowItem(id: "manual", name: "Manual", vendor: "QA", category: "Effect", format: "VST3", status: .manualOnly),
            PluginRowItem(id: "quarantined", name: "Quarantined", vendor: "QA", category: "Effect", format: "VST3", status: .ready, quarantined: true),
            PluginRowItem(id: "disabled", name: "Disabled", vendor: "QA", category: "Effect", format: "VST3", status: .manualOnly, policy: "disabled")]
        let picker = PluginPickerSheet(state: state, targetName: "Master Vocal", targetID: "vocal-track")
        XCTAssertEqual(picker.availablePlugins.map(\.id), ["manual"])
        XCTAssertEqual(picker.targetID, "vocal-track")
        XCTAssertNil(PluginPickerSheet(state: state, targetName: "Master Vocal").targetID)
    }

    func testD27BatchCountsComeFromCurrentScanScope() {
        let state = StudioUIState()
        state.pluginItems = []
        XCTAssertEqual(PluginBatchScopeModal(state: state).eligibleCount(scope: "Tất cả"), 0)
        state.pluginItems = [
            PluginRowItem(id: "new", name: "New", vendor: "QA", category: "Effect", format: "VST3", status: .unscanned),
            PluginRowItem(id: "stale", name: "Stale", vendor: "QA", category: "Effect", format: "VST3", status: .ready, scanState: "stale"),
            PluginRowItem(id: "active", name: "Active", vendor: "QA", category: "Effect", format: "VST3", status: .scanning),
            PluginRowItem(id: "missing", name: "Missing", vendor: "QA", category: "Effect", format: "VST3", status: .unscanned, availability: "missing")]
        let modal = PluginBatchScopeModal(state: state)
        XCTAssertEqual(modal.eligibleCount(scope: "Chưa quét"), 1)
        XCTAssertEqual(modal.eligibleCount(scope: "Cần quét lại"), 1)
        XCTAssertEqual(modal.eligibleCount(scope: "Tất cả"), 2)
    }
}
