import SwiftUI
import StudioDesignSystem
import StudioFixtures

public struct MasteringWorkspaceView: View {
    public var state: StudioUIState
    public var sidebarWidth: CGFloat

    public init(state: StudioUIState, sidebarWidth: CGFloat = StudioMetrics.sidebarWidth) {
        self.state = state
        self.sidebarWidth = sidebarWidth
    }

    public var body: some View {
        let liveSubtitle = StudioRenderEnvironment.isSnapshotMode
            ? "Beat + Vocal · 2 track · 48 kHz · Đã lưu"
            : "\(state.liveTracks.count) track · \(state.liveProjectSampleRate / 1000) kHz · Profile: \(state.liveSelectedMasteringProfile)"
        StudioShellView(
            title: state.selectedProjectName,
            subtitle: liveSubtitle,
            headerMode: .project(activeTab: .mastering, isLocked: false),
            sidebarWidth: sidebarWidth,
            sidebarSelection: .project(state.selectedProjectName),
            unreadNotifications: state.unreadNotifications,
            onSelectSidebar: { state.selectSidebar($0) },
            onToggleSidebar: { state.isSidebarCollapsed.toggle() },
            onOpenNotifications: { state.currentRoute = .tableOrDetail(.a124_notification_center) },
            onSelectProjectTab: { state.selectProjectTab($0) },
            onAddFile: { state.requestImportAudio() }
        ) {
            VStack(alignment: .leading, spacing: 18) {
                HStack {
                    Text(state.t("Hoàn thiện bản master"))
                        .studioFont(17, weight: .semibold)
                        .foregroundStyle(StudioColors.ink)
                    Spacer()
                    if !StudioRenderEnvironment.isSnapshotMode {
                        StudioButton("Thêm plugin Master", kind: .secondary, icon: .plus, height: 32) {
                            state.activePluginModal = .picker(targetName: "Master Bus", targetID: state.liveMasterBusID)
                        }
                    }
                }

                StudioConfigBar(
                    items: StudioRenderEnvironment.isSnapshotMode ? [
                        .init(label: "Công việc", value: "Mix & Master"), .init(label: "Chế độ", value: "Thông minh"),
                        .init(label: "Phong cách", value: "Tự động"), .init(label: "Âm lượng", value: "Tự động")
                    ] : [
                        .init(label: "Công việc", value: state.t(["mix_master":"Mix & Master", "mix_only":"Chỉ Mixing", "master_only":"Chỉ Mastering", "restore_only":"Chỉ phục hồi", "separate_only":"Chỉ tách nhạc"][state.liveTask] ?? state.liveTask)),
                        .init(label: "Chế độ", value: state.t(["fast":"Nhanh", "smart":"Thông minh", "professional":"Chuyên nghiệp"][state.liveMode] ?? state.liveMode)),
                        .init(label: "Phong cách", value: state.liveSelectedMasteringProfile), .init(label: "Âm lượng", value: state.liveLoudnessLabel)
                    ],
                    onSelectItem: { _ in
                        state.pinnedArtboard = nil
                        state.currentRoute = .tableOrDetail(.a92_processing_modes)
                    },
                    onCustomize: { state.activeDialog = .a33_advanced_processing }
                )

                HStack(alignment: .top, spacing: 32) {
                    VStack(alignment: .leading, spacing: 18) {
                        StudioGraphView(kind: .eq)
                            .frame(width: 680, height: 300)

                        Text(state.t(StudioRenderEnvironment.isSnapshotMode ? "Chỉ số master · minh họa" : "Chỉ số master thực tế"))
                            .studioFont(17, weight: .semibold)
                            .foregroundStyle(StudioColors.ink)

                        let lufsVal = StudioRenderEnvironment.isSnapshotMode ? "−14 LUFS" : (state.liveMixResult?.achievedLUFS.map { String(format: "%.1f LUFS", $0) } ?? state.t("Chưa đo"))
                        let tpVal = StudioRenderEnvironment.isSnapshotMode ? "−1 dBTP" : (state.liveMixResult?.truePeakDBTP.map { String(format: "%.1f dBTP", $0) } ?? state.t("Chưa đo"))
                        let lraVal = StudioRenderEnvironment.isSnapshotMode ? "7 LU" : (state.liveQCGates.first(where: { $0.id == "lra" })?.value ?? state.t("Chưa đo"))
                        HStack(spacing: 80) {
                            metricCol("Loudness", lufsVal)
                            metricCol("True Peak", tpVal)
                            metricCol("LRA", lraVal)
                        }
                    }

                    VStack(alignment: .leading, spacing: 16) {
                        Text(state.t("Chuỗi xử lý"))
                            .studioFont(17, weight: .semibold)
                            .foregroundStyle(StudioColors.ink)

                        ForEach([
                            ("EQ tổng thể", "Tự động", ArtboardID.a10_eq),
                            ("Dynamics / Multiband", "Tự động", ArtboardID.a80_multiband),
                            ("Saturation", "Tắt", ArtboardID.a84_saturation),
                            ("Stereo / Mid-Side", "Tự động", ArtboardID.a86_stereo),
                            ("True Peak Limiter", "−1 dBTP", ArtboardID.a89_limiter),
                            ("Loudness mục tiêu", "−14 LUFS", ArtboardID.a89_limiter)
                        ], id: \.0) { label, val, editorRoute in
                            StudioControlRow(label: label, value: StudioRenderEnvironment.isSnapshotMode ? val : (label == "Loudness mục tiêu" ? state.liveLoudnessLabel : state.effectModeLabel(artboard:editorRoute,target:state.liveMasterBusID)), kind: .select, onTap: {
                                guard let master = state.liveMasterBusID, !master.isEmpty else {
                                    state.toastMessage = state.t("Chưa có bus master trong dự án.")
                                    return
                                }
                                state.pinnedArtboard = nil
                                state.currentRoute = .effectEditor(editorRoute, masterBusID: master)
                            })
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }

                StudioNoticeBanner(
                    title: "Nhạc tham chiếu (tùy chọn)",
                    body: "Có thể mastering độc lập, không cần bài mẫu.",
                    kind: .info,
                    actionTitle: "Chọn file"
                ) {
                    state.activeDialog = .a34_reference
                }
            }
        } footer: {
            StudioTransportFooter(
                primaryTitle: "Mastering tự động",
                secondaryTitle: "Nghe thử nhanh",
                isPlaying: state.isPlaying,
                seekProgress: StudioRenderEnvironment.isSnapshotMode ? 0.33 : state.livePlayheadProgress,
                timeLabel: StudioRenderEnvironment.isSnapshotMode ? "01:24 / 04:12" : state.liveTimeLabel ?? "00:00 / 00:00",
                onTogglePlay: { state.togglePlayback() },
                onSeek: { state.seekPlayback(to: $0) },
                onSecondary: {
                    if StudioRenderEnvironment.isSnapshotMode {
                        state.dispatchMockAction("processing.preview")
                    } else {
                        state.dispatchAction("processing.preview")
                    }
                },
                onPrimary: {
                    if !StudioRenderEnvironment.isSnapshotMode {
                        state.dispatchAction("processing.start", payload: ["profile": state.liveSelectedMasteringProfile])
                    } else {
                        state.currentRoute = .results(stale: false)
                    }
                }
            )
        }
    }

    private func metricCol(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .studioFont(12)
                .foregroundStyle(StudioColors.muted)
            Text(value)
                .studioFont(20, weight: .semibold)
                .foregroundStyle(StudioColors.ink)
        }
    }
}
