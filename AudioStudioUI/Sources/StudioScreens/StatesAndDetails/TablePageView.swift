import SwiftUI
import StudioDesignSystem
import StudioFixtures

public struct TablePageView: View {
    public var state: StudioUIState
    public let spec: TablePageSpec
    public var sidebarWidth: CGFloat
    @State private var selectedTaskLabel: String = "Mix & Master"

    public init(state: StudioUIState, spec: TablePageSpec, sidebarWidth: CGFloat = StudioMetrics.sidebarWidth) {
        self.state = state
        self.spec = spec
        self.sidebarWidth = sidebarWidth
    }

    private static let taskMapping: [String: String] = [
        "Mix & Master": "mix_master",
        "Chỉ Mixing": "mix_only",
        "Chỉ Mastering": "master_only",
        "Chỉ phục hồi": "restore_only",
        "Chỉ tách nhạc": "separate_only",
    ]

    public var body: some View {
        let projectSubtitle = StudioRenderEnvironment.isSnapshotMode
            ? "Beat + Vocal · 2 track · 48 kHz · Đã lưu"
            : "\(state.liveTracks.count) track · \(state.liveProjectSampleRate / 1000) kHz · Đã lưu"
        StudioShellView(
            title: state.selectedProjectName,
            subtitle: projectSubtitle,
            headerMode: .project(activeTab: .overview, isLocked: false),
            sidebarWidth: sidebarWidth,
            sidebarSelection: .project(state.selectedProjectName),
            unreadNotifications: state.unreadNotifications,
            onSelectSidebar: { state.selectSidebar($0) },
            onToggleSidebar: { state.isSidebarCollapsed.toggle() },
            onOpenNotifications: { state.currentRoute = .tableOrDetail(.a124_notification_center) },
            onSelectProjectTab: { state.selectProjectTab($0) }
        ) {
            VStack(alignment: .leading, spacing: 14) {
                Text(spec.title)
                    .studioFont(17, weight: .semibold)
                    .foregroundStyle(StudioColors.ink)
                Text(spec.subtitle)
                    .studioFont(13)
                    .foregroundStyle(StudioColors.muted)

                VStack(spacing: 0) {
                    if !StudioRenderEnvironment.isSnapshotMode && spec.id == .a93_presets {
                        LivePresetRows(state:state)
                    } else {
                    ForEach(spec.rows) { row in
                        Rectangle().fill(StudioColors.line).frame(height: 1)
                        HStack {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(row.label)
                                    .studioFont(14, weight: .medium)
                                    .foregroundStyle(StudioColors.ink)
                                Text(row.detail)
                                    .studioFont(12)
                                    .foregroundStyle(StudioColors.muted)
                            }
                            Spacer()
                            let isSelected = !StudioRenderEnvironment.isSnapshotMode && spec.id == .a92_processing_modes && selectedTaskLabel == row.label
                            StudioButton(isSelected ? "Đang chọn" : row.action, kind: isSelected ? .primary : .secondary, width: 172, height: 34) {
                                if StudioRenderEnvironment.isSnapshotMode {
                                    state.dispatchMockAction("table.select", message: "\(row.label): \(row.action)")
                                } else if spec.id == .a92_processing_modes {
                                    selectedTaskLabel = row.label
                                } else {
                                    state.dispatchMockAction("table.select", message: "\(row.label): \(row.action)")
                                }
                            }
                        }
                        .frame(height: 71)
                    }
                    }
                    Rectangle().fill(StudioColors.line).frame(height: 1)
                }
            }
        } footer: {
            StudioTransportFooter(
                primaryTitle: spec.primaryAction,
                isPlaying: state.isPlaying,
                seekProgress: StudioRenderEnvironment.isSnapshotMode ? 0.33 : state.livePlayheadProgress,
                timeLabel: StudioRenderEnvironment.isSnapshotMode ? "01:24 / 04:12" : state.liveTimeLabel ?? "00:00 / 00:00",
                onTogglePlay: { state.togglePlayback() },
                onSeek: { state.seekPlayback(to: $0) },
                onPrimary: {
                    if !StudioRenderEnvironment.isSnapshotMode && spec.id == .a93_presets {
                        state.dispatchAction("processing.start")
                    } else if !StudioRenderEnvironment.isSnapshotMode && spec.id == .a92_processing_modes {
                        let taskCode = Self.taskMapping[selectedTaskLabel] ?? "mix_master"
                        state.dispatchAction("intent.apply", payload: ["task": taskCode])
                    } else {
                        state.currentRoute = .overview(StudioRenderEnvironment.isSnapshotMode ? .a02_beat_vocal : state.liveOverviewVariant)
                    }
                }
            )
        }
        .onAppear {
            guard !StudioRenderEnvironment.isSnapshotMode, spec.id == .a92_processing_modes,
                  let raw = state.liveIntentDraftJSON,
                  let intent = try? JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any],
                  let code = intent["task"] as? String, let label = Self.taskMapping.first(where: { $0.value == code })?.key else { return }
            selectedTaskLabel = label
        }
    }
}
