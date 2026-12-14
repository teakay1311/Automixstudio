import SwiftUI
import StudioDesignSystem
import StudioFixtures

public struct TimelineWorkspaceView: View {
    public var state: StudioUIState
    public var sidebarWidth: CGFloat

    @State private var activePill = "Timeline"
    @State private var rowHeightMode: Int = 1 // 0 compact, 1 normal, 2 tall
    @State private var zoomLevel: Double = 1.0
    @State private var selectionEnabled: Bool = true
    private let tracks: [(String, String, Int)] = [
        ("Lead Vocal", "Giọng hát chính", 3),
        ("Backing Vocal", "Giọng bè", 4),
        ("Kick", "Trống", 5),
        ("Snare", "Trống", 6),
        ("Bass", "Bass", 7),
        ("Guitar", "Guitar", 8),
        ("Piano", "Keys", 9)
    ]

    public init(state: StudioUIState, sidebarWidth: CGFloat = StudioMetrics.sidebarWidth) {
        self.state = state
        self.sidebarWidth = sidebarWidth
    }

    public var body: some View {
        let liveRows: [(id: String, name: String, role: String, seed: Int, peaks: [Double]?, offset: String)] = {
            if StudioRenderEnvironment.isSnapshotMode {
                return tracks.map { ($0.0, $0.0, $0.1, $0.2, nil, "0") }
            }
            return state.liveTracks.enumerated().map { idx, tr in
                (tr.id, tr.name, "\(tr.role) · \(tr.sampleRate / 1000) kHz", idx + 1, tr.waveformPeaks.isEmpty ? nil : tr.waveformPeaks, tr.offsetText(rate: state.liveProjectSampleRate))
            }
        }()
        let subtitleText = StudioRenderEnvironment.isSnapshotMode
            ? "Đa track · 7 track · 48 kHz"
            : "Đa track · \(liveRows.count) track · \(state.liveProjectSampleRate / 1000) kHz"
        StudioShellView(
            title: state.selectedProjectName,
            subtitle: subtitleText,
            headerMode: .project(activeTab: .overview, isLocked: false),
            sidebarWidth: sidebarWidth,
            sidebarSelection: .project(state.selectedProjectName),
            unreadNotifications: state.unreadNotifications,
            onSelectSidebar: { state.selectSidebar($0) },
            onToggleSidebar: { state.isSidebarCollapsed.toggle() },
            onOpenNotifications: { state.currentRoute = .tableOrDetail(.a124_notification_center) },
            onSelectProjectTab: { state.selectProjectTab($0) },
            onAddFile: { state.requestImportAudio() }
        ) {
            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 10) {
                    StudioPillTabs(labels: ["Timeline", "Danh sách", "Automation"], active: activePill) {
                        activePill = $0
                        if !StudioRenderEnvironment.isSnapshotMode {
                            if $0 == "Danh sách" {
                                state.currentRoute = .overview(state.liveOverviewVariant)
                            } else if $0 == "Automation" {
                                state.currentRoute = .effectEditor(.a16_automation)
                            }
                        }
                    }
                    Spacer()
                    let totalDuration = max(1.0, state.liveTracks.map(\.durationSec).max() ?? 240.0)
                    StudioButton("Vùng chọn", kind: (!StudioRenderEnvironment.isSnapshotMode && selectionEnabled && state.liveSelectionStartSec != nil) ? .primary : .secondary, width: 113, height: 32) {
                        if StudioRenderEnvironment.isSnapshotMode {
                            state.dispatchMockAction("timeline.selection", message: "Chế độ vùng chọn")
                        } else {
                            selectionEnabled.toggle()
                            if selectionEnabled && state.liveSelectionStartSec == nil {
                                let start = (totalDuration * 0.2).rounded()
                                let end = min(totalDuration, start + min(15.0, totalDuration * 0.25))
                                state.liveSelectionStartSec = start
                                state.liveSelectionEndSec = end
                                state.dispatchAction("timeline.setSelection", payload: ["startSec": String(format: "%.3f", start), "endSec": String(format: "%.3f", end)])
                            } else if !selectionEnabled {
                                state.liveSelectionStartSec = nil
                                state.liveSelectionEndSec = nil
                                state.dispatchAction("timeline.clearSelection")
                            }
                        }
                    }
                    StudioButton("Offset", kind: .secondary, width: 113, height: 32) {
                        state.activeDialog = .a32_timeline_offset
                    }
                    StudioButton("Chiều cao", kind: .secondary, width: 118, height: 32) {
                        if StudioRenderEnvironment.isSnapshotMode {
                            state.dispatchMockAction("timeline.trackHeight", message: "Đã đổi chiều cao track")
                        } else {
                            rowHeightMode = (rowHeightMode + 1) % 3
                        }
                    }
                    StudioButton(StudioRenderEnvironment.isSnapshotMode ? "−  Zoom  +" : String(format: "Zoom %.0f%%", zoomLevel * 100), kind: .secondary, width: 136, height: 32) {
                        if StudioRenderEnvironment.isSnapshotMode {
                            state.dispatchMockAction("timeline.zoom", message: "Đã điều chỉnh mức thu phóng timeline")
                        } else {
                            zoomLevel = zoomLevel >= 2.0 ? 1.0 : zoomLevel + 0.5
                        }
                    }
                }

                let maxDurationSec = StudioRenderEnvironment.isSnapshotMode ? 240.0 : max(8.0, state.liveTracks.map(\.durationSec).max() ?? 240.0)
                let visibleDurationSec = maxDurationSec / max(1.0, zoomLevel)
                let cardHeight: CGFloat = StudioRenderEnvironment.isSnapshotMode ? 66 : (rowHeightMode == 0 ? 48 : (rowHeightMode == 2 ? 88 : 66))
                let waveHeight: CGFloat = max(36, cardHeight - 10)

                HStack(spacing: 18) {
                    Text("Track · vị trí bắt đầu")
                        .studioFont(12)
                        .foregroundStyle(StudioColors.muted)
                        .frame(width: 220, alignment: .leading)
                    HStack {
                        ForEach(0..<9, id: \.self) { i in
                            let tickSec = Int((visibleDurationSec * Double(i) / 8.0).rounded())
                            Text(StudioRenderEnvironment.isSnapshotMode ? "\(i / 2):\((i % 2) * 30 == 0 ? "00" : "30")" : String(format: "%d:%02d", tickSec / 60, tickSec % 60))
                                .studioFont(11)
                                .foregroundStyle(StudioColors.muted)
                            if i < 8 { Spacer() }
                        }
                    }
                }

                ZStack(alignment: .topLeading) {
                    VStack(spacing: 6) {
                        ForEach(liveRows, id: \.id) { t in
                            let isSparse = t.seed <= 2
                            let isSelected = !StudioRenderEnvironment.isSnapshotMode && state.liveSelectedTrackID == t.id
                            HStack(spacing: 18) {
                                Button {
                                    if !StudioRenderEnvironment.isSnapshotMode { state.liveSelectedTrackID = t.id }
                                } label: {
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(t.name)
                                            .studioFont(14, weight: .medium)
                                            .foregroundStyle(StudioColors.ink)
                                        Text("\(t.role) · M  S · \(t.offset) ms")
                                            .studioFont(11)
                                            .foregroundStyle(StudioColors.muted)
                                    }
                                    .padding(.horizontal, 12)
                                    .frame(width: 220, height: cardHeight, alignment: .leading)
                                    .background(RoundedRectangle(cornerRadius: 6).fill(isSelected ? StudioColors.pluginSide : StudioColors.soft))
                                }
                                .buttonStyle(.plain)

                                ZStack {
                                    RoundedRectangle(cornerRadius: 4)
                                        .fill(StudioColors.waveTrackBg)
                                    StudioWaveformView(seed: t.seed, color: StudioColors.waveDefault, isSparse: isSparse, peaks: t.peaks)
                                        .padding(.horizontal, 5)
                                        .padding(.vertical, 4)
                                }
                                .frame(height: waveHeight)
                            }
                        }
                    }

                    // Selection range highlight
                    if StudioRenderEnvironment.isSnapshotMode || (selectionEnabled && state.liveSelectionStartSec != nil && state.liveSelectionEndSec != nil) {
                        HStack(spacing: 0) {
                            Spacer().frame(width: 532)
                            Rectangle()
                                .fill(StudioColors.selectionOverlay)
                                .frame(width: 135, height: 500)
                                .overlay(
                                    HStack {
                                        Rectangle().fill(StudioColors.ink).frame(width: 1)
                                        Spacer()
                                        Rectangle().fill(StudioColors.ink).frame(width: 1)
                                    }
                                )
                            Spacer()
                        }
                    }
                }

