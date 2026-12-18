import SwiftUI
import StudioDesignSystem
import StudioFixtures

public struct ResultsWorkspaceView: View {
    public var state: StudioUIState
    public let stale: Bool
    public var sidebarWidth: CGFloat

    public init(state: StudioUIState, stale: Bool = false, sidebarWidth: CGFloat = StudioMetrics.sidebarWidth) {
        self.state = state
        self.stale = stale
        self.sidebarWidth = sidebarWidth
    }

    public var body: some View {
        let historical = !StudioRenderEnvironment.isSnapshotMode && state.viewingHistoricalVersion
        let status = historical ? "Phiên bản lịch sử" : (stale ? "Cần xử lý lại" : "Phiên bản đã lưu")
        let sub = StudioRenderEnvironment.isSnapshotMode
            ? "Beat + Vocal · Bản master 01 · " + (stale ? "Cần xử lý lại" : "Đã lưu")
            : (state.liveMixResult?.versionId ?? state.t("Chưa có phiên bản")) + " · " + state.t(status)
        let summary = historical ? "Đang xem phiên bản đã lưu trước đó." : "Thông số đã thay đổi sau lần render."
        StudioShellView(
            title: state.selectedProjectName,
            subtitle: sub,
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
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(state.t(historical ? "Phiên bản lịch sử" : stale ? "Kết quả cần cập nhật" : StudioRenderEnvironment.isSnapshotMode ? "Đã hoàn thiện bài nhạc" : "Kết quả phiên bản"))
                            .studioFont(17, weight: .semibold)
                            .foregroundStyle(StudioColors.ink)
                        Text(stale ? state.t(summary) : StudioRenderEnvironment.isSnapshotMode ? "Kiểm tra kỹ thuật đạt trong ví dụ. Nghe A/B trước khi xuất." : "QC: \(state.liveMixResult?.qcOverall ?? state.t("Chưa đo")). " + state.t("Nghe A/B trước khi xuất."))
                            .studioFont(13)
                            .foregroundStyle(StudioColors.muted)
                    }
                    Spacer()
                    StudioButton(StudioRenderEnvironment.isSnapshotMode ? "Phiên bản 01" : state.t("Lịch sử phiên bản"), kind: .secondary, icon: .down, width: 167, height: 36) {
                        state.pinnedArtboard = nil
                        state.currentRoute = .versions
                    }
                }

                abWaveBlock(state.t("A — Bản mix ban đầu"), seed: 12, color: Color(hex: 0xAAAAAA), peaks: StudioRenderEnvironment.isSnapshotMode ? nil : (state.liveMixPeaks.isEmpty ? state.liveTracks.first?.waveformPeaks : state.liveMixPeaks))
                abWaveBlock(state.t("B — Bản master"), seed: 13, color: Color(hex: 0x333333), peaks: StudioRenderEnvironment.isSnapshotMode ? nil : (state.liveMasterPeaks.isEmpty ? nil : state.liveMasterPeaks))

                HStack(spacing: 28) {
                    StudioPillTabs(
                        labels: ["A · Ban đầu", "B · Đã xử lý"],
                        active: state.abSelection == "A" ? "A · Ban đầu" : "B · Đã xử lý"
                    ) { lbl in
                        let side = lbl.hasPrefix("A") ? "A" : "B"
                        state.abSelection = side
                        if !StudioRenderEnvironment.isSnapshotMode {
                            dispatchABSelection(side: side)
                        }
                    }
                    StudioCheckbox(state.t("Cân bằng loudness"), isChecked: Binding(
                        get: { state.isLoudnessMatched },
                        set: { newVal in
                            state.isLoudnessMatched = newVal
                            if !StudioRenderEnvironment.isSnapshotMode {
                                dispatchABSelection(side: state.abSelection)
                            }
                        }
                    ))
                    StudioCheckbox(state.t("Đồng bộ thời gian"), isChecked: Binding(
                        get: { state.isTimeSynced },
                        set: { newVal in
                            state.isTimeSynced = newVal
                            if !StudioRenderEnvironment.isSnapshotMode {
                                dispatchABSelection(side: state.abSelection)
                            }
                        }
                    ))
                    Spacer()
                }
                .padding(.vertical, 4)
                if !StudioRenderEnvironment.isSnapshotMode {
                    Text(state.loudnessStatusText).studioFont(12).foregroundStyle(StudioColors.muted)
                        .accessibilityLabel(state.loudnessStatusText)
                }

