import XCTest
@testable import StudioScreens
import StudioFixtures
import StudioDesignSystem

@MainActor
final class RenderAndLocaleTests: XCTestCase {
    func testPairStatusAndRoleLabelsTranslateWithoutChangingDraft() {
        let original = StudioRenderEnvironment.isSnapshotMode
        defer { StudioRenderEnvironment.isSnapshotMode = original }
        StudioRenderEnvironment.isSnapshotMode = false
        let state = StudioUIState()
        state.liveRoleDraft = ["lead": "harmony"]
        for language in [StudioLanguage.vi, .en] {
            state.language = language
            XCTAssertEqual(state.roleTitle("lead_vocal"), language == .vi ? "Giọng chính" : "Lead vocal")
            for status in ["pending", "measuring", "verificationPending", "verifying", "verificationFailed", "ready", "unavailable"] {
                state.liveLoudnessStatus = status
                XCTAssertFalse(state.loudnessStatusText.isEmpty)
                if language == .en { XCTAssertFalse(state.loudnessStatusText.contains("độ to")) }
            }
            state.isLoudnessMatched = false
            XCTAssertEqual(state.loudnessStatusText, language == .vi ? "Đã tắt cân độ to" : "Loudness matching off")
            state.isLoudnessMatched = true
            XCTAssertEqual(state.liveRoleDraft, ["lead": "harmony"])
        }
        for text in ["Xác nhận vai trò track", "Dùng trung tính", "Đang lưu…",
                     "Dự án hoặc vai trò đã thay đổi. Các lựa chọn còn hợp lệ được giữ lại; hãy kiểm tra và xác nhận lại.",
                     "Đã lưu vai trò, nhưng chưa tải lại dự án. Hãy tải lại.",
                     "Đã lưu vai trò. Ý đồ xử lý đã thay đổi; hãy đóng hộp thoại và thực hiện lại thao tác.",
                     "Không thể lưu vai trò. Các lựa chọn chưa lưu được giữ lại.",
                     "Chưa tải lại được vai trò. Các lựa chọn chưa lưu được giữ lại; hãy tải lại."] {
            XCTAssertNotEqual(StudioStrings.t(text, language: .en), text)
        }
    }

    func testMissingModelActionReusesDialogAndPreservesWorkingContext() {
        let original = StudioRenderEnvironment.isSnapshotMode
        defer { StudioRenderEnvironment.isSnapshotMode = original }
        StudioRenderEnvironment.isSnapshotMode = false
        let state = StudioUIState()
        state.liveProjectId = "A"; state.liveProjectRevision = 7; state.liveSelectedVersionID = "version-A"
        state.liveTracks = [.init(id: "track-A", assetId: "asset-A", name: "A", path: "/qa/A.wav")]
        state.liveRoutingDestinations = ["track-A": "group-A"]
        state.liveTask = "separate_only"; state.currentRoute = .overview(.a03_multitrack)
        let route = state.currentRoute
        var commands: [(String, [String: String])] = []
        state.liveCommandHandler = { commands.append(($0, $1)) }
        let view = OverviewWorkspaceView(state: state, variant: .a03_multitrack)
        for language in [StudioLanguage.vi, .en, .vi] {
            state.language = language
            XCTAssertEqual(view.primaryActionTitle, language == .en ? "Download model" : "Tải model")
            view.performPrimaryAction()
            XCTAssertEqual(state.activeDialog, .a39_model_download)
            XCTAssertTrue(commands.isEmpty)
            state.activeDialog = nil
            XCTAssertEqual(state.currentRoute, route)
            XCTAssertEqual(state.liveProjectId, "A"); XCTAssertEqual(state.liveProjectRevision, 7)
            XCTAssertEqual(state.liveSelectedVersionID, "version-A")
            XCTAssertEqual(state.liveRoutingDestinations, ["track-A": "group-A"])
            XCTAssertEqual(state.liveTask, "separate_only")
        }
        state.liveHasSeparationModel = true
        view.performPrimaryAction()
        XCTAssertEqual(commands.last?.0, "processing.start")
        XCTAssertEqual(commands.last?.1, ["profile": "balanced"])
        state.liveHasSeparationModel = false; state.liveTask = "mix_only"
        view.performPrimaryAction()
        XCTAssertEqual(commands.count, 2)
        state.liveTask = "separate_only"; state.liveActiveJobID = "running"
        view.performPrimaryAction()
        XCTAssertEqual(state.activeDialog, .a46_cancel_job); XCTAssertEqual(commands.count, 2)
        StudioRenderEnvironment.isSnapshotMode = true
        let snapshot = OverviewWorkspaceView(state: state, variant: .a05_missing_model)
        XCTAssertEqual(snapshot.primaryActionTitle, "Chờ lựa chọn model / DSP")
        snapshot.performPrimaryAction()
        XCTAssertEqual(state.currentRoute, .results(stale: false))
    }

