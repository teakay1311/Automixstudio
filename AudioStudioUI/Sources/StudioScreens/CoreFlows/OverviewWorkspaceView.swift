import SwiftUI
import StudioDesignSystem
import StudioFixtures

public struct OverviewWorkspaceView: View {
    public var state: StudioUIState
    public let variant: ArtboardID
    public var sidebarWidth: CGFloat

    public init(state: StudioUIState, variant: ArtboardID = .a02_beat_vocal, sidebarWidth: CGFloat = StudioMetrics.sidebarWidth) {
        self.state = state
        self.variant = variant
        self.sidebarWidth = sidebarWidth
    }

    private var isProcessing: Bool { StudioRenderEnvironment.isSnapshotMode ? variant == .a06_processing : state.liveActiveJobID != nil }
    private var isMissingModel: Bool { StudioRenderEnvironment.isSnapshotMode ? variant == .a05_missing_model : state.liveTask == "separate_only" && !state.liveHasSeparationModel }
    private var isFullSong: Bool { variant == .a04_full_song || variant == .a05_missing_model }
    private var isMultitrack: Bool { variant == .a03_multitrack }

    private var taskLabel: String {
        StudioRenderEnvironment.isSnapshotMode ? (isFullSong ? "Mastering" : "Mix & Master") : state.t(["mix_master":"Mix & Master", "mix_only":"Chỉ Mixing", "master_only":"Chỉ Mastering", "restore_only":"Chỉ phục hồi", "separate_only":"Chỉ tách nhạc"][state.liveTask] ?? state.liveTask)
    }

    var primaryActionTitle: String {
        if !StudioRenderEnvironment.isSnapshotMode, !isProcessing {
            return isMissingModel ? state.t("Tải model") : state.t("Xử lý") + " · " + taskLabel
        }
        return isProcessing ? "Hủy xử lý" : (isMissingModel ? "Chờ lựa chọn model / DSP" : (isFullSong ? "Tự động Mastering" : "Tự động Mix & Master"))
    }

    func performPrimaryAction() {
        if isProcessing {
            state.activeDialog = .a46_cancel_job
        } else if !StudioRenderEnvironment.isSnapshotMode, isMissingModel {
            state.openModelDialog()
        } else if !StudioRenderEnvironment.isSnapshotMode {
            state.pinnedArtboard = nil
            state.dispatchAction("processing.start", payload: ["profile": state.liveSelectedMasteringProfile])
        } else {
            state.pinnedArtboard = nil
            state.currentRoute = .results(stale: false)
        }
    }

    private var kindLabel: String {
        if isFullSong { return state.t("Bài nhạc hoàn chỉnh") }
        if isMultitrack { return state.t("Đa track") }
        return "Beat + Vocal"
    }

    private var trackItems: [StudioTrackItem] {
        if !StudioRenderEnvironment.isSnapshotMode {
            return state.liveTracks.enumerated().map { idx, tr in
                StudioTrackItem(
                    name: tr.name,
                    role: "\(tr.role) · \(tr.sampleRate / 1000) kHz",
                    seed: idx + 1,
                    gainLabel: String(format: "%+.1f dB", tr.gainDb),
                    panLabel: abs(tr.pan) < 0.02 ? "C" : (tr.pan < 0 ? String(format: "L%.0f", -tr.pan * 100) : String(format: "R%.0f", tr.pan * 100)),
                    trackID: tr.id,
                    peaks: tr.waveformPeaks.isEmpty ? nil : tr.waveformPeaks
                )
            }
        }
        if isMultitrack {
            return [
                .init(name: "Lead Vocal", role: "Giọng hát chính", seed: 1, isSparse: true),
                .init(name: "Backing Vocal", role: "Giọng bè", seed: 2),
                .init(name: "Kick", role: "Trống", seed: 3),
                .init(name: "Snare", role: "Trống", seed: 4),
                .init(name: "Bass", role: "Bass", seed: 5),
                .init(name: "Guitar", role: "Guitar", seed: 6),
                .init(name: "Piano", role: "Keys", seed: 7)
            ]
        } else if isFullSong {
            return [.init(name: "Summer Night.wav", role: "Bản stereo · 48 kHz", seed: 12)]
        } else {
            return [
                .init(name: "Lead Vocal", role: "Giọng hát chính · Mono", seed: 1, isSparse: true),
                .init(name: "Instrumental", role: "Nhạc nền · Stereo", seed: 2)
            ]
        }
    }