                HStack(spacing: 0) {
                    let metricItems: [(String, String)] = {
                        if !StudioRenderEnvironment.isSnapshotMode, let res = state.liveMixResult {
                            return [
                                ("Loudness", res.achievedLUFS.map { String(format:"%.1f LUFS",$0) } ?? "Chưa đo"),
                                ("True Peak", res.truePeakDBTP.map { String(format:"%.1f dBTP",$0) } ?? "Chưa đo"),
                                ("QC", res.qcOverall),
                                ("Profile", res.profile),
                            ]
                        }
                        if !StudioRenderEnvironment.isSnapshotMode { return [("Loudness", "Chưa đo"), ("True Peak", "Chưa đo"), ("QC", "Chưa đo"), ("Profile", "Chưa có")] }
                        return [
                            ("Loudness", "−14.0 LUFS"),
                            ("True Peak", "−1.0 dBTP"),
                            ("Clipping mới", "0 sample"),
                            ("Mono", "Đạt"),
                        ]
                    }()
                    ForEach(metricItems, id: \.0) { label, val in
                        VStack(alignment: .leading, spacing: 6) {
                            Text(label)
                                .studioFont(12)
                                .foregroundStyle(StudioColors.muted)
                            Text(state.t(val))
                                .studioFont(22, weight: .semibold)
                                .foregroundStyle(StudioColors.ink)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .padding(.vertical, 6)

                Rectangle().fill(StudioColors.line).frame(height: 1)

                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(state.t("Thay đổi đã thực hiện"))
                            .studioFont(17, weight: .semibold)
                            .foregroundStyle(StudioColors.ink)
                        Text(StudioRenderEnvironment.isSnapshotMode ? "Gain vocal · EQ · Giảm masking · Compression · Mastering" : state.t("Recipe được lưu cùng snapshot của phiên bản."))
                            .studioFont(13)
                            .foregroundStyle(StudioColors.muted)
                    }
                    Spacer()
                    StudioButton(state.t("Báo cáo chi tiết"), kind: .secondary, width: 162, height: 36) {
                        state.pinnedArtboard = nil
                        state.currentRoute = .qcReport
                    }
                }

                if stale {
                    StudioNoticeBanner(
                        title: state.t("Bản xuất hiện tại là phiên bản cũ"),
                        body: state.t("Chạy lại xử lý hoặc chọn xuất bản đã lưu một cách rõ ràng."),
                        kind: .warn,
                        actionTitle: state.t("Xem phiên bản")
                    ) {
                        state.currentRoute = .versions
                    }
                } else {
                    StudioNoticeBanner(
                        title: state.t("Nghe xác nhận trước khi xuất"),
                        body: state.t("Chỉ số kỹ thuật không thay thế đánh giá chất lượng bằng tai."),
                        kind: .info
                    )
                }
            }
        } footer: {
            StudioTransportFooter(
                primaryTitle: stale ? "Xử lý lại" : "Xuất bài nhạc",
                secondaryTitle: "Tinh chỉnh",
                isPlaying: state.isPlaying,
                showAB: true,
                abSelected: state.abSelection,
                abStatusText: StudioRenderEnvironment.isSnapshotMode ? nil : state.loudnessStatusText,
                seekProgress: StudioRenderEnvironment.isSnapshotMode ? 0.33 : state.livePlayheadProgress,
                timeLabel: StudioRenderEnvironment.isSnapshotMode ? "01:24 / 04:12" : state.liveTimeLabel ?? "00:00 / 00:00",
                onTogglePlay: { state.togglePlayback() },
                onSeek: { state.seekPlayback(to: $0) },
                onSelectAB: {
                    state.abSelection = $0
                    if !StudioRenderEnvironment.isSnapshotMode { dispatchABSelection(side: $0) }
                },
                onSecondary: {
                    state.pinnedArtboard = nil
                    state.currentRoute = .refine
                },
                onPrimary: {
                    if stale {
                        if StudioRenderEnvironment.isSnapshotMode { state.currentRoute = .results(stale: false) }
                        else { state.dispatchAction("processing.start") }
                    } else {
                        state.requestExportAudio()
                    }
                }
            )
        }
    }

    private func dispatchABSelection(side: String) {
        state.dispatchAction("playback.selectAB", payload: [
            "side": side,
            "timeSync": state.isTimeSynced ? "true" : "false",
        ])
    }

    private func abWaveBlock(_ title: String, seed: Int, color: Color, peaks: [Double]? = nil) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .studioFont(13, weight: .medium)
                .foregroundStyle(StudioColors.ink)
            StudioWaveformView(seed: seed, color: color, peaks: peaks)
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .frame(height: 87)
                .background(RoundedRectangle(cornerRadius: 7).fill(StudioColors.soft))
        }
    }
}
