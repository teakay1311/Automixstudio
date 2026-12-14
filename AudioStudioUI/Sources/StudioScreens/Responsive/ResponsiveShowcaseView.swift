import SwiftUI
import StudioDesignSystem
import StudioFixtures

public struct ResponsiveShowcaseView: View {
    public var state: StudioUIState
    public let artboard: ArtboardID

    private let tracks: [StudioTrackItem] = [
        .init(name: "Lead Vocal", role: "Giọng hát chính", seed: 1, isSparse: true),
        .init(name: "Backing Vocal", role: "Giọng bè", seed: 2),
        .init(name: "Kick", role: "Trống", seed: 3),
        .init(name: "Snare", role: "Trống", seed: 4),
        .init(name: "Bass", role: "Bass", seed: 5),
        .init(name: "Guitar", role: "Guitar", seed: 6),
        .init(name: "Piano", role: "Keys", seed: 7)
    ]

    public init(state: StudioUIState, artboard: ArtboardID) {
        self.state = state
        self.artboard = artboard
    }

    private var isSettings: Bool {
        artboard == .a119_responsive_1024_settings || artboard == .a121_responsive_1280_settings
    }

    private var canvasSize: CGSize { artboard.canvasSize }

    private var sideWidth: CGFloat {
        canvasSize.width <= 1100 ? StudioMetrics.sidebarRailWidth : StudioMetrics.sidebarWidth1280
    }

    public var body: some View {
        StudioShellView(
            title: isSettings ? "Cài đặt" : "Summer Night",
            subtitle: isSettings ? "Lưu tự động" : "Đa track · 7 track · 48 kHz",
            headerMode: isSettings ? .settings(activeTab: .models, compactAudioLabel: true) : .project(activeTab: .overview, isLocked: false),
            sidebarWidth: sideWidth,
            sidebarSelection: isSettings ? .settings : .project("Summer Night"),
            horizontalPadding: 20,
            showAddFile: !(artboard == .a118_responsive_1024 || artboard == .a120_responsive_1280),
            onSelectSidebar: { state.selectSidebar($0) },
            onToggleSidebar: { state.isSidebarCollapsed.toggle() },
            onSelectProjectTab: { state.selectProjectTab($0) },
            onSelectSettingsTab: { state.selectSettingsTab($0) }
        ) {
            if isSettings {
                VStack(alignment: .leading, spacing: 14) {
                    HStack {
                        Text("Thư viện model AI")
                            .studioFont(18, weight: .semibold)
                            .foregroundStyle(StudioColors.ink)
                        Spacer()
                        StudioButton("Tải bộ khuyến nghị", kind: .primary, width: 190, height: 34) {
                            state.activeDialog = .a39_model_download
                        }
                    }
                    VStack(spacing: 0) {
                        ForEach([
                            ("HTDemucs MLX", "Tách 4 stem · 160 MiB · MLX", "Chi tiết"),
                            ("Mel-Band RoFormer", "Tách giọng hát · 64 MiB · MLX", "Tải xuống"),
                            ("BS-RoFormer-SW", "Tách nâng cao · 667 MiB · MLX", "Tải xuống"),
                            ("YAMNet Lite", "Phân loại · 4 MB · LiteRT", "Chi tiết"),
                            ("Basic Pitch", "Nhận diện nốt · Core ML", "Tải xuống")
                        ], id: \.0) { name, desc, act in
                            Rectangle().fill(StudioColors.line).frame(height: 1)
                            HStack {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(name).studioFont(14, weight: .medium).foregroundStyle(StudioColors.ink)
                                    Text(desc).studioFont(12).foregroundStyle(StudioColors.muted)
                                }
                                Spacer()
                                StudioButton(act, kind: .secondary, width: 125, height: 32) {
                                    state.activeDialog = act == "Tải xuống" ? .a39_model_download : .a43_model_detail
                                }
                            }
                            .frame(height: 68)
                        }
                    }
                    Text("Cuộn để xem các model còn lại · thông số minh họa")
                        .studioFont(12)
                        .foregroundStyle(StudioColors.muted)
                        .padding(.top, 8)
                }
            } else {
                VStack(alignment: .leading, spacing: 14) {
                    HStack {
                        Text("Mix & Master   ▾     Thông minh   ▾     Tự động   ▾")
                            .studioFont(13)
                            .foregroundStyle(StudioColors.ink)
                        Spacer()
                        StudioButton("Tùy chỉnh", kind: .secondary, width: 98, height: 32) {
                            state.activeDialog = .a33_advanced_processing
                        }
                    }
                    .padding(.horizontal, 12)
                    .frame(height: 48)
                    .background(RoundedRectangle(cornerRadius: 7).fill(StudioColors.soft))

                    Text("Nguồn âm thanh")
                        .studioFont(15, weight: .semibold)
                        .foregroundStyle(StudioColors.ink)

                    VStack(spacing: 0) {
                        ForEach(tracks) { t in
                            Rectangle().fill(StudioColors.line).frame(height: 1)
                            HStack(spacing: 12) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(t.name).studioFont(13, weight: .medium).foregroundStyle(StudioColors.ink)
                                    Text(t.role).studioFont(10).foregroundStyle(StudioColors.muted)
                                }
                                .frame(width: 150, alignment: .leading)
                                StudioWaveformView(seed: t.seed, color: StudioColors.waveDefault)
                                    .frame(height: 36)
                                Text("M  S").studioFont(11).foregroundStyle(StudioColors.muted)
                            }
                            .frame(height: 48)
                        }
                    }

                    if canvasSize.height > 760 {
                        StudioNoticeBanner(title: "Phân tích thông minh", body: "Giảm masking và cân bằng dynamics khi cần.", kind: .info)
                    }
                }
            }
        } footer: {
            if !isSettings {
                let compactFooter = artboard == .a118_responsive_1024 || artboard == .a120_responsive_1280
                StudioTransportFooter(
                    primaryTitle: "Tự động Mix & Master",
                    isPlaying: state.isPlaying,
                    seekProgress: StudioRenderEnvironment.isSnapshotMode ? 0.33 : state.livePlayheadProgress,
                    timeLabel: StudioRenderEnvironment.isSnapshotMode ? "01:24 / 04:12" : state.liveTimeLabel ?? "00:00 / 00:00",
                    showSeekBar: !compactFooter,
                    primaryWidth: compactFooter ? 205 : 240,
                    onTogglePlay: { state.togglePlayback() },
                    onSeek: { state.seekPlayback(to: $0) }
                )
            }
        }
    }
}
