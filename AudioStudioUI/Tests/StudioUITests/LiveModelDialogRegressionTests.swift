import XCTest
import StudioFixtures
import StudioDesignSystem
@testable import StudioScreens

@MainActor
final class LiveModelDialogRegressionTests: XCTestCase {
    func testRefreshFailureInvalidatesOnlySingleModelConfirmation() throws {
        let previous = StudioRenderEnvironment.isSnapshotMode
        defer { StudioRenderEnvironment.isSnapshotMode = previous }
        StudioRenderEnvironment.isSnapshotMode = false
        let state = StudioUIState()
        let view = SettingsWorkspaceView(state: state, activeTab: .models)
        let row = ["modelId": "MixQA", "version": "1", "state": "verified"]
        var commands: [String] = []
        state.liveCommandHandler = { cmd, _ in commands.append(cmd) }
        for remove in [true, false] {
            state.applyModelList([row])
            state.openModelDialog(row, remove: remove)
            let spec = try XCTUnwrap(DialogFixtures.structuredByID[remove ? .a45_model_remove : .a39_model_download])
            let dialog = StructuredDialogView(state: state, spec: spec)
            XCTAssertTrue(dialog.canConfirmModel)
            state.applyModelList(nil)
            XCTAssertTrue(view.models(matching: "", filter: "Tất cả model").isEmpty)
            XCTAssertEqual(state.liveModelsList, [row])
            XCTAssertNil(state.activeDialog)
            XCTAssertFalse(dialog.canConfirmModel)
            dialog.confirmModel()
            state.openModelDialog(row, remove: remove)
            XCTAssertNil(state.activeDialog)
            state.applyModelList([row])
            XCTAssertEqual(view.models(matching: "mixqa", filter: "Sẵn sàng"), [row])
            state.openModelDialog(row, remove: remove)
            state.applyModelList([["modelId": "MixQA", "version": "2"]])
            dialog.confirmModel()
            XCTAssertNil(state.activeDialog)
        }
        XCTAssertTrue(commands.isEmpty)
        state.openModelDialog()
        state.applyModelList(nil)
        XCTAssertEqual(state.activeDialog, .a39_model_download)
        let pack = StructuredDialogView(state: state, spec: try XCTUnwrap(DialogFixtures.structuredByID[.a39_model_download]))
        pack.confirmModel()
        XCTAssertEqual(commands, ["model.installRecommended"])
    }

    func testModelErrorOwnershipAndRecovery() {
        let previous = StudioRenderEnvironment.isSnapshotMode
        defer { StudioRenderEnvironment.isSnapshotMode = previous }
        StudioRenderEnvironment.isSnapshotMode = false
        let state = StudioUIState()
        for lang in [StudioLanguage.en, .vi] {
            state.language = lang
            state.applyModelList(nil)
            XCTAssertTrue(state.modelToastIsError)
            state.applyModelList([])
            XCTAssertNil(state.toastMessage)
            let owner = state.beginModelNotice()
            state.showModelResult(.action(removing: true, id: "X", version: "1", succeeded: false,
                                          errorKey: "model.inUse"), owner: owner)
            let main = StudioStrings.localizeError("model.inUse", language: lang)
            let warning = state.t("Không thể cập nhật danh sách model.")
            for _ in 0..<2 {
                state.applyModelList(nil)
                state.applyModelList(nil)
                XCTAssertEqual(state.toastMessage, main + " " + warning)
                state.applyModelList([])
                state.applyModelList([])
                XCTAssertEqual(state.toastMessage, main)
                XCTAssertTrue(state.modelToastIsError)
            }
            state.toastMessage = "Next"
            state.applyModelList([])
            XCTAssertEqual(state.toastMessage, "Next")
            XCTAssertFalse(state.modelToastIsError)
        }
    }

