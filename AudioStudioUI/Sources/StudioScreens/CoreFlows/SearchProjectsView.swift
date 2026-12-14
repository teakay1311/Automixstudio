import SwiftUI
import StudioDesignSystem
import StudioFixtures

public struct SearchProjectsView: View {
    @Environment(\.studioLanguage) private var lang
    public var state: StudioUIState
    public var sidebarWidth: CGFloat
    @State private var query = StudioRenderEnvironment.isSnapshotMode ? "vocal" : ""

    private let results = [
        "Vocal Demo 02",
        "Summer Night · Lead Vocal",
        "Acoustic Vocal Session"
    ]

    private var filteredResults: [StudioProjectItem] {
        let source = StudioRenderEnvironment.isSnapshotMode ? results.map { StudioProjectItem(id: $0, name: $0) } : state.liveProjects
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
        if StudioRenderEnvironment.isSnapshotMode || q.isEmpty {
            return source
        }
        return source.filter {
            $0.name.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current).contains(q)
        }
    }

    public init(state: StudioUIState, sidebarWidth: CGFloat = StudioMetrics.sidebarWidth) {
        self.state = state
        self.sidebarWidth = sidebarWidth
    }

    public var body: some View {
        StudioShellView(
            title: "Tìm kiếm dự án",
            subtitle: "",
            headerMode: .standalone,
            sidebarWidth: sidebarWidth,
            sidebarSelection: .search,
            unreadNotifications: state.unreadNotifications,
            onSelectSidebar: { state.selectSidebar($0) },
            onToggleSidebar: { state.isSidebarCollapsed.toggle() },
            onOpenNotifications: { state.currentRoute = .tableOrDetail(.a124_notification_center) }
        ) {
            VStack(alignment: .leading, spacing: 20) {
                StudioField(label: StudioStrings.t("Tìm kiếm", language: lang), value: $query, placeholder: "Nhập tên dự án…", isDropdown: false)

                Text(StudioStrings.t("Kết quả tìm kiếm", language: lang))
                    .studioFont(17, weight: .semibold)
                    .foregroundStyle(StudioColors.ink)

                VStack(spacing: 0) {
                    if filteredResults.isEmpty {
                        VStack(spacing: 10) {
                            Text(StudioStrings.t("Không có dự án phù hợp", language: lang))
                                .studioFont(15, weight: .medium)
                                .foregroundStyle(StudioColors.ink)
                            StudioButton(StudioStrings.t("Xóa bộ lọc", language: lang), kind: .secondary, width: 130, height: 32) {
                                query = ""
                            }
                        }
                        .frame(maxWidth: .infinity, minHeight: 140)
                    } else {
                        ForEach(filteredResults) { project in
                            Button {
                                state.selectSidebar(.project(project.id))
                            } label: {
                                HStack(spacing: 14) {
                                    StudioIcon(.folder, size: 22, color: StudioColors.muted)
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(project.name)
                                            .studioFont(15, weight: .medium)
                                            .foregroundStyle(StudioColors.ink)
                                        Text(StudioRenderEnvironment.isSnapshotMode ? "Dự án local · 2–12 track" : "Dự án local")
                                            .studioFont(12)
                                            .foregroundStyle(StudioColors.muted)
                                    }
                                    Spacer()
                                    StudioIcon(.chev, size: 19, color: StudioColors.muted)
                                }
                                .frame(height: 69)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)

                            Rectangle().fill(StudioColors.line).frame(height: 1)
                        }
                    }
                }
            }
        }
    }
}