    func testDetailLabelsTranslateWithoutChangingFixtureOrRoutingAction() throws {
        let original = StudioRenderEnvironment.isSnapshotMode
        defer { StudioRenderEnvironment.isSnapshotMode = original }
        StudioRenderEnvironment.isSnapshotMode = false
        let state = StudioUIState()
        for spec in StateAndDetailFixtures.detailPages.values {
            let view = DetailPageView(state: state, spec: spec)
            state.language = .en
            XCTAssertNotEqual(view.primaryActionTitle, spec.primaryAction)
            XCTAssertEqual(view.secondaryActionTitle == nil, spec.secondaryAction == nil)
            if let secondary = spec.secondaryAction { XCTAssertNotEqual(view.secondaryActionTitle, secondary) }
            state.language = .vi
            XCTAssertEqual(view.primaryActionTitle, spec.id == .a129_routing_editor ? "Lưu Routing" : spec.primaryAction)
            XCTAssertEqual(view.secondaryActionTitle, spec.secondaryAction)
        }
        let routing = try XCTUnwrap(StateAndDetailFixtures.detailPages[.a129_routing_editor])
        XCTAssertEqual(routing.primaryAction, "Thêm kết nối")
        StudioRenderEnvironment.isSnapshotMode = true; state.language = .en
        XCTAssertEqual(DetailPageView(state: state, spec: routing).primaryActionTitle, "Thêm kết nối")
    }

    func testResidualLabelsAndKnownErrorsHaveTranslations() {
        let original = StudioRenderEnvironment.isSnapshotMode
        defer { StudioRenderEnvironment.isSnapshotMode = original }
        StudioRenderEnvironment.isSnapshotMode = false
        let labels = [
            "Plugin không còn trong danh sách.", "Không có thao tác để hoàn tác", "Không có thao tác để làm lại",
            "Chưa chọn vùng thời gian", "Dự án chưa có tuyến âm thanh.", "Đánh dấu đã đọc", "Quay lại Model AI",
            "Lưu thông số", "Lưu Routing", "Kiểm tra routing", "Sao lưu ngay", "Lưu cấu hình mới", "Nhập cấu hình",
            "Xử lý theo kế hoạch", "Quay lại kết quả", "Đóng hướng dẫn", "Áp dụng ngôn ngữ",
            "Đã hoàn tất phân tích âm thanh.", "Đã nhập %@ tệp.", "Lỗi:", "Chọn thư mục xuất stem"
        ]
        for label in labels {
            XCTAssertEqual(StudioStrings.t(label, language: .vi), label)
            XCTAssertNotEqual(StudioStrings.t(label, language: .en), label, label)
        }
        for key in ["analysis.projectRequired", "analysis.sourceMissing", "analysis.noTracks", "analysis.sourceChanged", "analysis.alreadyRunning", "analysis.cancelled", "asset.import.failed", "plugin.scanFailed", "diagnostics.exportFailed"] {
            for language in [StudioLanguage.vi, .en] {
                XCTAssertNotEqual(StudioStrings.localizeError(key, language: language), key)
            }
        }
        StudioRenderEnvironment.isSnapshotMode = true
        for label in labels { XCTAssertEqual(StudioStrings.t(label, language: .en), label) }
    }

