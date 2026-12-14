import SwiftUI
import StudioDesignSystem
import StudioFixtures

public struct QCReportView: View {
    public var state: StudioUIState
    public var sidebarWidth: CGFloat

    var rows: [(String, String, String)] {
        if !StudioRenderEnvironment.isSnapshotMode {
            return state.liveQCGates.map { ($0.id, $0.value, $0.status) }
        }
        return [
            ("Loudness", "−14.0 LUFS", "Đạt mục tiêu"),
            ("True Peak", "−1.0 dBTP", "Đạt giới hạn"),
            ("Clipping mới", "0 sample", "Đạt"),
            ("Tương thích mono", "Không triệt tiêu đáng kể", "Đạt"),
            ("Độ rõ vocal", "Masking giảm (ước lượng)", "Nghe xác nhận"),
            ("Độ động", "Crest factor giữ trong giới hạn", "Đạt"),
            ("Artefact AI", "Chưa phát hiện bằng chỉ số", "Nghe xác nhận"),
            ("Đồng bộ & thời lượng", "Giữ nguyên", "Đạt"),
            ("File nguồn", "Không thay đổi", "Đạt")
        ]
    }

    func statusColor(_ status: String) -> Color {
        switch status.uppercased() {
        case "PASS": StudioColors.green
        case "WARN": StudioColors.amber
        case "FAIL": StudioColors.red
        default: StudioRenderEnvironment.isSnapshotMode && status.hasPrefix("Đạt") ? StudioColors.green : StudioColors.muted
        }
    }

    public init(state: StudioUIState, sidebarWidth: CGFloat = StudioMetrics.sidebarWidth) {
        self.state = state
        self.sidebarWidth = sidebarWidth
    }

    public var body: some View {
        StudioShellView(
            title: state.selectedProjectName,
            subtitle: StudioRenderEnvironment.isSnapshotMode ? "Beat + Vocal · 2 track · 48 kHz · Đã lưu" : "\(state.liveTracks.count) track · \(state.liveProjectSampleRate) Hz · \(state.liveSelectedVersionID ?? state.liveMixResult?.versionId ?? "Chưa có phiên bản")",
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
                Text("Báo cáo kiểm tra chất lượng")
                    .studioFont(17, weight: .semibold)
                    .foregroundStyle(StudioColors.ink)
                Text(StudioRenderEnvironment.isSnapshotMode ? "Dữ liệu minh họa · chỉ số cảm nhận không thay thế nghe thử." : "Báo cáo gắn với phiên bản đã xử lý; các mục chưa đo không được coi là đạt.")
                    .studioFont(13)
                    .foregroundStyle(StudioColors.muted)

                VStack(spacing: 0) {
                    if !StudioRenderEnvironment.isSnapshotMode && rows.isEmpty {
                        Text("Chưa có báo cáo QC cho phiên bản này.").studioFont(14).foregroundStyle(StudioColors.muted).padding(.vertical, 24)
                    }
                    ForEach(rows, id: \.0) { label, val, st in
                        HStack {
                            Text(label)
                                .studioFont(14, weight: .medium)
                                .foregroundStyle(StudioColors.ink)
                                .frame(width: 325, alignment: .leading)
                            Text(val)
                                .studioFont(13)
                                .foregroundStyle(StudioColors.muted)
                            Spacer()
                            Text(st)
                                .studioFont(12, weight: .medium)
                                .foregroundStyle(statusColor(st))
                        }
                        .frame(height: 53)
                        Rectangle().fill(StudioColors.line).frame(height: 1)
                    }
                }

                StudioButton("Xuất báo cáo", kind: .secondary, icon: .download, width: 175, height: 36, isDisabled: !StudioRenderEnvironment.isSnapshotMode && rows.isEmpty) {
                    if StudioRenderEnvironment.isSnapshotMode { state.dispatchMockAction("diagnostics.export", message: "Xuất báo cáo QC (minh họa)") }
                    else { state.dispatchAction("qc.exportReport") }
                }
                .padding(.top, 8)
            }
        } footer: {
            StudioTransportFooter(
                primaryTitle: "Xuất bài nhạc",
                secondaryTitle: "Về kết quả",
                isPlaying: state.isPlaying,
                seekProgress: StudioRenderEnvironment.isSnapshotMode ? 0.33 : state.livePlayheadProgress,
                timeLabel: StudioRenderEnvironment.isSnapshotMode ? "01:24 / 04:12" : state.liveTimeLabel ?? "00:00 / 00:00",
                onTogglePlay: { state.togglePlayback() },
                onSeek: { state.seekPlayback(to: $0) },
                onSecondary: { state.currentRoute = .results(stale: StudioRenderEnvironment.isSnapshotMode ? false : state.liveRenderStale) },
                onPrimary: { state.requestExportAudio() }
            )
        }
    }
}
