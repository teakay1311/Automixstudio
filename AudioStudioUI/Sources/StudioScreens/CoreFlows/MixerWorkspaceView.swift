import SwiftUI
import StudioDesignSystem
import StudioFixtures

public struct MixerWorkspaceView: View {
    public var state: StudioUIState
    public var sidebarWidth: CGFloat

    @State private var mode = "Theo track"
    private let channels = ["Lead Vocal", "Backing Vocal", "Kick", "Snare", "Bass", "Guitar", "Piano", "FX Bus", "Master"]

    public init(state: StudioUIState, sidebarWidth: CGFloat = StudioMetrics.sidebarWidth) {
        self.state = state
        self.sidebarWidth = sidebarWidth
    }

    public var body: some View {
        StudioShellView(
            title: state.selectedProjectName,
            subtitle: StudioRenderEnvironment.isSnapshotMode ? "Đa track · 7 track · 48 kHz" : "\(state.liveTracks.count) track · \(state.liveProjectSampleRate) Hz",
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
                        Text("Mixer")
                            .studioFont(17, weight: .semibold)
                            .foregroundStyle(StudioColors.ink)
                        Text(StudioRenderEnvironment.isSnapshotMode ? "7 track riêng biệt · FX và Master Bus. Chọn FX để mở điều khiển chuyên sâu." : "\(state.liveTracks.count) track · " + state.t("chọn FX để mở thông số của đúng track."))
                            .studioFont(13)
                            .foregroundStyle(StudioColors.muted)
                    }
                    Spacer()
                    if !StudioRenderEnvironment.isSnapshotMode,let selected=state.liveTracks.first(where: { $0.id==state.liveSelectedTrackID }) {
                        StudioButton(state.t("Thêm plugin"), kind: .secondary, icon: .plus, height: 32) {
                            state.activePluginModal = .picker(targetName:selected.name, targetID:selected.id)
                        }
                    }
                    StudioPillTabs(labels: ["Theo track", "Theo bus"], active: mode) {
                        mode = $0
                    }
                }

