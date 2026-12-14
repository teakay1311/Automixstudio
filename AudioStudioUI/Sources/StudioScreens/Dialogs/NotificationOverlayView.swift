import SwiftUI
import StudioDesignSystem
import StudioFixtures

public struct NotificationOverlayView: View {
    public var state: StudioUIState
    public let artboard: ArtboardID
    public var sidebarWidth: CGFloat

    public init(state: StudioUIState, artboard: ArtboardID, sidebarWidth: CGFloat = StudioMetrics.sidebarWidth) {
        self.state = state
        self.artboard = artboard
        self.sidebarWidth = sidebarWidth
    }

    public var body: some View {
        if artboard == .a47_memory_pressure || artboard == .a48_thermal {
            let isThermal = artboard == .a48_thermal
            StudioShellView(
                title: state.selectedProjectName,
                subtitle: "Beat + Vocal · 2 track · 48 kHz · Đã lưu",
                headerMode: .project(activeTab: .overview, isLocked: false),
                sidebarWidth: sidebarWidth,
                sidebarSelection: .project(state.selectedProjectName),
                unreadNotifications: state.unreadNotifications,
                onSelectSidebar: { state.selectSidebar($0) },
                onToggleSidebar: { state.isSidebarCollapsed.toggle() },
                onSelectProjectTab: { state.selectProjectTab($0) }
            ) {
                VStack(alignment: .leading, spacing: 18) {
                    StudioNoticeBanner(
                        title: isThermal ? "Đang bảo vệ nhiệt độ" : "Bộ nhớ đang chịu áp lực",
                        body: isThermal ? "Tác vụ nặng tạm dừng, tự tiếp tục khi điều kiện an toàn." : "Đã giảm cache, tạm dừng AI nặng. Có thể tiếp tục DSP nếu phù hợp.",
                        kind: .warn,
                        actionTitle: isThermal ? "Dừng tác vụ" : "Dùng DSP"
                    )
                    Text("Tác vụ đang tạm dừng")
                        .studioFont(17, weight: .semibold)
                        .foregroundStyle(StudioColors.ink)
                    StudioTrackListView(items: [
                        .init(name: "Lead Vocal", role: "Giọng hát chính · Mono", seed: 1, isSparse: true),
                        .init(name: "Instrumental", role: "Nhạc nền · Stereo", seed: 2)
                    ], rowHeight: 78)
                    Text("Tiến trình đã lưu")
                        .studioFont(17, weight: .semibold)
                        .foregroundStyle(StudioColors.ink)
                    Text("Có thể tiếp tục từ checkpoint hợp lệ. Không thay đổi bit depth hoặc chất lượng file để tiết kiệm tài nguyên.")
                        .studioFont(13)
                        .foregroundStyle(StudioColors.muted)
                }
            } footer: {
                StudioTransportFooter(
                    primaryTitle: isThermal ? "Tiếp tục khi an toàn" : "Tiếp tục",
                    secondaryTitle: "Hủy xử lý",
                    isPlaying: state.isPlaying
                )
            }
        } else {
            let isExport = artboard == .a37_export_success
            ZStack(alignment: .bottomTrailing) {
                if StudioRenderEnvironment.isSnapshotMode || state.pinnedArtboard != nil {
                    ResultsWorkspaceView(state: state, stale: false, sidebarWidth: sidebarWidth)
                }
                StudioNoticeBanner(
                    title: isExport ? "Đã xuất bài nhạc" : "Đã hoàn tất hàng đợi",
                    body: isExport ? "WAV 24-bit · file đã qua kiểm tra mã hóa (minh họa)." : "3 / 3 tác vụ hoàn thành (minh họa). Kết quả lưu trong từng dự án.",
                    kind: .ok,
                    actionTitle: isExport ? "Mở thư mục" : "Mở kết quả"
                ) {
                    state.activeDialog = nil
                    state.dispatchMockAction(isExport ? "export.reveal" : "queue.openResult", message: isExport ? "Mở thư mục xuất file" : "Mở kết quả dự án")
                }
                .frame(width: 650)
                .padding(.trailing, 38)
                .padding(.bottom, 152)
            }
        }
    }
}
