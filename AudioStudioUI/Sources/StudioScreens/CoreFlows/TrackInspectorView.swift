import SwiftUI
import StudioDesignSystem
import StudioFixtures

public struct TrackInspectorView: View {
    public var state: StudioUIState
    public var sidebarWidth: CGFloat

    private let cards: [(String, String, String, ArtboardID)] = [
        ("Phục hồi", "Noise, hum, click, clip", "Tự động", .a12_restoration),
        ("Pitch & timing", "Cao độ, offset, formant", "Tắt", .a13_pitch_timing),
        ("EQ & Dynamic EQ", "Tần số và cộng hưởng", "4 dải", .a10_eq),
        ("Dynamics", "Compressor, de-esser, gate", "Tự động", .a11_dynamics),
        ("Tone", "Saturation, transient", "Tắt", .a84_saturation),
        ("Không gian", "Reverb, delay, stereo", "Tự động", .a14_space_stereo),
        ("Routing", "Bus, masking, sidechain", "Tự động", .a15_routing_masking),
        ("Automation", "Gain và hiệu ứng theo đoạn", "Tự động", .a16_automation)
    ]

    public init(state: StudioUIState, sidebarWidth: CGFloat = StudioMetrics.sidebarWidth) {
        self.state = state
        self.sidebarWidth = sidebarWidth
    }

    public var body: some View {
        let activeTrack = StudioRenderEnvironment.isSnapshotMode
            ? nil
            : (state.liveTracks.first(where: { $0.id == state.liveSelectedTrackID }) ?? state.liveTracks.first)
        let trackTitle = activeTrack?.name ?? "Lead Vocal"
        let subtitleText = StudioRenderEnvironment.isSnapshotMode
            ? "Beat + Vocal · 2 track · 48 kHz · Đã lưu"
            : "\(trackTitle) · \(state.roleTitle(activeTrack?.role ?? "other")) · \((activeTrack?.sampleRate ?? state.liveProjectSampleRate) / 1000) kHz · \(state.t("Đã lưu"))"
        StudioShellView(
            title: state.selectedProjectName,
            subtitle: subtitleText,
            headerMode: .project(activeTab: .mixer, isLocked: false),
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
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("\(trackTitle) · \(state.t("Thông số track"))")
                            .studioFont(17, weight: .semibold)
                            .foregroundStyle(StudioColors.ink)
                        Text(activeTrack.map { String(format:state.t("Vai trò: %@ · Gain: %@ · Vấn đề: %@"),state.roleTitle($0.role),String(format: "%+.1f dB", $0.gainDb),$0.issues.isEmpty ? state.t("Không có") : $0.issues.joined(separator: ", ")) } ?? state.t("Chọn nhóm hiệu ứng để mở bảng điều khiển riêng."))
                            .studioFont(13)
                            .foregroundStyle(StudioColors.muted)
                    }
                    Spacer()
                    if !StudioRenderEnvironment.isSnapshotMode {
                        if let tr = activeTrack {
                            Menu(state.t("Vai trò") + ": " + state.roleTitle(tr.role)) {
                                ForEach(["lead_vocal", "backing_vocal", "beat", "drum_kit", "electric_bass", "electric_guitar", "keys", "other"], id: \.self) { role in
                                    Button(state.roleTitle(role)) {
                                        state.dispatchAction("track.setRole", payload: ["trackId": tr.id, "role": role])
                                    }
                                }
                            }
                            .frame(width: 150)
                        }
                        StudioButton("Thêm plugin ngoài", kind: .secondary, icon: .plus, height: 32) {
                            state.activePluginModal = .picker(targetName: trackTitle, targetID: activeTrack?.id)
                        }
                    }
                }

                StudioWaveformView(seed: 2, color: StudioColors.waveDefault, isSparse: true, peaks: activeTrack?.waveformPeaks)
                    .frame(height: 92)

                Rectangle()
                    .fill(StudioColors.line)
                    .frame(height: 1)

                LazyVGrid(columns: [GridItem(.flexible(), spacing: 20), GridItem(.flexible(), spacing: 20)], spacing: 14) {
                    ForEach(cards, id: \.0) { name, sub, mode, target in
                        HStack {
                            VStack(alignment: .leading, spacing: 6) {
                                Text(name)
                                    .studioFont(15, weight: .semibold)
                                    .foregroundStyle(StudioColors.ink)
                                Text(sub)
                                    .studioFont(12)
                                    .foregroundStyle(StudioColors.muted)
                            }
                            Spacer()
                            Text(StudioRenderEnvironment.isSnapshotMode ? mode : state.effectModeLabel(artboard:target,target:activeTrack?.id))
                                .studioFont(12)
                                .foregroundStyle(StudioColors.muted)
                                .padding(.trailing, 8)
                            StudioButton("Mở", kind: .secondary, width: 93, height: 34) {
                                state.pinnedArtboard = nil
                                state.currentRoute = .effectEditor(target)
                            }
                        }
                        .padding(.horizontal, 14)
                        .frame(height: 90)
                        .background(RoundedRectangle(cornerRadius: 8).fill(StudioColors.bg))
                        .overlay(RoundedRectangle(cornerRadius: 8).stroke(StudioColors.line, lineWidth: 1))
                    }
                }
            }
        } footer: {
            StudioTransportFooter(
                primaryTitle: "Tự động Mix & Master",
                secondaryTitle: "Nghe thử nhanh",
                isPlaying: state.isPlaying,
                seekProgress: StudioRenderEnvironment.isSnapshotMode ? 0.33 : state.livePlayheadProgress,
                timeLabel: StudioRenderEnvironment.isSnapshotMode ? "01:24 / 04:12" : state.liveTimeLabel ?? "00:00 / 00:00",
                onTogglePlay: { state.togglePlayback() },
                onSeek: { state.seekPlayback(to: $0) },
                onSecondary: { state.dispatchMockAction("processing.preview") },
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
