import SwiftUI
import StudioDesignSystem
import StudioFixtures

public struct InlineStateWorkspaceView: View {
    public var state: StudioUIState
    public let spec: InlineStatePageSpec
    public var sidebarWidth: CGFloat

    public init(state: StudioUIState, spec: InlineStatePageSpec, sidebarWidth: CGFloat = StudioMetrics.sidebarWidth) {
        self.state = state
        self.spec = spec
        self.sidebarWidth = sidebarWidth
    }

    public var body: some View {
        StudioShellView(
            title: state.selectedProjectName,
            subtitle: "Beat + Vocal · 2 track · 48 kHz · Đã lưu",
            headerMode: .project(activeTab: spec.tab, isLocked: false),
            sidebarWidth: sidebarWidth,
            sidebarSelection: .project(state.selectedProjectName),
            unreadNotifications: state.unreadNotifications,
            onSelectSidebar: { state.selectSidebar($0) },
            onToggleSidebar: { state.isSidebarCollapsed.toggle() },
            onOpenNotifications: { state.currentRoute = .tableOrDetail(.a124_notification_center) },
            onSelectProjectTab: { state.selectProjectTab($0) },
            onAddFile: { state.requestImportAudio() }
        ) {
            VStack(alignment: .leading, spacing: 14) {
                Text(spec.title)
                    .studioFont(17, weight: .semibold)
                    .foregroundStyle(StudioColors.ink)
                Text("Trạng thái dự án · dữ liệu minh họa")
                    .studioFont(13)
                    .foregroundStyle(StudioColors.muted)

                StudioNoticeBanner(title: spec.title, body: spec.body, kind: spec.noticeKind)

                if spec.id == .a103_no_result {
                    VStack(spacing: 12) {
                        Spacer().frame(height: 50)
                        StudioIcon(.audio, size: 42, color: StudioColors.muted)
                        Text("Chưa có bản render")
                            .studioFont(19, weight: .semibold)
                            .foregroundStyle(StudioColors.ink)
                        Text("Bản âm thanh nguồn vẫn có thể nghe trong Tổng quan.")
                            .studioFont(13)
                            .foregroundStyle(StudioColors.muted)
                        Spacer()
                    }
                    .frame(maxWidth: .infinity, minHeight: 280)
                } else {
                    StudioTrackListView(items: [
                        .init(name: "Lead Vocal", role: "Giọng hát chính · Mono", seed: 1, isSparse: true),
                        .init(name: "Instrumental", role: "Nhạc nền · Stereo", seed: 2)
                    ], rowHeight: 80)

                    Text("Tiến trình và dữ liệu đã lưu")
                        .studioFont(17, weight: .semibold)
                        .foregroundStyle(StudioColors.ink)
                    Text(spec.body)
                        .studioFont(13)
                        .foregroundStyle(StudioColors.muted)

                    StudioButton("Xem chi tiết", kind: .secondary, width: 164, height: 36) {
                        state.dispatchMockAction("state.viewDetails", message: "Xem chi tiết trạng thái: \(spec.title)")
                    }

                    if spec.showProgress {
                        VStack(alignment: .leading, spacing: 8) {
                            StudioProgressBar(progress: 0.46, height: 8)
                            Text("46% · minh họa")
                                .studioFont(13)
                                .foregroundStyle(StudioColors.muted)
                        }
                    }
                }
            }
        } footer: {
            StudioTransportFooter(
                primaryTitle: spec.action,
                isPlaying: state.isPlaying,
                progressText: spec.showProgress ? "Đang xử lý · 46%" : nil,
                progressValue: 0.46,
                seekProgress: StudioRenderEnvironment.isSnapshotMode ? 0.33 : state.livePlayheadProgress,
                timeLabel: StudioRenderEnvironment.isSnapshotMode ? "01:24 / 04:12" : state.liveTimeLabel ?? "00:00 / 00:00",
                onTogglePlay: { state.togglePlayback() },
                onSeek: { state.seekPlayback(to: $0) }
            )
        }
    }
}