    func testManualFeedbackIsScopedToCommandAndStatus() {
        let state = StudioUIState()
        let first = state.beginManualNotice()
        let second = state.beginManualNotice()
        XCTAssertNotEqual(first, state.noticeRevision)
        XCTAssertEqual(second, state.noticeRevision)
        state.toastMessage = "new"
        state.toastMessage = nil
        XCTAssertNotEqual(second, state.noticeRevision)
        let manual = "offline_manual_required"
        XCTAssertNil(StudioStrings.manualNotice(command: "runtime.check", status: manual, language: .vi))
        XCTAssertNil(StudioStrings.manualNotice(command: "runtime.install", status: "ok", language: .en))
        XCTAssertNil(StudioStrings.manualNotice(command: "appUpdate.check", status: nil, language: .vi))
        for language in [StudioLanguage.vi, .en] {
            let update = StudioStrings.manualNotice(command: "appUpdate.check", status: manual, language: language)
            let install = StudioStrings.manualNotice(command: "runtime.install", status: manual, language: language)
            XCTAssertTrue(update?.contains(language == .vi ? "bản cập nhật" : "app updates") == true)
            XCTAssertTrue(install?.contains(language == .vi ? "cài đặt" : "install") == true)
        }
    }

    func testLiveLabelsPreserveQueueTargets() {
        let original = StudioRenderEnvironment.isSnapshotMode
        defer { StudioRenderEnvironment.isSnapshotMode = original }
        StudioRenderEnvironment.isSnapshotMode = false
        let state = StudioUIState()
        var commands: [String] = []
        state.liveCommandHandler = { name, payload in
            commands.append(name)
            XCTAssertEqual(payload["jobId"], "id")
            if name == "queue.openResult" {
                XCTAssertEqual(payload["versionId"], "version")
                XCTAssertEqual(payload["projectId"], "project")
            }
        }
        for language in [StudioLanguage.vi, .en, .vi] {
            state.language = language
            let vi = language == .vi
            XCTAssertEqual(StudioStrings.analysisIssue("resonance", language: language), vi ? "Cộng hưởng" : "Resonance")
            XCTAssertEqual(StudioStrings.analysisIssue("space_tonal", language: language), vi ? "Dư năng lượng ở dải trung trầm" : "Excess low-mid energy")
            XCTAssertEqual(state.t("Mở kết quả"), vi ? "Mở kết quả" : "Open results")
            XCTAssertEqual(StudioStrings.jobStatus("partial", language: language), vi ? "Hoàn thành một phần" : "Partially completed")
            XCTAssertEqual(StudioStrings.jobStatus("running", language: language), vi ? "Đang xử lý" : "Processing")
            XCTAssertEqual(StudioStrings.jobStatus("unknown", language: language), "unknown")
            commands.removeAll()
            for code in ["partial", "partial", "running", "paused", "pause_requested", "cancel_requested"] {
                let job = QueueJobItem(id: "id", title: "running", subtitle: code, actionTitle: "",
                    reorderDisabled: true, kind: code.hasSuffix("_requested") ? .plugin : .audio,
                    runtimeState: code, projectID: "project", versionID: commands.isEmpty ? "version" : nil)
                state.performQueueJobAction(job)
            }
            XCTAssertEqual(commands, ["queue.openResult", "processing.retry", "processing.pause", "processing.resume", "plugin.ui.jobCancel"])
        }
    }

    func testSettingsDisplayTranslationsKeepOriginalValues() {
        let snapshot = StudioRenderEnvironment.isSnapshotMode
        defer { StudioRenderEnvironment.isSnapshotMode = snapshot }
        StudioRenderEnvironment.isSnapshotMode = false
        for (original, translated) in [("Thông minh", "Smart"), ("Nghe A/B", "Compare A/B"), ("Phát", "Play"), ("Tiếp tục xuất", "Continue Export"), ("Đã xuất: ", "Exported: ")] {
            XCTAssertEqual(StudioStrings.t(original, language: .en), translated)
            XCTAssertEqual(StudioStrings.t(original, language: .vi), original)
        }
        let labels = SettingsFixtures.tabDescriptions.values.map { $0 }
            + SettingsFixtures.rowsByTab.values.flatMap { $0.map(\.label) }
            + SettingsFixtures.settingChoices.values.flatMap { $0.map { $0.0 } }
            + ["Thu gọn thanh bên", "Nguồn âm thanh", "Xem phím tắt", "Đã lưu thiết lập."]
        for label in labels {
            XCTAssertEqual(StudioStrings.t(label, language: .vi), label)
            XCTAssertTrue(StudioStrings.t(label, language: .en).unicodeScalars.allSatisfy { $0.isASCII || "·…−".unicodeScalars.contains($0) }, label)
        }
        XCTAssertEqual(SettingsFixtures.settingChoices["Chế độ mặc định"]?.first { $0.0 == "Thông minh" }?.1, "\"smart\"")
    }

