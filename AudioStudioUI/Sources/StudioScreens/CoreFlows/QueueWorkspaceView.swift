import SwiftUI
import StudioDesignSystem
import StudioFixtures

public struct QueueWorkspaceView: View {
    @Environment(\.studioLanguage) private var lang
    public var state: StudioUIState
    public var sidebarWidth: CGFloat

    public init(state: StudioUIState, sidebarWidth: CGFloat = StudioMetrics.sidebarWidth) {
        self.state = state
        self.sidebarWidth = sidebarWidth
    }

    private var displayedJobs: [QueueJobItem] {
        if StudioRenderEnvironment.isSnapshotMode {
            return Array(state.queueJobs.prefix(5))
        }
        return state.queueJobs.filter { job in
            switch state.queueFilter {
            case .all: true
            case .audio: job.kind == .audio
            case .plugin: job.kind == .plugin
            }
        }
    }

    func rowLabels(_ job: QueueJobItem) -> (title: String, subtitle: String) {
        guard !StudioRenderEnvironment.isSnapshotMode, job.runtimeState != nil else {
            return (job.title, job.subtitle)
        }
        if job.kind == .audio {
            return (job.title, StudioStrings.jobStatus(job.subtitle, language: state.language))
        }
        // QueueManager supplies a label followed by the original plugin name or format.
        func translateLabel(_ value: String) -> String {
            guard let separator = value.range(of: " · ") else { return value }
            return state.t(String(value[..<separator.lowerBound])) + value[separator.lowerBound...]
        }
        return (translateLabel(job.title), translateLabel(StudioStrings.jobStatus(job.subtitle, language: state.language)))
    }