                let selectionLabel: String = {
                    if StudioRenderEnvironment.isSnapshotMode {
                        return "Vùng chọn: 01:18 – 01:36 · 18 giây"
                    }
                    guard let s = state.liveSelectionStartSec, let e = state.liveSelectionEndSec, e > s else {
                        return state.t("Chưa chọn vùng thời gian")
                    }
                    let fmt: (Double) -> String = { sec in
                        let total = max(0, Int(sec.rounded()))
                        return String(format: "%02d:%02d", total / 60, total % 60)
                    }
                    return "Vùng chọn: \(fmt(s)) – \(fmt(e)) · \(Int((e - s).rounded())) giây"
                }()

                HStack {
                    Text(selectionLabel)
                        .studioFont(13)
                        .foregroundStyle(StudioColors.muted)
                    Spacer()
                    StudioButton("Đặt điểm bắt đầu", kind: .secondary, width: 166, height: 36) {
                        if StudioRenderEnvironment.isSnapshotMode {
                            state.dispatchMockAction("timeline.setStart", message: "Đã đặt điểm bắt đầu vùng chọn")
                        } else {
                            // The ruler may have visual padding; it is not playable duration.
                            let projectDuration = state.liveTracks.map(\.durationSec).max() ?? 0
                            let curSec = state.livePlayheadProgress * projectDuration
                            let endSec = min(projectDuration, curSec + min(15.0, projectDuration * 0.25))
                            let rate = Double(max(1, state.liveProjectSampleRate))
                            guard let first = Int64(exactly: (curSec * rate).rounded()), first >= 0,
                                  let end = Int64(exactly: (endSec * rate).rounded()), end > first else {
                                state.toastMessage = StudioStrings.localizeError("playback.emptySelection", language: state.language)
                                return
                            }
                            selectionEnabled = true
                            state.liveSelectionStartSec = Double(first) / rate
                            state.liveSelectionEndSec = Double(end) / rate
                            state.dispatchAction("timeline.setSelection")
                        }
                    }
                    StudioButton("Xóa vùng chọn", kind: .secondary, width: 170, height: 36) {
                        if StudioRenderEnvironment.isSnapshotMode {
                            state.dispatchMockAction("timeline.clearSelection", message: "Đã xóa vùng chọn")
                        } else {
                            selectionEnabled = false
                            state.liveSelectionStartSec = nil
                            state.liveSelectionEndSec = nil
                            state.dispatchAction("timeline.clearSelection")
                        }
                    }
                }
            }
        } footer: {
            StudioTransportFooter(
                primaryTitle: "Tự động Mix & Master",
                secondaryTitle: "Nghe vùng chọn",
                isPlaying: state.isPlaying,
                seekProgress: StudioRenderEnvironment.isSnapshotMode ? 0.33 : state.livePlayheadProgress,
                timeLabel: StudioRenderEnvironment.isSnapshotMode ? "01:24 / 04:12" : state.liveTimeLabel ?? "00:00 / 00:00",
                onTogglePlay: { state.togglePlayback() },
                onSeek: { state.seekPlayback(to: $0) },
                onSecondary: {
                    if StudioRenderEnvironment.isSnapshotMode {
                        state.dispatchMockAction("playback.playSelection")
                    } else {
                        state.dispatchAction("playback.playSelection")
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
}