                if StudioRenderEnvironment.isSnapshotMode {
                HStack(spacing: 8) {
                    ForEach(channels, id: \.self) { name in
                        let idx = channels.firstIndex(of: name) ?? 0
                        channelStrip(index: idx, name: name)
                    }
                }
                } else if state.liveTracks.isEmpty {
                    Text(state.t("Chưa có track. Nhập âm thanh để bắt đầu.")).studioFont(13)
                } else if mode == "Theo bus" {
                    let groupedBuses: [(name: String, tracks: [LiveTrackItem])] = {
                        let byRole = Dictionary(grouping: state.liveTracks) { tr -> String in
                            let r = tr.role.lowercased()
                            if r.contains("vocal") || r.contains("voice") { return "Vocal Bus" }
                            if r.contains("drum") || r.contains("kick") || r.contains("snare") { return "Drums Bus" }
                            if r.contains("bass") { return "Bass Bus" }
                            return "Music Bus"
                        }
                        return byRole.keys.sorted().map { ($0, byRole[$0] ?? []) }
                    }()
                    ScrollView(.horizontal) {
                        HStack(alignment: .top, spacing: 12) {
                            ForEach(groupedBuses, id: \.name) { bus in
                                VStack(alignment: .leading, spacing: 10) {
                                    Text(bus.name)
                                        .studioFont(14, weight: .semibold)
                                        .foregroundStyle(StudioColors.ink)
                                    Text("\(bus.tracks.count) track")
                                        .studioFont(12)
                                        .foregroundStyle(StudioColors.muted)
                                    Rectangle().fill(StudioColors.line).frame(height: 1)
                                    ForEach(bus.tracks) { tr in
                                        HStack {
                                            Text(tr.name)
                                                .studioFont(12)
                                                .foregroundStyle(StudioColors.ink)
                                                .lineLimit(1)
                                            Spacer()
                                            Text(String(format: "%.1f dB", tr.gainDb))
                                                .studioFont(11)
                                                .foregroundStyle(StudioColors.muted)
                                        }
                                    }
                                    Spacer()
                                    StudioButton(state.t("Mở Routing"), kind: .secondary, height: 30) {
                                        state.currentRoute = .tableOrDetail(.a129_routing_editor)
                                    }
                                }
                                .padding(14)
                                .frame(width: 210, height: 340, alignment: .topLeading)
                                .background(RoundedRectangle(cornerRadius: 7).fill(StudioColors.soft))
                                .overlay(RoundedRectangle(cornerRadius: 7).stroke(StudioColors.line, lineWidth: 1))
                            }
                            VStack(alignment: .leading, spacing: 10) {
                                Text("Master Bus")
                                    .studioFont(14, weight: .semibold)
                                    .foregroundStyle(StudioColors.ink)
                                Text(state.liveMasterBusID ?? "master")
                                    .studioFont(12)
                                    .foregroundStyle(StudioColors.muted)
                                Rectangle().fill(StudioColors.line).frame(height: 1)
                                let masterEffects = state.liveEffects.filter { $0.targetId == state.liveMasterBusID }
                                Text("\(masterEffects.count) hiệu ứng trên Master")
                                    .studioFont(12)
                                    .foregroundStyle(StudioColors.ink)
                                Spacer()
                                StudioButton(state.t("Thêm plugin Master"), kind: .secondary, icon: .plus, height: 30) {
                                    state.activePluginModal = .picker(targetName: "Master Bus", targetID: state.liveMasterBusID)
                                }
                                StudioButton("Mastering", kind: .primary, height: 30) {
                                    state.currentRoute = .mastering
                                }
                            }
                            .padding(14)
                            .frame(width: 220, height: 340, alignment: .topLeading)
                            .background(RoundedRectangle(cornerRadius: 7).fill(StudioColors.soft))
                            .overlay(RoundedRectangle(cornerRadius: 7).stroke(StudioColors.ink.opacity(0.25), lineWidth: 1))
                        }
                    }
                } else {
                    ScrollView(.horizontal) {
                        HStack(alignment:.top,spacing:12) {
                            ForEach(state.liveTracks) { track in LiveMixerChannel(state:state,track:track) }
                        }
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
                onSecondary: {
                    if StudioRenderEnvironment.isSnapshotMode {
                        state.dispatchMockAction("processing.preview")
                    } else {
                        state.dispatchAction("processing.preview")
                    }
                },
                onPrimary: { if StudioRenderEnvironment.isSnapshotMode { state.currentRoute = .results(stale:false) } else { state.dispatchAction("processing.start") } }
            )
        }
    }

    private func channelStrip(index: Int, name: String) -> some View {
        let defaultOffset = CGFloat((index % 4) * 20)
        let faderNormalized = state.trackFaderValues[name] ?? Double(1.0 - (57.0 + defaultOffset) / 210.0)
        let faderOffset = StudioRenderEnvironment.isSnapshotMode ? (57 + defaultOffset) : CGFloat((1.0 - faderNormalized) * 210.0)
        let meterFillHeight = CGFloat(160 - (index % 3) * 20)
        let panLabel = state.settingsSelectValues["pan.\(name)", default: "C"]
        let displayedDb = StudioRenderEnvironment.isSnapshotMode ? (-Double(index) * 0.9) : ((faderNormalized - 0.72) * 24.0)

        return VStack(spacing: 10) {
            Text(name)
                .studioFont(12, weight: .semibold)
                .foregroundStyle(StudioColors.ink)
                .lineLimit(1)

            StudioButton("FX", kind: .secondary, width: 99, height: 30) {
                state.pinnedArtboard = nil
                state.currentRoute = .trackInspector
            }

            Button {
                let nextPan = panLabel == "C" ? "L25" : (panLabel == "L25" ? "R25" : "C")
                state.settingsSelectValues["pan.\(name)"] = nextPan
                state.dispatchMockAction("mixer.pan", message: "\(name) Pan: \(nextPan)")
            } label: {
                VStack(spacing: 4) {
                    ZStack {
                        Circle()
                            .fill(StudioColors.bg)
                            .frame(width: 34, height: 34)
                            .overlay(Circle().stroke(StudioColors.line, lineWidth: 1))
                        Rectangle()
                            .fill(StudioColors.ink)
                            .frame(width: 2, height: 14)
                            .offset(y: -7)
                            .rotationEffect(.degrees(panLabel == "L25" ? -35 : (panLabel == "R25" ? 35 : 0)))
                    }
                    Text("Pan: \(panLabel)")
                        .studioFont(11)
                        .foregroundStyle(StudioColors.muted)
                }
            }
            .buttonStyle(.plain)

            HStack(spacing: 6) {
                let isMuted = state.trackMuteStates[name, default: false]
                let isSolo = state.trackSoloStates[name, default: false]
                StudioButton("M", kind: isMuted ? .danger : .secondary, width: 44, height: 28) {
                    state.trackMuteStates[name] = !isMuted
                    state.dispatchMockAction("mixer.mute", message: "\(name): \(!isMuted ? "Mute" : "Unmute")")
                }
                StudioButton("S", kind: isSolo ? .primary : .secondary, width: 44, height: 28) {
                    state.trackSoloStates[name] = !isSolo
                    state.dispatchMockAction("mixer.solo", message: "\(name): \(!isSolo ? "Solo" : "Unsolo")")
                }
            }

            HStack(spacing: 22) {
                ZStack(alignment: .top) {
                    RoundedRectangle(cornerRadius: 2.5)
                        .fill(StudioColors.line)
                        .frame(width: 5, height: 226)
                    RoundedRectangle(cornerRadius: 3)
                        .fill(StudioColors.bg)
                        .frame(width: 28, height: 16)
                        .overlay(
                            RoundedRectangle(cornerRadius: 3)
                                .stroke(StudioColors.faderKnobStroke, lineWidth: 1)
                        )
                        .offset(y: min(max(faderOffset, 0), 210))
                }
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { drag in
                            let norm = min(max(1.0 - Double(drag.location.y / 210.0), 0), 1)
                            state.trackFaderValues[name] = norm
                            if !StudioRenderEnvironment.isSnapshotMode,
                               let tid = state.liveTracks.first(where: { $0.name == name })?.id ?? state.liveTracks.first?.id {
                                let gainDb = (norm - 0.7) * 30.0
                                let clamped = max(-24.0, min(24.0, gainDb))
                                state.dispatchAction("track.setGain", payload: ["trackId": tid, "gainDb": String(format: "%.2f", clamped)])
                            }
                        }
                )

                ZStack(alignment: .bottom) {
                    RoundedRectangle(cornerRadius: 3)
                        .fill(StudioColors.line)
                        .frame(width: 8, height: 226)
                    RoundedRectangle(cornerRadius: 3)
                        .fill(StudioColors.meterFill)
                        .frame(width: 8, height: meterFillHeight)
                }
            }
            .frame(height: 226)

            Text(String(format: "%.1f dB", displayedDb))
                .studioFont(13, weight: .medium)
                .foregroundStyle(StudioColors.ink)

            StudioIcon(.lock, size: 17, color: StudioColors.muted)
        }
        .padding(.vertical, 14)
        .frame(maxWidth: .infinity)
        .frame(height: 538)
        .background(
            RoundedRectangle(cornerRadius: 7)
                .fill(StudioColors.soft)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 7)
                .stroke(StudioColors.line, lineWidth: 1)
        )
    }
}
