import SwiftUI
import StudioDesignSystem
import StudioFixtures

public struct HomeNewProjectView: View {
    @Environment(\.studioLanguage) private var lang
    public var state: StudioUIState
    public var sidebarWidth: CGFloat

    public init(state: StudioUIState, sidebarWidth: CGFloat = StudioMetrics.sidebarWidth) {
        self.state = state
        self.sidebarWidth = sidebarWidth
    }

    public var body: some View {
        StudioShellView(
            title: "Dự án mới",
            subtitle: "",
            headerMode: .standalone,
            sidebarWidth: sidebarWidth,
            sidebarSelection: .newProject,
            unreadNotifications: state.unreadNotifications,
            onSelectSidebar: { state.selectSidebar($0) },
            onToggleSidebar: { state.isSidebarCollapsed.toggle() },
            onOpenNotifications: { state.currentRoute = .tableOrDetail(.a124_notification_center) }
        ) {
            VStack(spacing: 0) {
                Spacer().frame(height: 64)

                Text(StudioStrings.t("Bạn muốn hoàn thiện bài nhạc nào?", language: lang))
                    .studioFont(32, weight: .semibold)
                    .foregroundStyle(StudioColors.ink)
                    .multilineTextAlignment(.center)
                    .padding(.bottom, 12)

                Text(StudioStrings.t("Mixing và mastering tự động ngay trên máy Mac.", language: lang))
                    .studioFont(15)
                    .foregroundStyle(StudioColors.muted)
                    .padding(.bottom, 30)

                VStack(spacing: 12) {
                    StudioIcon(.upload, size: 38, color: StudioColors.ink)
                    Text(StudioStrings.t("Kéo thả âm thanh vào đây", language: lang))
                        .studioFont(18, weight: .semibold)
                        .foregroundStyle(StudioColors.ink)
                    Text("WAV, FLAC, AIFF, MP3, M4A · Một hoặc nhiều file")
                        .studioFont(13)
                        .foregroundStyle(StudioColors.muted)
                    StudioButton(StudioStrings.t("Chọn file", language: lang), kind: .primary, icon: .folder, width: 176, height: 40) {
                        if !StudioRenderEnvironment.isSnapshotMode, let openImport = state.onRequestImportAudio {
                            openImport()
                        } else {
                            state.requestImportAudio()
                        }
                    }
                    .padding(.top, 4)
                }
                .frame(maxWidth: 784)
                .frame(height: 200)
                .background(
                    RoundedRectangle(cornerRadius: 14)
                        .fill(StudioColors.soft)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 14)
                        .stroke(StudioColors.line, lineWidth: 1)
                )
                .padding(.bottom, 24)

                HStack(spacing: 12) {
                    inputCard(state.t("Beat + Vocal"), state.t("Hòa trộn giọng hát"), target: .a02_beat_vocal)
                    inputCard(state.t("Đa track"), state.t("Mixing nhiều nhạc cụ"), target: .a03_multitrack)
                    inputCard(state.t("Bài nhạc hoàn chỉnh"), state.t("Mastering & phục hồi"), target: .a04_full_song)
                }
                .frame(maxWidth: 784)
                .padding(.bottom, 28)

                Text(state.t("Tự nhận diện đầu vào · Không cần thiết lập trước"))
                    .studioFont(13)
                    .foregroundStyle(StudioColors.muted)
            }
            .frame(maxWidth: .infinity)
        }
    }

    private func inputCard(_ title: String, _ desc: String, target: ArtboardID) -> some View {
        Button {
            state.pinnedArtboard = nil
            if !StudioRenderEnvironment.isSnapshotMode {
                let pType = target == .a03_multitrack ? "multitrack" : (target == .a04_full_song ? "full_song" : "beat_vocal")
                state.dispatchAction("project.create", payload: ["name": title, "type": pType])
            } else {
                state.currentRoute = .overview(target)
            }
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                Text(title)
                    .studioFont(15, weight: .semibold)
                    .foregroundStyle(StudioColors.ink)
                Text(desc)
                    .studioFont(12)
                    .foregroundStyle(StudioColors.muted)
            }
            .padding(.horizontal, 15)
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: 78)
            .background(
                RoundedRectangle(cornerRadius: 9)
                    .fill(StudioColors.bg)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 9)
                    .stroke(StudioColors.line, lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
    }
}
