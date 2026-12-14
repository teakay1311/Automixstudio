import XCTest
import Foundation
@testable import StudioDesignSystem
@testable import StudioFixtures

final class ArtboardCoverageTests: XCTestCase {
    func testAll150ArtboardsMatchManifest() throws {
        let manifest = try RegistryLoader.loadManifest()
        XCTAssertEqual(manifest.count, 150, "UI_Kit/manifest.json must contain 150 artboards")
        XCTAssertEqual(ArtboardID.allCases.count, 150, "ArtboardID enum must contain 150 cases")

        let manifestByID = Dictionary(uniqueKeysWithValues: manifest.map { ($0.id, $0) })
        for artboard in ArtboardID.allCases {
            let item = try XCTUnwrap(manifestByID[artboard.rawValue], "Missing manifest entry for \(artboard.rawValue)")
            XCTAssertEqual(artboard.title, item.title, "Title mismatch for \(artboard.rawValue)")
            XCTAssertEqual(artboard.group, item.group, "Group mismatch for \(artboard.rawValue)")
        }
    }

    func testSettingsHas7TabsIncludingPlugin() {
        XCTAssertEqual(StudioSettingsTab.allCases.count, 7)
        XCTAssertTrue(StudioSettingsTab.allCases.contains(.plugins))
    }

    func testAll26EffectSpecsPresent() {
        XCTAssertEqual(EffectFixtures.all.count, 26)
    }

    func testAll28StructuredDialogsPresent() {
        XCTAssertEqual(DialogFixtures.structured.count, 28)
    }

    func testPluginFixturesPresent() {
        XCTAssertEqual(PluginFixtures.defaultLibraryRows.count, 8)
    }

    func testRegistriesLoadCleanly() throws {
        let dsp = try RegistryLoader.loadDSPRegistry()
        XCTAssertEqual(dsp.effects.count, 32)
        XCTAssertEqual(dsp.effects.flatMap(\.parameters).count, 189)

        let notifications = try RegistryLoader.loadNotificationsRegistry()
        XCTAssertEqual(notifications.events.count, 151)

        let uiActions = try RegistryLoader.loadUIActionsRegistry()
        XCTAssertEqual(uiActions.actions.count, 634)
        XCTAssertEqual(uiActions.artboards.count, 150)

        let pluginActions = try RegistryLoader.loadPluginUIActions()
        XCTAssertEqual(pluginActions.actions.count, 35)
        XCTAssertEqual(pluginActions.localActions.count, 3)
    }

    @MainActor
    func testPluginSearchLocalizationUndoAndRegistryStore() throws {
        let previousMode=StudioRenderEnvironment.isSnapshotMode
        defer { StudioRenderEnvironment.isSnapshotMode=previousMode }
        StudioRenderEnvironment.isSnapshotMode=true
        let state = StudioUIState()
        StudioRenderEnvironment.isSnapshotMode=false
        XCTAssertEqual(state.filteredPlugins.count, 8)
        state.pluginSearchQuery = "fabfilter"
        XCTAssertEqual(state.filteredPlugins.count, 1)
        state.clearPluginFilters()
        XCTAssertEqual(state.filteredPlugins.count, 8)

        state.language = .en
        XCTAssertEqual(state.t("Cài đặt"), "Settings")
        state.language = .vi
        XCTAssertEqual(state.t("Cài đặt"), "Cài đặt")

        StudioRenderEnvironment.isSnapshotMode=true
        state.dispatchMockAction("test.action", message: "ok")
        XCTAssertEqual(state.undoStack.count, 1)
        state.undo()
        XCTAssertEqual(state.undoStack.count, 0)
        XCTAssertEqual(state.redoStack.count, 1)
        state.redo()
        XCTAssertEqual(state.undoStack.count, 1)
        StudioRenderEnvironment.isSnapshotMode=false

        XCTAssertNotNil(StudioRegistryStore.shared.dspTooltip(forLabel: "Gain", languageCode: "en"))
        XCTAssertGreaterThanOrEqual(PluginFixtures.defaultLibraryRows.filter { !$0.alternateFormats.isEmpty }.count, 2)
        XCTAssertEqual(StudioStrings.t("Dự án mới", language: .en), "New Project")
        XCTAssertEqual(StudioStrings.t("Quét hàng loạt", language: .en), "Batch Scan")
        StudioRenderEnvironment.isSnapshotMode = true
        XCTAssertEqual(StudioStrings.t("Cài đặt", language: .en), "Cài đặt")
        StudioRenderEnvironment.isSnapshotMode = false
    }

    func testNoUnstableOffsetForEachInSources() throws {
        let sourcesRoot = RegistryLoader.locateRepoRoot().appendingPathComponent("AudioStudioUI/Sources")
        let enumerator = FileManager.default.enumerator(at: sourcesRoot, includingPropertiesForKeys: nil)
        var offsetHits: [String] = []
        while let url = enumerator?.nextObject() as? URL {
            if url.pathExtension == "swift", let text = try? String(contentsOf: url, encoding: .utf8),
               text.contains("id: \\.offset") {
                offsetHits.append(url.lastPathComponent)
            }
        }
        XCTAssertTrue(offsetHits.isEmpty, "Unstable id: \\.offset found in: \(offsetHits)")
    }

    func testAll38PluginUIActionsReferencedInSources() throws {
        let pluginActions = try RegistryLoader.loadPluginUIActions()
        let allIDs = pluginActions.actions.map(\.id) + pluginActions.localActions.map(\.id)
        let sourcesRoot = RegistryLoader.locateRepoRoot().appendingPathComponent("AudioStudioUI/Sources")
        let enumerator = FileManager.default.enumerator(at: sourcesRoot, includingPropertiesForKeys: nil)
        var combined = ""
        while let url = enumerator?.nextObject() as? URL {
            if url.pathExtension == "swift", let text = try? String(contentsOf: url, encoding: .utf8) {
                combined += text + "\n"
            }
        }
        let missing = allIDs.filter { !combined.contains($0) }
        XCTAssertTrue(missing.isEmpty, "Missing plugin UI action IDs in Sources: \(missing)")
    }
}