    func testModelSearchUsesVisibleStatusWithoutChangingFiltersOrRecords() {
        let snapshot = StudioRenderEnvironment.isSnapshotMode
        defer { StudioRenderEnvironment.isSnapshotMode = snapshot }
        StudioRenderEnvironment.isSnapshotMode = false
        let state = StudioUIState()
        let view = SettingsWorkspaceView(state: state, activeTab: .models)
        let all = "Tất cả model"
        XCTAssertTrue(view.models(matching: "", filter: all).isEmpty)
        for (code, vi, en) in [
            ("ready", "Sẵn sàng", "Ready"), ("verified", "Sẵn sàng", "Ready"),
            ("notInstalled", "Chưa cài", "Not installed"), ("downloading", "Đang tải", "Downloading"),
            ("corrupted", "Lỗi xác minh", "Verification failed"), ("unverified", "Chưa xác minh", "Unverified"),
            ("experimental", "Thử nghiệm", "Experimental")
        ] {
            let row = ["modelId": "QA-001", "version": "1", "state": code]
            state.liveModelsList = [row]
            state.language = .vi
            XCTAssertEqual(view.models(matching: vi, filter: all), [row])
            state.language = .en
            XCTAssertEqual(view.models(matching: "  " + en.uppercased() + " ", filter: all), [row], code)
            XCTAssertEqual(view.models(matching: vi, filter: all), [row])
            XCTAssertEqual(state.liveModelsList, [row])
        }
        let first = ["modelId": "QA-001", "version": "v1", "state": "notInstalled"]
        let second = ["modelId": "QA-001", "version": "v2", "state": "notInstalled", "backend": "mlx", "size": "164 MiB"]
        let third = ["modelId": "QA-002", "version": "v1", "state": "downloading"]
        let rows = [first, second, third]
        state.liveModelsList = rows
        for query in ["v2", "MLX", "164 mib"] {
            XCTAssertEqual(view.models(matching: query, filter: all), [second])
        }
        for query in ["QA-001", "chua cai", "Not installed"] {
            XCTAssertEqual(view.models(matching: query, filter: "Chưa cài"), [first, second])
        }
        XCTAssertEqual(view.models(matching: "  ", filter: "Chưa cài"), rows)
        XCTAssertEqual(view.models(matching: "Downloading", filter: "Chưa cài"), [third])
        XCTAssertTrue(view.models(matching: "QA-001", filter: "Sẵn sàng").isEmpty)
        XCTAssertTrue(view.models(matching: "absent", filter: all).isEmpty)
        state.liveModelsList[0]["state"] = "corrupted"
        XCTAssertEqual(view.models(matching: "Not installed", filter: all), [second])
        XCTAssertEqual(view.models(matching: "Verification failed", filter: "Chưa xác minh"), [state.liveModelsList[0]])
        XCTAssertNil(state.lastDispatchedCommand)
    }