    public var body: some View {
        StudioShellView(
            title: "Hàng đợi xử lý",
            subtitle: "Một tác vụ nặng tại một thời điểm",
            headerMode: .standalone,
            sidebarWidth: sidebarWidth,
            sidebarSelection: .queue,
            unreadNotifications: state.unreadNotifications,
            onSelectSidebar: { state.selectSidebar($0) },
            onToggleSidebar: { state.isSidebarCollapsed.toggle() },
            onOpenNotifications: { state.currentRoute = .tableOrDetail(.a124_notification_center) }
        ) {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text(StudioStrings.t("Hàng đợi", language: lang))
                        .studioFont(17, weight: .semibold)
                        .foregroundStyle(StudioColors.ink)
                    if !StudioRenderEnvironment.isSnapshotMode {
                        StudioPillTabs(
                            labels: QueueFilterKind.allCases.map { StudioStrings.t($0.rawValue, language: lang) },
                            active: StudioStrings.t(state.queueFilter.rawValue, language: lang)
                        ) { chosen in
                            if let f = QueueFilterKind.allCases.first(where: { StudioStrings.t($0.rawValue, language: lang) == chosen || $0.rawValue == chosen }) {
                                state.queueFilter = f
                            }
                        }
                        .padding(.leading, 12)
                    }
                    Spacer()
                    let pauseLabel = (!StudioRenderEnvironment.isSnapshotMode && (state.liveQueuePaused || state.liveQueueNeedsReview))
                        ? StudioStrings.t("Tiếp tục tất cả", language: lang)
                        : StudioStrings.t("Tạm dừng tất cả", language: lang)
                    StudioButton(pauseLabel, kind: .secondary, width: 178, height: 36) {
                        if !StudioRenderEnvironment.isSnapshotMode && (state.liveQueuePaused || state.liveQueueNeedsReview) {
                            state.liveQueuePaused = false
                            state.dispatchAction("queue.resume")
                            if case .paused = state.pluginBatchStatus {
                                state.dispatchPluginUIAction("plugin.ui.batchResume")
                            }
                        } else {
                            state.liveQueuePaused = true
                            state.dispatchAction("queue.pauseAll")
                            if !StudioRenderEnvironment.isSnapshotMode && state.pluginBatchStatus != .idle {
                                state.dispatchPluginUIAction("plugin.ui.batchPause")
                            }
                        }
                    }
                    StudioButton(StudioStrings.t("Thêm dự án", language: lang), kind: .primary, icon: .plus, width: 202, height: 36) {
                        state.activeDialog = .a61_batch_add
                    }
                }

                if !StudioRenderEnvironment.isSnapshotMode && displayedJobs.isEmpty {
                    Text(state.t("Chưa có tác vụ trong hàng đợi.")).foregroundStyle(StudioColors.muted)
                }
                if !StudioRenderEnvironment.isSnapshotMode && state.liveQueueNeedsReview {
                    Text(state.t("Tác vụ đang được giữ an toàn. Tiếp tục sẽ chạy lại từ đầu bằng DSP hiện tại.")).foregroundStyle(StudioColors.muted)
                }
                VStack(spacing: 0) {
                    ForEach(displayedJobs) { job in
                        let labels = rowLabels(job)
                        Rectangle().fill(StudioColors.line).frame(height: 1)
                        VStack(alignment: .leading, spacing: 12) {
                            HStack {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(labels.title)
                                        .studioFont(15, weight: .semibold)
                                        .foregroundStyle(StudioColors.ink)
                                    Text(labels.subtitle)
                                        .studioFont(12)
                                        .foregroundStyle(StudioColors.muted)
                                }
                                Spacer()
                                if !StudioRenderEnvironment.isSnapshotMode {
                                    Menu("↑  ↓  " + state.t("Đổi thứ tự")) {
                                        Button(state.t("Di chuyển lên")) { state.reorderQueueJob(job.id, by: -1) }
                                        Button(state.t("Di chuyển xuống")) { state.reorderQueueJob(job.id, by: 1) }
                                        if job.kind == .audio && job.runtimeState == "queued" {
                                            Divider()
                                            Button(state.t("Chỉnh công việc")) {
                                                state.dispatchAction("queue.editDialog", payload: ["jobId": job.id])
                                            }
                                        }
                                    }
                                    .frame(width: 140, height: 32)
                                    .disabled(job.reorderDisabled)
                                } else { StudioButton(
                                    "↑  ↓  Đổi thứ tự",
                                    kind: job.reorderDisabled ? .quiet : .secondary,
                                    width: 140,
                                    height: 32,
                                    isDisabled: job.reorderDisabled
                                ) {
                                    state.dispatchMockAction("queue.reorder", message: "Đã đổi thứ tự \(job.title)")
                                } }
                                let rowActionDisabled: Bool = {
                                    guard !StudioRenderEnvironment.isSnapshotMode, let st = job.runtimeState else { return false }
                                    if job.kind == .plugin {
                                        return !["queued", "running", "pause_requested", "paused"].contains(st)
                                    }
                                    return ["pausing", "cancelling"].contains(st)
                                }()
                                StudioButton(state.t(job.actionTitle), kind: .secondary, width: 160, height: 32, isDisabled: rowActionDisabled) {
                                    handleJobAction(job)
                                }
                            }
                            if (StudioRenderEnvironment.isSnapshotMode && job.id == "job-summer-night")
                                || (!StudioRenderEnvironment.isSnapshotMode && ["running", "preflight"].contains(job.runtimeState)) {
                                if StudioRenderEnvironment.isSnapshotMode { StudioProgressBar(progress:0.62,height:6) }
                                else if let progress=state.liveJobProgressByID[job.id] { StudioProgressBar(progress:progress,height:6) }
                                else { ProgressView().controlSize(.small) }
                            }
                        }
                        .padding(.vertical, 16)
                        .padding(.horizontal, 12)
                    }
                    Rectangle().fill(StudioColors.line).frame(height: 1)
                }

                StudioNoticeBanner(
                    title: state.t("Bảo vệ tài nguyên"),
                    body: state.t("Tác vụ nặng chạy tuần tự; tự giảm tải theo bộ nhớ và nhiệt độ."),
                    kind: .info
                )
                .padding(.top, 8)
            }
        }
    }

    private func handleJobAction(_ job: QueueJobItem) {
        if !StudioRenderEnvironment.isSnapshotMode { state.performQueueJobAction(job); return }
        if job.kind == .plugin {
            state.dispatchPluginUIAction("plugin.ui.jobPause", message: "Đã cập nhật tác vụ plugin \(job.title)")
            return
        }
        switch job.id {
        case "job-summer-night": state.activeDialog = .a46_cancel_job
        case "job-vocal-demo": state.currentRoute = .results(stale: false)
        case "job-live-take": state.activeDialog = .a67_retry_job
        default: state.dispatchMockAction("queue.remove", message: "Đã xóa tác vụ \(job.title)")
        }
    }
}
