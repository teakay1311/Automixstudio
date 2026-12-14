import SwiftUI
import StudioDesignSystem
import StudioFixtures

public struct VersionHistoryView: View {
    public var state: StudioUIState
    public var sidebarWidth: CGFloat

    private var versions: [LiveVersionItem] {
        if !StudioRenderEnvironment.isSnapshotMode {
            return state.liveVersions
        }
        return [
            ("Bản master 03", "Tinh chỉnh vocal · 14:52 · Đang chọn"),
            ("Bản master 02", "Thông minh · 14:42"),
            ("Bản master 01", "Tự động · 14:38"),
            ("Baseline", "Gain staging · 14:35"),
            ("Nguồn", "2 file gốc · 14:30")
        ].enumerated().map { LiveVersionItem(id: "fixture-\($0.offset)", label: $0.element.0, detail: $0.element.1) }
    }

    public init(state: StudioUIState, sidebarWidth: CGFloat = StudioMetrics.sidebarWidth) {
        self.state = state
        self.sidebarWidth = sidebarWidth
    }

    public var body: some View {
        StudioShellView(
            title: state.selectedProjectName,
            subtitle: StudioRenderEnvironment.isSnapshotMode ? "Beat + Vocal · 2 track · 48 kHz · Đã lưu" : "\(state.liveTracks.count) track · \(state.liveProjectSampleRate) Hz",
            headerMode: .project(activeTab: .results, isLocked: false),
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
                Text(state.t("Lịch sử phiên bản"))
                    .studioFont(17, weight: .semibold)
                    .foregroundStyle(StudioColors.ink)
                Text(state.t("Mỗi lần xử lý tạo phiên bản mới. File nguồn luôn được giữ nguyên."))
                    .studioFont(13)
                    .foregroundStyle(StudioColors.muted)

                VStack(spacing: 11) {
                    if versions.isEmpty { Text(state.t("Chưa có phiên bản đã xử lý.")).studioFont(13).foregroundStyle(StudioColors.muted) }
                    ForEach(versions) { ver in
                        let isSelected = StudioRenderEnvironment.isSnapshotMode ? ver.id == versions.first?.id : ver.id == state.liveSelectedVersionID
                        HStack(spacing: 14) {
                            StudioIcon(.audio, size: 22, color: StudioColors.muted)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(ver.label)
                                    .studioFont(15, weight: .semibold)
                                    .foregroundStyle(StudioColors.ink)
                                Text(ver.detail)
                                    .studioFont(13)
                                    .foregroundStyle(StudioColors.muted)
                            }
                            Spacer()
                            StudioButton(state.t("Nghe A/B"), kind: .secondary, width: 145, height: 36, isDisabled: state.liveVersionBusy) {
                                if StudioRenderEnvironment.isSnapshotMode { state.currentRoute = .results(stale: false) }
                                else { state.dispatchAction("version.select", payload: ["versionId": ver.id]) }
                            }
                            StudioButton(StudioRenderEnvironment.isSnapshotMode && isSelected ? "Đang chọn" : state.t("Khôi phục"), kind: isSelected ? .quiet : .secondary, width: 150, height: 36, isDisabled: state.liveVersionBusy) {
                                state.dispatchAction("version.restore", payload: ["versionId": ver.id])
                            }
                        }
                        .padding(.horizontal, 14)
                        .frame(height: 72)
                        .background(RoundedRectangle(cornerRadius: 8).fill(isSelected ? StudioColors.soft : StudioColors.bg))
                        .overlay(RoundedRectangle(cornerRadius: 8).stroke(StudioColors.line, lineWidth: 1))
                    }
                }
            }
            .task { if !StudioRenderEnvironment.isSnapshotMode { state.dispatchAction("version.list") } }
        } footer: {
            StudioTransportFooter(
                primaryTitle: "Xuất bài nhạc",
                isPlaying: state.isPlaying,
                seekProgress: StudioRenderEnvironment.isSnapshotMode ? 0.33 : state.livePlayheadProgress,
                timeLabel: StudioRenderEnvironment.isSnapshotMode ? "01:24 / 04:12" : state.liveTimeLabel ?? "00:00 / 00:00",
                onTogglePlay: { state.togglePlayback() },
                onSeek: { state.seekPlayback(to: $0) },
                onPrimary: { state.requestExportAudio() }
            )
        }
    }
}