    public var body: some View {
        let sampleRate = StudioRenderEnvironment.isSnapshotMode ? "48 kHz" : "\(state.liveProjectSampleRate) Hz"
        let sub = "\(kindLabel) · \(trackItems.count) track · \(sampleRate) · " + state.t(isProcessing ? "Đang xử lý" : "Đã lưu")

        StudioShellView(
            title: state.selectedProjectName,
            subtitle: sub,
            headerMode: .project(activeTab: .overview, isLocked: isProcessing),
            sidebarWidth: sidebarWidth,
            sidebarSelection: .project(state.selectedProjectName),
            unreadNotifications: state.unreadNotifications,
            onSelectSidebar: { state.selectSidebar($0) },
            onToggleSidebar: { state.isSidebarCollapsed.toggle() },
            onOpenNotifications: { state.currentRoute = .tableOrDetail(.a124_notification_center) },
            onSelectProjectTab: { state.selectProjectTab($0) },
            onAddFile: { state.requestImportAudio() },
            onMoreMenu: { state.currentRoute = .componentSheet(.a75_menus) }
        ) {
            VStack(alignment: .leading, spacing: 18) {
                StudioConfigBar(
                    items: [
                        StudioConfigItem(label: "Công việc", value: taskLabel),
                        StudioConfigItem(label: "Chế độ", value: StudioRenderEnvironment.isSnapshotMode ? "Thông minh" : state.t(["fast":"Nhanh", "smart":"Thông minh", "professional":"Chuyên nghiệp"][state.liveMode] ?? state.liveMode)),
                        StudioConfigItem(label: "Phong cách", value: StudioRenderEnvironment.isSnapshotMode ? "Tự động" : state.liveSelectedMasteringProfile),
                        StudioConfigItem(label: "Âm lượng", value: StudioRenderEnvironment.isSnapshotMode ? "Tự động" : state.liveLoudnessLabel)
                    ],
                    isLocked: isProcessing,
                    onSelectItem: { _ in state.currentRoute = .tableOrDetail(.a92_processing_modes) },
                    onCustomize: { state.activeDialog = .a33_advanced_processing }
                )

                HStack {
                    Text(state.t("Nguồn âm thanh"))
                        .studioFont(17, weight: .semibold)
                        .foregroundStyle(StudioColors.ink)
                    Spacer()
                    StudioButton(state.t("Mở timeline"), kind: .secondary, width: 140, height: 30) {
                        state.pinnedArtboard = nil
                        state.currentRoute = .timeline
                    }
                }

                if !StudioRenderEnvironment.isSnapshotMode && isMissingModel && !trackItems.isEmpty {
                    StudioNoticeBanner(title: state.t("Cần model tách nhạc"),
                        body: state.t("Tải model tách nhạc đã xác minh để tiếp tục công việc này."), kind: .warn,
                        actionTitle: state.t("Tải model")) { state.openModelDialog() }
                }
                if !StudioRenderEnvironment.isSnapshotMode && trackItems.isEmpty {
                    StudioNoticeBanner(
                        title: state.t("Dự án chưa có tệp âm thanh"),
                        body: state.t("Kéo thả tệp WAV/FLAC/MP3 vào cửa sổ hoặc bấm \"+ Thêm file\" để bắt đầu."),
                        kind: .info,
                        actionTitle: state.t("Thêm file")
                    ) {
                        if let onImport = state.onRequestImportAudio { onImport() } else { state.requestImportAudio() }
                    }
                } else if isFullSong {
                    stereoWaveformCard
                    if isMissingModel && StudioRenderEnvironment.isSnapshotMode {
                        StudioNoticeBanner(
                            title: "Cần model tách giọng hát",
                            body: "Tải model hoặc tiếp tục mastering stereo không tách stem.",
                            kind: .warn
                        )
                        HStack(spacing: 10) {
                            Spacer()
                            StudioButton("Dùng DSP", kind: .secondary, width: 142, height: 36) {
                                state.dispatchAction("processing.fallbackDSP")
                            }
                            StudioButton("Tải model", kind: .primary, width: 136, height: 36) {
                                state.openModelDialog()
                            }
                        }
                        HStack(alignment: .top, spacing: 28) {
                            StudioGraphView(kind: .spectrum)
                                .frame(width: 660, height: 220)
                            VStack(alignment: .leading, spacing: 8) {
                                Text("Kế hoạch thay thế")
                                    .studioFont(17, weight: .semibold)
                                    .foregroundStyle(StudioColors.ink)
                                Text("Chỉ xử lý bản stereo. Không thể chỉnh riêng vocal nếu chưa có stem.")
                                    .studioFont(13)
                                    .foregroundStyle(StudioColors.muted)
                            }
                            Spacer()
                        }
                    } else {
                        HStack(alignment: .top, spacing: 28) {
                            StudioGraphView(kind: .spectrum)
                                .frame(width: 660, height: 303)
                            VStack(alignment: .leading, spacing: 14) {
                                Text(state.t("Phân tích thông minh"))
                                    .studioFont(17, weight: .semibold)
                                    .foregroundStyle(StudioColors.ink)
                                Text("Cân bằng phổ và độ động; ưu tiên bảo toàn bản gốc. Tách nhạc chỉ khi cần chỉnh riêng thành phần.")
                                    .studioFont(13)
                                    .foregroundStyle(StudioColors.muted)
                                StudioButton("Xem báo cáo", kind: .secondary, width: 160, height: 36) {
                                    state.currentRoute = .qcReport
                                }
                                StudioButton(state.t("Phân tích lại"), kind: .secondary, icon: .refresh, width: 160, height: 36) {
                                    state.dispatchMockAction("analysis.run", message: "Đang phân tích lại nguồn âm thanh…")
                                }
                            }
                            Spacer()
                        }
                    }
                } else {
                    StudioTrackListView(
                        items: trackItems,
                        rowHeight: isMultitrack ? 47 : 92,
                        mutedIDs: Set(state.trackMuteStates.filter(\.value).keys),
                        soloIDs: Set(state.trackSoloStates.filter(\.value).keys),
                        onToggleMute: { item in
                            let tid = item.trackID ?? item.id
                            let next = !(state.trackMuteStates[tid] ?? false)
                            state.trackMuteStates[tid] = next
                            state.dispatchAction("track.setMute", payload: ["trackId": tid, "renderMute": String(next)])
                        },
                        onToggleSolo: { item in
                            let tid = item.trackID ?? item.id
                            let next = !(state.trackSoloStates[tid] ?? false)
                            state.trackSoloStates[tid] = next
                            state.dispatchAction("playback.setAudition", payload: ["targetId": tid, "mode": next ? "solo" : "normal"])
                        },
                        onSelectTrack: { item in
                            state.pinnedArtboard = nil
                            if !StudioRenderEnvironment.isSnapshotMode {
                                state.liveSelectedTrackID = item.trackID ?? item.id
                            }
                            state.currentRoute = .trackInspector
                        },
                        onRemoveTrack: { item in
                            if !StudioRenderEnvironment.isSnapshotMode {
                                state.liveSelectedTrackID = item.trackID ?? item.id
                            }
                            state.activeDialog = .a68_remove_track
                        }
                    )

                    HStack {
                        Text(state.t("Phân tích thông minh"))
                            .studioFont(17, weight: .semibold)
                            .foregroundStyle(StudioColors.ink)
                        Spacer()
                        StudioButton(
                            state.t("Phân tích lại"),
                            kind: isProcessing ? .quiet : .secondary,
                            icon: isProcessing ? .lock : .refresh,
                            width: 146,
                            height: 30,
                            isDisabled: isProcessing
                        ) {
                            state.dispatchMockAction("analysis.run", message: "Đang phân tích lại…")
                        }
                    }

                    if isProcessing {
                        StudioNoticeBanner(
                            title: StudioRenderEnvironment.isSnapshotMode ? "Đang xử lý · 62%" : state.t("Đang xử lý"),
                            body: state.t("Đã khóa thay đổi nguồn và thông số của tác vụ hiện tại."),
                            kind: .info
                        )
                    } else if !StudioRenderEnvironment.isSnapshotMode {
                        let issues = state.liveTracks.flatMap { track in track.issues.map { (track.name, $0) } }
                        if issues.isEmpty {
                            Text(state.t("Chưa có vấn đề được phát hiện từ phân tích.")).studioFont(13).foregroundStyle(StudioColors.muted)
                        } else {
                            ForEach(state.liveTracks) { track in
                                ForEach(Array(Set(track.issues)).sorted(), id: \.self) { issue in
                                    issueRow(track.name, StudioStrings.analysisIssue(issue, language: state.language))
                                }
                            }
                        }
                    } else {
                        HStack(alignment: .top, spacing: 24) {
                            VStack(alignment: .leading, spacing: 14) {
                                issueRow("Vocal đang bị nhạc nền lấn át", "Giảm masking theo hoạt động của vocal.")
                                issueRow("Độ động chưa ổn định", "Gain riding và compression có kiểm soát.")
                                if !isMultitrack {
                                    Text("Giữ nguyên cao độ, timing và cấu trúc.")
                                        .studioFont(12)
                                        .foregroundStyle(StudioColors.muted)
                                        .padding(.top, 8)
                                    StudioButton("Xem báo cáo", kind: .secondary, width: 142, height: 36) {
                                        state.currentRoute = .qcReport
                                    }
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)

                            if !isMultitrack {
                                StudioGraphView(kind: .mask)
                                    .frame(width: 534, height: 240)
                            }
                        }
                    }
                }
            }
        } footer: {
            StudioTransportFooter(
                primaryTitle: primaryActionTitle,
                secondaryTitle: isProcessing ? nil : "Nghe thử nhanh",
                isPlaying: state.isPlaying,
                progressText: isProcessing ? (StudioRenderEnvironment.isSnapshotMode ? "Đang cân bằng track · 62%" : StudioStrings.jobStatus(state.liveJobStageLabel, language: state.language)) : nil,
                progressValue: StudioRenderEnvironment.isSnapshotMode ? 0.62 : state.liveJobProgress,
                seekProgress: StudioRenderEnvironment.isSnapshotMode ? 0.33 : state.livePlayheadProgress,
                timeLabel: StudioRenderEnvironment.isSnapshotMode ? "01:24 / 04:12" : state.liveTimeLabel ?? "00:00 / 00:00",
                onTogglePlay: { state.togglePlayback() },
                onSeek: { state.seekPlayback(to: $0) },
                onSecondary: {
                    if StudioRenderEnvironment.isSnapshotMode {
                        state.dispatchMockAction("processing.preview", message: "Đang tạo bản nghe thử 15 giây…")
                    } else {
                        state.dispatchAction("processing.preview")
                    }
                },
                onPrimary: { performPrimaryAction() }
            )
        }
    }

    private var stereoWaveformCard: some View {
        let primaryTrack = trackItems.first
        let liveTrack = state.liveTracks.first
        let headerMeta: String = {
            if StudioRenderEnvironment.isSnapshotMode {
                return "Stereo · 48 kHz · 04:12"
            }
            guard let lt = liveTrack else { return "Stereo · 48 kHz · 00:00" }
            let srKhz = lt.sampleRate % 1000 == 0 ? "\(lt.sampleRate / 1000) kHz" : String(format: "%.1f kHz", Double(lt.sampleRate) / 1000.0)
            let totalSec = max(0, Int(lt.durationSec.rounded()))
            let dur = String(format: "%02d:%02d", totalSec / 60, totalSec % 60)
            return "Stereo · \(srKhz) · \(dur)"
        }()
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(primaryTrack?.name ?? state.t("Chưa có tệp"))
                    .studioFont(14, weight: .semibold)
                    .foregroundStyle(StudioColors.ink)
                Spacer()
                Text(headerMeta)
                    .studioFont(12)
                    .foregroundStyle(StudioColors.muted)
            }
            StudioWaveformView(seed: 12, color: Color(hex: 0x626262), peaks: StudioRenderEnvironment.isSnapshotMode ? nil : primaryTrack?.peaks)
                .frame(height: 136)
            HStack {
                let totalSec = StudioRenderEnvironment.isSnapshotMode ? 240.0 : max(4.0, liveTrack?.durationSec ?? 0.0)
                ForEach(0..<5, id: \.self) { idx in
                    let sec = Int((totalSec * Double(idx) / 4.0).rounded())
                    Text(StudioRenderEnvironment.isSnapshotMode ? "\(idx):00" : String(format: "%d:%02d", sec / 60, sec % 60))
                        .studioFont(11)
                        .foregroundStyle(StudioColors.muted)
                    if idx < 4 { Spacer() }
                }
            }
        }
        .padding(16)
        .frame(height: 222)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(StudioColors.bg)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(StudioColors.line, lineWidth: 1)
        )
    }

    private func issueRow(_ title: String, _ desc: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Circle()
                .fill(StudioColors.amber)
                .frame(width: 8, height: 8)
                .padding(.top, 5)
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .studioFont(14, weight: .medium)
                    .foregroundStyle(StudioColors.ink)
                Text(desc)
                    .studioFont(12)
                    .foregroundStyle(StudioColors.muted)
            }
        }
    }
}