    func testModelOutcomesSurviveOverlappingRefreshAndRecovery() {
        let previous = StudioRenderEnvironment.isSnapshotMode
        defer { StudioRenderEnvironment.isSnapshotMode = previous }
        StudioRenderEnvironment.isSnapshotMode = false
        for removing in [false, true] {
            for ok in [false, true] {
                let state = StudioUIState()
                state.language = .en
                let owner = state.beginModelNotice()
                state.applyModelList(nil)
                state.showModelResult(.action(removing: removing, id: "QA", version: "1",
                                              succeeded: ok, errorKey: nil), owner: owner)
                XCTAssertTrue(state.modelToastIsError)
                XCTAssertTrue(state.toastMessage?.hasSuffix("Could not refresh the model list.") == true)
                let warningID = state.toastID
                state.language = .vi
                state.applyModelList([])
                let expected = StudioStrings.modelActionMessage(removing: removing, modelID: "QA", version: "1",
                                                               succeeded: ok, errorKey: nil, refreshed: true, language: .vi)
                XCTAssertEqual(state.toastMessage, expected)
                XCTAssertEqual(state.modelToastIsError, !ok)
                XCTAssertNotEqual(state.toastID, warningID)
                state.expireToast(warningID)
                XCTAssertEqual(state.toastMessage, expected)
            }
        }
    }

    func testModelDismissalNavigationAndRepeatedText() {
        let state = StudioUIState()
        let pack = StudioStrings.ModelResult.transfer(.checkRecommended, succeeded: true, errorKey: nil)
        let first = state.beginModelNotice()
        state.showModelResult(pack, owner: first)
        let firstID = state.toastID
        let second = state.beginModelNotice()
        state.showModelResult(pack, owner: second)
        XCTAssertNotEqual(state.toastID, firstID)
        state.expireToast(firstID)
        XCTAssertNotNil(state.toastMessage)
        state.applyModelList(nil)
        state.toastMessage = nil
        state.applyModelList([])
        state.showModelResult(pack, owner: second)
        XCTAssertNil(state.toastMessage)
        let third = state.beginModelNotice()
        state.currentRoute = .queue
        state.currentRoute = .home
        state.showModelResult(pack, owner: third)
        XCTAssertNil(state.toastMessage)
        let fourth = state.beginModelNotice()
        state.toastMessage = "Export"
        state.showModelResult(pack, owner: fourth)
        XCTAssertEqual(state.toastMessage, "Export")
    }

    func testClosingPreviousToastPreservesPendingModelResponse() {
        let results: [StudioStrings.ModelResult] = [
            .action(removing: false, id: "QA", version: "1", succeeded: true, errorKey: nil),
            .action(removing: false, id: "QA", version: "1", succeeded: false, errorKey: "model.releaseNotVerified"),
            .action(removing: true, id: "QA", version: "1", succeeded: true, errorKey: nil),
            .transfer(.checkRecommended, succeeded: true, errorKey: nil),
            .transfer(.pause, succeeded: false, errorKey: nil)
        ]
        for result in results {
            let state = StudioUIState()
            state.toastMessage = "Export"
            let old = state.toastID
            let owner = state.beginModelNotice()
            state.dismissToast(old)
            XCTAssertNil(state.toastMessage)
            XCTAssertEqual(state.modelNoticeOwner, owner)
            state.showModelResult(result, owner: owner)
            state.dismissToast(old)
            state.expireToast(old)
            XCTAssertNotNil(state.toastMessage)
            XCTAssertEqual(state.toastMessage, result.message(language: state.language))
            XCTAssertEqual(state.modelToastIsError, result.isError)
        }
    }

    func testClosingListWarningDoesNotCancelPendingModelOrRepairList() {
        let state = StudioUIState()
        let pack = StudioStrings.ModelResult.transfer(.checkRecommended, succeeded: true, errorKey: nil)
        state.applyModelList(nil)
        let warning = state.toastID
        let owner = state.beginModelNotice()
        state.dismissToast(warning)
        XCTAssertNil(state.toastMessage)
        XCTAssertTrue(state.modelListRefreshFailed)
        state.showModelResult(pack, owner: owner)
        XCTAssertNotNil(state.toastMessage)
        state.applyModelList(nil)
        let combined = state.toastID
        let next = state.beginModelNotice()
        state.dismissToast(combined)
        XCTAssertNotNil(state.toastMessage)
        state.dismissToast(state.toastID)
        state.showModelResult(pack, owner: next)
        state.applyModelList([])
        XCTAssertEqual(state.toastMessage, pack.message(language: state.language))
        state.dismissToast(state.toastID)
        state.showModelResult(pack, owner: next)
        XCTAssertNil(state.toastMessage)
    }

