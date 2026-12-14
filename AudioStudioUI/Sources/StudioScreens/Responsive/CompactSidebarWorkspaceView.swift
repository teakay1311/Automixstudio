import SwiftUI
import StudioDesignSystem
import StudioFixtures

public struct CompactSidebarWorkspaceView: View {
    public var state: StudioUIState

    private let tracks: [StudioTrackItem] = [
        .init(name: "Lead Vocal", role: "Giọng hát chính", seed: 1, isSparse: true),
        .init(name: "Backing Vocal", role: "Giọng bè", seed: 2),
        .init(name: "Kick", role: "Trống", seed: 3),
        .init(name: "Snare", role: "Trống", seed: 4),
        .init(name: "Bass", role: "Bass", seed: 5),
        .init(name: "Guitar", role: "Guitar", seed: 6),
        .init(name: "Piano", role: "Keys", seed: 7)
    ]

    public init(state: StudioUIState) {
        self.state = state
    }

    public var body: some View {
        StudioShellView(
            title: "Summer Night",
            subtitle: "Đa track · 7 track · 48 kHz",
            headerMode: .project(activeTab: .overview, isLocked: false),
            sidebarWidth: StudioMetrics.sidebarCompactWidth,
            sidebarSelection: .project("Summer Night"),
            horizontalPadding: 24,
            onSelectSidebar: { state.selectSidebar($0) },
            onToggleSidebar: { state.isSidebarCollapsed.toggle() },
            onSelectProjectTab: { state.selectProjectTab($0) }
        ) {
            VStack(alignment: .leading, spacing: 18) {
                StudioConfigBar(items: [
                    .init(label: "Chế độ", value: "Thông minh"),
                    .init(label: "Phong cách", value: "Tự động"),
                    .init(label: "Âm lượng", value: "Tự động")
                ])
                Text("Nguồn âm thanh")
                    .studioFont(17, weight: .semibold)
                    .foregroundStyle(StudioColors.ink)
                StudioTrackListView(items: tracks, rowHeight: 60)
            }
        } footer: {
            StudioTransportFooter(
                primaryTitle: "Tự động Mix & Master",
                isPlaying: state.isPlaying,
                seekProgress: StudioRenderEnvironment.isSnapshotMode ? 0.33 : state.livePlayheadProgress,
                timeLabel: StudioRenderEnvironment.isSnapshotMode ? "01:24 / 04:12" : state.liveTimeLabel ?? "00:00 / 00:00",
                onTogglePlay: { state.togglePlayback() },
                onSeek: { state.seekPlayback(to: $0) }
            )
        }
    }
}