    func testPerformanceAndPluginLabelsPreserveCommands() throws {
        let snapshot = StudioRenderEnvironment.isSnapshotMode
        defer { StudioRenderEnvironment.isSnapshotMode = snapshot }
        StudioRenderEnvironment.isSnapshotMode = false
        let state = StudioUIState()
        state.language = .en
        XCTAssertEqual(state.t("Bảo vệ tài nguyên luôn hoạt động"), "Resource protection is always on")
        XCTAssertEqual(state.t("Tự giảm tải theo áp lực bộ nhớ và nhiệt độ; không tự giảm chất lượng đầu ra."),
                       "Processing load adjusts automatically to memory pressure and temperature. Output quality is preserved.")
        XCTAssertEqual(state.t("Tạm dừng"), "Pause")
        let view = PluginLibraryView(state: state)
        state.selectedPluginIDs = ["qa", "other"]
        var commands: [(String, [String: String])] = []
        state.liveCommandHandler = { commands.append(($0, $1)) }
        let cases: [(PluginRowStatus, String, String, String)] = [
            (.unscanned, "Unscanned", "Scan", "scan"), (.queued, "Queued", "Cancel", "jobCancel"),
            (.scanning, "Scanning", "Stop", "jobCancel"), (.ready, "Ready", "Details", "detail"),
            (.scanning, "Scanning", "Stop", "jobCancel"), (.paused, "Paused", "Resume", "jobResume"),
            (.scanning, "Scanning", "Stop", "jobCancel"), (.failed, "Failed", "Retry", "scan"),
            (.partial, "Partial", "Details", "detail"), (.manualOnly, "Manual Only", "Details", "detail")
        ]
        for (status, label, action, command) in cases {
            commands.removeAll()
            state.language = .vi
            XCTAssertEqual(view.rowLabels(for: status).status, status.rawValue)
            XCTAssertEqual(view.rowLabels(for: status).action, status.actionLabel)
            state.language = .en
            XCTAssertEqual(view.rowLabels(for: status).status, label)
            XCTAssertEqual(view.rowLabels(for: status).action, action)
            XCTAssertTrue(commands.isEmpty)
            XCTAssertEqual(state.selectedPluginIDs, ["qa", "other"])
            view.handleRowAction(PluginRowItem(id: "qa", name: "Test", vendor: "QA", category: "FX", format: "VST3", status: status))
            XCTAssertEqual(commands.count, 1)
            let sent = try XCTUnwrap(commands.first)
            XCTAssertEqual(sent.0, "plugin.ui." + command)
            XCTAssertEqual(sent.1, ["installationId": "qa"])
        }
    }

    func testBatchTitleUsesSelectedCountWithoutDispatch() {
        let previous = StudioRenderEnvironment.isSnapshotMode
        defer { StudioRenderEnvironment.isSnapshotMode = previous }
        StudioRenderEnvironment.isSnapshotMode = false
        let state = StudioUIState()
        let view = PluginLibraryView(state: state)
        state.pluginSearchQuery = "QA"
        state.pluginFilter = .ready
        for count in [0, 1, 2, 10, 100, 0] {
            let ids = Set((0..<count).map { "qa-\($0)" })
            state.selectedPluginIDs = ids
            state.language = .vi
            XCTAssertEqual(view.batchScanTitle, count == 0 ? "Quét hàng loạt" : "Quét \(count) plugin")
            state.language = .en
            XCTAssertEqual(view.batchScanTitle, count == 0 ? "Batch Scan" : count == 1 ? "Scan 1 plugin" : "Scan \(count) plugins")
            XCTAssertEqual(state.selectedPluginIDs, ids)
            XCTAssertEqual(state.pluginFilter, .ready)
            XCTAssertEqual(state.pluginSearchQuery, "QA")
            XCTAssertNil(state.lastDispatchedCommand)
        }
    }

    func testHydrationPreservesSelectedVersionStatus() throws {
        let state = StudioUIState()
        state.liveProjectId = "A"
        state.liveSelectedVersionID = "v"
        for (document, revision, stale) in [
            (#"{"currentVersionId":"v","renderStale":false}"#, 7, false),
            (#"{"currentVersionId":"v","renderStale":true}"#, 6, true),
            (#"{"currentVersionId":"other","renderStale":false}"#, 6, true),
            ("{}", 6, false), ("{}", 7, true)
        ] {
            let graph: [String: [[String: Any]]] = [
                "projects": [["id":"A","revision":revision,"document":document]],
                "render_versions": [["id":"v","project_id":"A","document":#"{"version":{"projectRevision":6}}"#]]
            ]
            let data = try JSONSerialization.data(withJSONObject: graph)
            state.currentRoute = .results(stale: !stale)
            try state.hydrateLiveProject(id:"A", name:"A", graphJSON:String(decoding:data,as:UTF8.self), resetPresentation:false)
            XCTAssertEqual(state.liveRenderStale, stale, document)
            guard case .results(let actual) = state.currentRoute else { return XCTFail("lost results") }
            XCTAssertEqual(actual, stale, document)
        }
    }
}