    func testRepeatedOrdinaryToastIgnoresStaleCloseAndExpiryWithoutCommands() {
        let state = StudioUIState()
        let rows = [["modelId": "QA", "version": "1"]]
        state.applyModelList(rows)
        state.liveCommandHandler = { command, _ in XCTFail("Unexpected command: \(command)") }
        state.toastMessage = "Export"
        let old = state.toastID
        state.toastMessage = "Export"
        XCTAssertNotEqual(old, state.toastID)
        state.dismissToast(old)
        state.expireToast(old)
        XCTAssertEqual(state.toastMessage, "Export")
        let current = state.toastID
        let owner = state.beginModelNotice()
        state.expireToast(current)
        state.dismissToast(current)
        XCTAssertNil(state.toastMessage)
        XCTAssertEqual(state.modelNoticeOwner, owner)
        XCTAssertEqual(state.currentModelRows, rows)
    }

    func testPauseAndPackWarningsAreIndependent() {
        let state = StudioUIState()
        for action in [StudioStrings.ModelTransferAction.pause, .checkRecommended] {
            for ok in [false, true] {
                let owner = state.beginModelNotice()
                state.showModelResult(.transfer(action, succeeded: ok, errorKey: nil), owner: owner)
                let primary = state.toastMessage
                state.applyModelList(nil)
                XCTAssertTrue(state.modelToastIsError)
                state.applyModelList([])
                XCTAssertEqual(state.toastMessage, primary)
                XCTAssertEqual(state.modelToastIsError, !ok)
                if ok && action == .pause { XCTAssertNil(state.toastMessage) }
            }
        }
    }

    func testPluginQueuePreservesNamesFormatsAndRawStatus() {
        let previous = StudioRenderEnvironment.isSnapshotMode
        defer { StudioRenderEnvironment.isSnapshotMode = previous }
        StudioRenderEnvironment.isSnapshotMode = false
        let state = StudioUIState()
        let view = QueueWorkspaceView(state: state)
        for (code, vi, en) in [("running", "Đang quét", "Scanning"), ("paused", "Tạm dừng", "Pause"),
                               ("succeeded", "Hoàn tất", "Completed"), ("cancelled", "Đã hủy", "Cancelled")] {
            let job = QueueJobItem(id: "job", title: "Quét Plugin · X · Y", subtitle: vi + " · VST3",
                                   actionTitle: vi, reorderDisabled: true, kind: .plugin, runtimeState: code)
            state.language = .en
            XCTAssertEqual(view.rowLabels(job).title, "Plugin scan · X · Y")
            XCTAssertEqual(view.rowLabels(job).subtitle, en + " · VST3")
            XCTAssertEqual(state.t(job.actionTitle), en)
            XCTAssertEqual(state.t("Kiểm tra lại"), "Check again")
            state.language = .vi
            XCTAssertEqual(view.rowLabels(job).subtitle, job.subtitle)
            XCTAssertEqual(job.runtimeState, code)
        }
    }

    func testRuntimeRequiresExplicitWorkerStatus() {
        let state = StudioUIState()
        state.language = .vi
        let view = RuntimeSetupView(state: state)
        XCTAssertEqual(view.componentStatus("pythonReady"), "Chưa xác minh")
        state.liveRuntimeReport = ["pythonReady": "true", "pluginWorkerReady": "false"]
        XCTAssertEqual(view.componentStatus("pythonReady"), "Sẵn sàng")
        XCTAssertEqual(view.componentStatus("pluginWorkerReady"), "Chưa sẵn sàng")
        state.liveRuntimeReport = ["pythonReady": "unknown"]
        state.language = .en
        XCTAssertEqual(view.componentStatus("pythonReady"), "Unverified")
        XCTAssertEqual(view.componentStatus("pluginWorkerReady"), "Unverified")
    }

