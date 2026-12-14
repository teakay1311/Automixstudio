import XCTest
import SwiftUI
@testable import StudioScreens
import StudioFixtures
import StudioDesignSystem

@MainActor
final class LiveQCRegressionTests: XCTestCase {
    func testLiveQCDoesNotInventMeasurementsForEmptyProject() {
        let previous = StudioRenderEnvironment.isSnapshotMode
        StudioRenderEnvironment.isSnapshotMode = false
        defer { StudioRenderEnvironment.isSnapshotMode = previous }
        let state = StudioUIState()
        XCTAssertTrue(state.liveQCGates.isEmpty)
        let view = QCReportView(state: state)
        XCTAssertTrue(view.rows.isEmpty, "An unrendered project has no measured QC rows; fixture PASS/LUFS values must stay in snapshot mode")
        state.liveQCGates = [LiveQCGateItem(id: "true_peak", value: "+1.2 dBTP", status: "FAIL", threshold: "<= -1 dBTP", detail: "Measured failure")]
        XCTAssertEqual(view.rows.count, 1)
        XCTAssertEqual(view.rows.first?.0, "true_peak"); XCTAssertEqual(view.rows.first?.1, "+1.2 dBTP"); XCTAssertEqual(view.rows.first?.2, "FAIL")
        XCTAssertEqual(view.statusColor("PASS"), StudioColors.green)
        XCTAssertEqual(view.statusColor("WARN"), StudioColors.amber)
        XCTAssertEqual(view.statusColor("FAIL"), StudioColors.red)
        XCTAssertEqual(view.statusColor("not_measured"), StudioColors.muted)
        state.liveQCGates = []; XCTAssertTrue(view.rows.isEmpty)
    }
}