    func testDownloadPackFieldsFollowLanguage() throws {
        let previous = StudioRenderEnvironment.isSnapshotMode
        defer { StudioRenderEnvironment.isSnapshotMode = previous }
        StudioRenderEnvironment.isSnapshotMode = false
        let state = StudioUIState()
        let spec = try XCTUnwrap(DialogFixtures.structuredByID[.a39_model_download])
        state.openModelDialog()
        let dialog = StructuredDialogView(state: state, spec: spec)
        state.liveRuntimeReport = ["pythonReady": "true"]
        XCTAssertEqual(StudioRegistryStore.shared.recommendedModels?.count, 2)
        for language in [StudioLanguage.vi, .en, .vi] {
            state.language = language
            XCTAssertEqual(spec.fields.map { dialog.fieldValue($0) }, language == .en ? [
                "2 recommended models", "No models eligible for download",
                "Apple Silicon", "Varies by model"
            ] : [
                "2 model khuyến nghị", "Chưa có model đủ điều kiện tải",
                "Apple Silicon", "Theo từng model"
            ])
            XCTAssertEqual(dialog.displayText(spec.primary), language == .vi ? "Kiểm tra" : "Check")
            XCTAssertEqual(dialog.displayText(spec.fields[1].label), language == .vi ? "Khả năng tải" : "Download availability")
        }
    }

    func testRecommendedCheckNeverClaimsRuntimeReadiness() throws {
        let previous = StudioRenderEnvironment.isSnapshotMode
        defer { StudioRenderEnvironment.isSnapshotMode = previous }
        StudioRenderEnvironment.isSnapshotMode = false
        let state = StudioUIState()
        let spec = try XCTUnwrap(DialogFixtures.structuredByID[.a39_model_download])
        var commands: [String] = []
        state.liveCommandHandler = { command, _ in commands.append(command) }
        for language in [StudioLanguage.vi, .en, .vi] {
            state.language = language
            for report in [["pythonReady": "true"], ["pythonReady": "false"], [:],
                           ["pythonReady": "unknown"], ["pythonReady": "true", "pluginWorkerReady": "false"]] {
                state.liveRuntimeReport = report
                state.openModelDialog()
                let dialog = StructuredDialogView(state: state, spec: spec)
                XCTAssertEqual(dialog.fieldValue(spec.fields[2]), "Apple Silicon")
                XCTAssertTrue(dialog.displayText(spec.body).contains(language == .vi ? "Chẩn đoán" : "Diagnostics"))
                XCTAssertFalse(dialog.displayText(spec.body).contains("DSP"))
                state.activeDialog = nil
                dialog.confirmModel()
                XCTAssertTrue(commands.isEmpty)
                state.openModelDialog()
                let live = StructuredDialogView(state: state, spec: spec)
                live.confirmModel()
                live.confirmModel()
                XCTAssertEqual(commands, ["model.installRecommended"])
                XCTAssertEqual(state.liveRuntimeReport, report)
                commands.removeAll()
            }
        }
    }

    func testDownloadTextIsScopedToLiveDownloadDialog() throws {
        let previous = StudioRenderEnvironment.isSnapshotMode
        defer { StudioRenderEnvironment.isSnapshotMode = previous }
        StudioRenderEnvironment.isSnapshotMode = false
        let state = StudioUIState()
        let spec = try XCTUnwrap(DialogFixtures.structuredByID[.a39_model_download])
        let original = [spec.title, spec.body, spec.primary, spec.secondary] + spec.fields.map(\.label)
        let english = ["Download AI Models", "Compatibility and integrity will be verified after download.",
                       "Download", "Cancel", "Model", "Model Weights Size", "Device", "License"]
        for language in [StudioLanguage.en, .vi, .en] {
            state.language = language
            state.openModelDialog(["modelId": "test", "version": "1"])
            let dialog = StructuredDialogView(state: state, spec: spec)
            XCTAssertEqual(original.map { dialog.displayText($0) }, language == .en ? english : original)
            state.activeDialog = nil
        }
        for id in [ArtboardID.a45_model_remove, .a55_delete_project, .a56_rename_project] {
            let other = try XCTUnwrap(DialogFixtures.structuredByID[id])
            XCTAssertEqual(StructuredDialogView(state: state, spec: other).displayText(other.secondary), other.secondary)
        }
        XCTAssertEqual(StudioStrings.recommendedModelCount(0, language: .en), "0 recommended models")
        XCTAssertEqual(StudioStrings.recommendedModelCount(1, language: .en), "1 recommended model")
        XCTAssertEqual(StudioStrings.recommendedModelCount(3, language: .en), "3 recommended models")
        StudioRenderEnvironment.isSnapshotMode = true
        let snapshot = StructuredDialogView(state: state, spec: spec)
        XCTAssertEqual(original.map { snapshot.displayText($0) }, original)
        XCTAssertEqual(spec.fields.map { snapshot.fieldValue($0) }, spec.fields.map(\.value))
    }

    func testPackDoesNotInferEligibilityFromMetadataOrMissingRegistry() throws {
        let candidate = try JSONDecoder().decode(ModelRegistryEntry.self, from:
            Data(#"{"id":"candidate","tier":"recommended","downloadEnabled":true,"status":"verified_release"}"#.utf8))
        XCTAssertEqual(StructuredDialogView.downloadAvailability([candidate], language: .en), "Download availability unknown")
        XCTAssertEqual(StructuredDialogView.downloadAvailability(nil, language: .vi), "Chưa xác định khả năng tải")
        XCTAssertEqual(StructuredDialogView.downloadAvailability([], language: .vi), "Chưa có model đủ điều kiện tải")
    }

    func testDownloadLeavesModelDataUntranslated() throws {
        let previous = StudioRenderEnvironment.isSnapshotMode
        defer { StudioRenderEnvironment.isSnapshotMode = previous }
        StudioRenderEnvironment.isSnapshotMode = false
        let state = StudioUIState()
        let spec = try XCTUnwrap(DialogFixtures.structuredByID[.a39_model_download])
        let row = ["modelId": "QA", "version": "2", "name": "Hủy", "size": "164 MiB", "backend": "Tải xuống"]
        state.openModelDialog(row)
        let dialog = StructuredDialogView(state: state, spec: spec)
        for language in [StudioLanguage.vi, .en] {
            state.language = language
            XCTAssertEqual(spec.fields.prefix(3).map { dialog.fieldValue($0) }, ["Hủy · 2", "164 MiB", "Tải xuống"])
            XCTAssertEqual(state.selectedModelRow, row)
        }
        state.openModelDialog(["modelId": "QA-other", "version": "1"])
        let other = StructuredDialogView(state: state, spec: spec)
        XCTAssertEqual(spec.fields.prefix(3).map { other.fieldValue($0) }, ["QA-other · 1", "Not available", "Unverified"])
    }

    func testVersionedBackendAgreesWithSearchAndDialog() throws {
        let previous = StudioRenderEnvironment.isSnapshotMode
        defer { StudioRenderEnvironment.isSnapshotMode = previous }
        StudioRenderEnvironment.isSnapshotMode = false
        let state = StudioUIState()
        let view = SettingsWorkspaceView(state: state, activeTab: .models)
        let spec = try XCTUnwrap(DialogFixtures.structuredByID[.a39_model_download])
        let other = ["modelId": "QA", "version": "2", "backend": "second", "state": "verified"]
        for language in [StudioLanguage.vi, .en] {
            state.language = language
            let unknown = language == .en ? "Unverified" : "Chưa xác minh"
            for (direct, document, expected) in [
                (" first ", #"{"backend":"other"}"#, "first"),
                ("  ", #"{"backend":"document"}"#, "document"),
                ("", "{}", unknown), ("", "{", unknown), ("", #"{"backend":32}"#, unknown)
            ] {
                let row = ["modelId": "QA", "version": "1", "state": "notInstalled", "backend": direct, "document": document]
                state.liveModelsList = [row, other]
                state.openModelDialog(row)
                let dialog = StructuredDialogView(state: state, spec: spec)
                XCTAssertEqual(dialog.fieldValue(DialogFieldItem("Thiết bị", "")), expected)
                XCTAssertEqual(view.models(matching: expected, filter: "Chưa cài"), [row])
                XCTAssertEqual(view.models(matching: "second", filter: "Sẵn sàng"), [other])
                XCTAssertEqual(state.liveModelsList, [row, other])
                state.activeDialog = nil
            }
        }
        let raw = #"{"models":[{"id":"a","backendCandidate":"mlx","release":{"version":"1"}},{"id":"b","backendCandidate":"cpu","release":3}]}"#
        let entries = try JSONDecoder().decode(ModelRegistryFile.self, from: Data(raw.utf8)).models
        XCTAssertEqual(entries[0].backendCandidate(for: "1"), "mlx")
        XCTAssertNil(entries[0].backendCandidate(for: "2"))
        XCTAssertNil(entries[1].backendCandidate(for: "1"))
    }

    func testEmptyLibraryDistinguishesFilterAndRefreshFailure() {
        let previous = StudioRenderEnvironment.isSnapshotMode
        defer { StudioRenderEnvironment.isSnapshotMode = previous }
        StudioRenderEnvironment.isSnapshotMode = false
        let state = StudioUIState()
        let view = SettingsWorkspaceView(state: state, activeTab: .models)
        for language in [StudioLanguage.vi, .en, .vi] {
            state.language = language
            let vi = language == .vi
            state.liveModelsList = []
            XCTAssertEqual(view.emptyModelMessage, vi ? "Danh sách model đang trống." : "The model list is empty.")
            state.modelListRefreshFailed = true
            XCTAssertEqual(view.emptyModelMessage, vi ? "Không thể cập nhật danh sách model." : "Could not refresh the model list.")
            state.modelListRefreshFailed = false
            state.liveModelsList = [["modelId": "QA", "version": "1"]]
            XCTAssertEqual(view.emptyModelMessage, vi ? "Không tìm thấy model phù hợp bộ lọc." : "No models match the filter.")
        }
    }

    func testModelTransferMessagesPreservePrimaryOutcome() {
        let previous = StudioRenderEnvironment.isSnapshotMode
        defer { StudioRenderEnvironment.isSnapshotMode = previous }
        StudioRenderEnvironment.isSnapshotMode = false
        for language in [StudioLanguage.vi, .en] {
            let en = language == .en
            let warning = en ? "Could not refresh the model list." : "Không thể cập nhật danh sách model."
            let checked = en ? "No additional models were installed." : "Không cài thêm model nào."
            let inactive = en ? "No model download is in progress." : "Không có lượt tải model nào đang diễn ra."
            let checkError = en ? "Could not check recommended models." : "Không thể kiểm tra bộ model khuyến nghị."
            let pauseError = en ? "Could not pause the model download." : "Không thể tạm dừng tải model."
            for refreshed in [true, false] {
                let suffix = refreshed ? "" : " " + warning
                func message(_ action: StudioStrings.ModelTransferAction, _ ok: Bool, _ key: String? = nil) -> String? {
                    StudioStrings.modelTransferMessage(action, succeeded: ok, errorKey: key, refreshed: refreshed, language: language)
                }
                XCTAssertEqual(message(.checkRecommended, true), checked + suffix)
                XCTAssertEqual(message(.pause, true), refreshed ? nil : warning)
                XCTAssertEqual(message(.pause, false, "model.noActiveTransfer"), inactive + suffix)
                for key in [nil, "model.unknown"] as [String?] {
                    XCTAssertEqual(message(.checkRecommended, false, key), checkError + suffix)
                    XCTAssertEqual(message(.pause, false, key), pauseError + suffix)
                }
            }
        }
    }

    func testModelActionMessagesSeparateRefreshFromMutation() {
        let previous = StudioRenderEnvironment.isSnapshotMode
        defer { StudioRenderEnvironment.isSnapshotMode = previous }
        StudioRenderEnvironment.isSnapshotMode = false
        for language in [StudioLanguage.vi, .en] {
            for removing in [true, false] {
                for refreshed in [true, false] {
                    for error in [nil, "model.inUse", "model.confirmationRequired", "confirmation.required", "model.releaseNotVerified", "unknown.key"] as [String?] {
                        let text = StudioStrings.modelActionMessage(removing: removing, modelID: "QA", version: "2",
                            succeeded: error == nil, errorKey: error, refreshed: refreshed, language: language)
                        let warning = language == .en ? "Could not refresh the model list." : "Không thể cập nhật danh sách model."
                        XCTAssertEqual(text.hasSuffix(warning), !refreshed)
                        if let error {
                            XCTAssertFalse(text.contains(error))
                            if error == "model.inUse" { XCTAssertTrue(text.contains(language == .en ? "A job" : "tác vụ")) }
                            if error == "unknown.key" { XCTAssertTrue(text.hasPrefix(language == .en ? "Could not" : "Không thể")) }
                        } else {
                            let action = language == .en ? (removing ? "Removed" : "Installed") : (removing ? "Đã gỡ" : "Đã cài đặt")
                            XCTAssertTrue(text.hasPrefix(action + " model QA 2."))
                        }
                    }
                }
            }
        }
    }

    func testExactVersionConfirmation() throws {
        let previous = StudioRenderEnvironment.isSnapshotMode
        defer { StudioRenderEnvironment.isSnapshotMode = previous }
        StudioRenderEnvironment.isSnapshotMode = false
        let state = StudioUIState()
        let first = ["modelId":"QA", "version":"1", "state":"verified", "sha256":"a", "document":"{}"]
        let second = ["modelId":"QA", "version":"2", "state":"verified", "sha256":"b", "document":#"{"size":"2 MiB","backend":"QA-2"}"#]
        state.liveModelsList = [first, second]
        state.openModelDialog(second, remove: true)
        let spec = try XCTUnwrap(DialogFixtures.structuredByID[.a45_model_remove])
        let dialog = StructuredDialogView(state: state, spec: spec)
        XCTAssertEqual(dialog.fieldValue(DialogFieldItem("Phiên bản", "")), "2")
        XCTAssertEqual(dialog.fieldValue(DialogFieldItem("Dung lượng giải phóng", "")), "2 MiB")
        XCTAssertEqual(dialog.fieldValue(DialogFieldItem("Backend", "")), "QA-2")
        XCTAssertTrue(dialog.fieldValue(DialogFieldItem("Model", "")).contains("2"))
        var calls: [(String, [String: String])] = []
        state.liveCommandHandler = { calls.append(($0, $1)) }
        state.language = .en
        state.liveModelsList.reverse()
        dialog.confirmModel()
        dialog.confirmModel()
        XCTAssertEqual(calls.map { $0.0 }, ["model.remove"])
        XCTAssertEqual(calls.first?.1, ["modelId": "QA", "version": "2"])
        XCTAssertNil(state.selectedModelRow)
        let download = try XCTUnwrap(DialogFixtures.structuredByID[.a39_model_download])
        state.openModelDialog(second)
        let stale = StructuredDialogView(state: state, spec: download)
        state.liveModelsList[0]["sha256"] = "changed"
        stale.confirmModel()
        XCTAssertEqual(calls.count, 1)
        state.openModelDialog(state.liveModelsList[0])
        StructuredDialogView(state: state, spec: download).confirmModel()
        XCTAssertEqual(calls.last?.0, "model.install")
        XCTAssertEqual(calls.last?.1, ["modelId": "QA", "version": "2"])
        state.openModelDialog(first)
        state.activeDialog = nil
        XCTAssertNil(state.selectedModelRow)
        state.openModelDialog()
        StructuredDialogView(state: state, spec: download).confirmModel()
        XCTAssertEqual(calls.last?.0, "model.installRecommended")
        XCTAssertEqual(calls.count, 3)
    }

    func testInvalidSingleDownloadCannotBecomePackOrReplaceNewSelection() throws {
        let previous = StudioRenderEnvironment.isSnapshotMode
        defer { StudioRenderEnvironment.isSnapshotMode = previous }
        StudioRenderEnvironment.isSnapshotMode = false
        let state = StudioUIState()
        let spec = try XCTUnwrap(DialogFixtures.structuredByID[.a39_model_download])
        for row in [["modelId": "QA"], ["modelId": "QA", "version": " "], ["version": "2"]] {
            state.liveModelsList = [row]
            state.openModelDialog(row)
            let dialog = StructuredDialogView(state: state, spec: spec)
            dialog.confirmModel()
            XCTAssertNil(state.lastDispatchedCommand)
            state.openModelDialog()
            dialog.confirmModel()
            XCTAssertEqual(state.activeDialog, spec.id)
            XCTAssertNil(state.lastDispatchedCommand)
        }
    }

    func testD25ConfirmationDisplaysSelectedModelAndNeverFixtureFallback() throws {
        let previous = StudioRenderEnvironment.isSnapshotMode
        StudioRenderEnvironment.isSnapshotMode = false
        defer { StudioRenderEnvironment.isSnapshotMode = previous }
        let state = StudioUIState()
        state.liveModelsList = [["modelId": "first", "name": "First Model"], ["modelId": "chosen", "name": "Chosen Model", "sizeBytes": "123"]]
        state.openModelDialog(state.liveModelsList[1], remove: true)
        let spec = try XCTUnwrap(DialogFixtures.structuredByID[.a45_model_remove])
        let view = StructuredDialogView(state: state, spec: spec)
        XCTAssertEqual(view.fieldValue(DialogFieldItem("Model", "Wrong Fixture")), "Chosen Model")
        XCTAssertEqual(view.fieldValue(DialogFieldItem("Dung lượng giải phóng", "667 MiB")), "123")
        state.activeDialog = nil
        let missing = StructuredDialogView(state: state, spec: spec)
        XCTAssertEqual(missing.fieldValue(DialogFieldItem("Model", "Wrong Fixture")), "Chưa chọn model")
    }

    func testD28DeleteDialogDisplaysReviewedProjectInsteadOfFixture() throws {
        let previous = StudioRenderEnvironment.isSnapshotMode
        StudioRenderEnvironment.isSnapshotMode = false
        defer { StudioRenderEnvironment.isSnapshotMode = previous }
        let state = StudioUIState()
        state.liveProjectId = "A"
        state.selectedProjectName = "Actual Project"
        let spec = try XCTUnwrap(DialogFixtures.structuredByID[.a55_delete_project])
        let dialog = StructuredDialogView(state: state, spec: spec)
        state.selectedProjectName = "Another Project"
        XCTAssertEqual(dialog.fieldValue(DialogFieldItem("Dự án", "Summer Night")), "Actual Project")
    }

    func testReg02RecommendedPackDownloadAndJsonDocumentMetadata() throws {
        let previous = StudioRenderEnvironment.isSnapshotMode
        StudioRenderEnvironment.isSnapshotMode = false
        defer { StudioRenderEnvironment.isSnapshotMode = previous }

        let state = StudioUIState()
        state.liveModelsList = [[
            "modelId": "htdemucs-mlx",
            "version": "4.0.0",
            "document": #"{"sizeMB":164,"backend":"mlx"}"#
        ]]
        let spec = try XCTUnwrap(DialogFixtures.structuredByID[.a39_model_download])

        // Recommended pack (liveSelectedModelID == nil) must NOT show "Chưa chọn model"
        state.openModelDialog()
        let packDialog = StructuredDialogView(state: state, spec: spec)
        XCTAssertTrue(packDialog.fieldValue(DialogFieldItem("Model", "HTDemucs MLX")).contains("khuyến nghị"))
        XCTAssertNotEqual(packDialog.fieldValue(DialogFieldItem("Dung lượng trọng số", "160 MiB")), "Chưa có số liệu")

        // Selected model parses JSON document sizeMB + backend for "Dung lượng trọng số" & "Thiết bị"
        state.openModelDialog(state.liveModelsList[0])
        let singleDialog = StructuredDialogView(state: state, spec: spec)
        XCTAssertEqual(singleDialog.fieldValue(DialogFieldItem("Dung lượng trọng số", "160 MiB")), "164 MiB")
        XCTAssertEqual(singleDialog.fieldValue(DialogFieldItem("Thiết bị", "Apple M1")), "mlx")
    }

    func testBug28LocalizationAndErrorKeys() {
        XCTAssertEqual(StudioStrings.t("Tạm dừng tất cả", language: .en), "Pause All")
        XCTAssertEqual(StudioStrings.t("Tiếp tục tất cả", language: .en), "Resume All")
        XCTAssertEqual(StudioStrings.t("Hoàn tác", language: .en), "Undo")
        XCTAssertNotEqual(StudioStrings.localizeError("project.staleRevision", language: .vi), "project.staleRevision")
        XCTAssertNotEqual(StudioStrings.localizeError("project.staleRevision", language: .en), "project.staleRevision")
    }
}
