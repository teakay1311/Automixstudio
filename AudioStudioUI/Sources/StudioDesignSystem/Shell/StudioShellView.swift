import SwiftUI

public struct StudioShellView<Content: View, Footer: View>: View {
    @Environment(\.studioActiveProject) private var activeProject
    public let title: String
    public let subtitle: String
    public let headerMode: StudioHeaderMode
    public let sidebarWidth: CGFloat
    public let sidebarSelection: StudioSidebarSelection
    public let pluginStyle: Bool
    public let unreadNotifications: Int
    public let horizontalPadding: CGFloat
    public let showAddFile: Bool
    public var onSelectSidebar: ((StudioSidebarSelection) -> Void)?
    public var onToggleSidebar: (() -> Void)?
    public var onOpenNotifications: (() -> Void)?
    public var onSelectProjectTab: ((StudioProjectTab) -> Void)?
    public var onSelectSettingsTab: ((StudioSettingsTab) -> Void)?
    public var onAddFile: (() -> Void)?
    public var onMoreMenu: (() -> Void)?
    @ViewBuilder public let content: () -> Content
    @ViewBuilder public let footer: () -> Footer

    public init(
        title: String = "Summer Night",
        subtitle: String = "Beat + Vocal · 2 track · 48 kHz · Đã lưu",
        headerMode: StudioHeaderMode = .project(activeTab: .overview, isLocked: false),
        sidebarWidth: CGFloat = StudioMetrics.sidebarWidth,
        sidebarSelection: StudioSidebarSelection = .project("Summer Night"),
        pluginStyle: Bool = false,
        unreadNotifications: Int = 0,
        horizontalPadding: CGFloat? = nil,
        showAddFile: Bool = true,
        onSelectSidebar: ((StudioSidebarSelection) -> Void)? = nil,
        onToggleSidebar: (() -> Void)? = nil,
        onOpenNotifications: (() -> Void)? = nil,
        onSelectProjectTab: ((StudioProjectTab) -> Void)? = nil,
        onSelectSettingsTab: ((StudioSettingsTab) -> Void)? = nil,
        onAddFile: (() -> Void)? = nil,
        onMoreMenu: (() -> Void)? = nil,
        @ViewBuilder content: @escaping () -> Content,
        @ViewBuilder footer: @escaping () -> Footer = { EmptyView() }
    ) {
        self.title = title
        self.subtitle = subtitle
        self.headerMode = headerMode
        self.sidebarWidth = sidebarWidth
        self.sidebarSelection = sidebarSelection
        self.pluginStyle = pluginStyle
        self.unreadNotifications = unreadNotifications
        self.horizontalPadding = horizontalPadding ?? (pluginStyle ? StudioMetrics.pluginHorizontalPadding : StudioMetrics.contentHorizontalPadding)
        self.showAddFile = showAddFile
        self.onSelectSidebar = onSelectSidebar
        self.onToggleSidebar = onToggleSidebar
        self.onOpenNotifications = onOpenNotifications
        self.onSelectProjectTab = onSelectProjectTab
        self.onSelectSettingsTab = onSelectSettingsTab
        self.onAddFile = onAddFile
        self.onMoreMenu = onMoreMenu
        self.content = content
        self.footer = footer
    }

    private var liveTitle: String {
        if !StudioRenderEnvironment.isSnapshotMode, case .project = headerMode { return activeProject?.name ?? title }
        return title
    }

    public var body: some View {
        HStack(spacing: 0) {
            if sidebarWidth > 0 {
                StudioSidebarView(
                    width: sidebarWidth,
                    selection: sidebarSelection,
                    pluginStyle: pluginStyle,
                    unreadNotifications: unreadNotifications,
                    onSelect: onSelectSidebar,
                    onToggleCollapse: onToggleSidebar,
                    onOpenNotifications: onOpenNotifications
                )
            }

            VStack(spacing: 0) {
                StudioHeaderView(
                    title: liveTitle,
                    subtitle: subtitle,
                    mode: headerMode,
                    horizontalPadding: horizontalPadding,
                    showAddFile: showAddFile,
                    onSelectProjectTab: onSelectProjectTab,
                    onSelectSettingsTab: onSelectSettingsTab,
                    onAddFile: onAddFile,
                    onMoreMenu: onMoreMenu
                )

                if StudioRenderEnvironment.isSnapshotMode {
                    VStack(alignment: .leading, spacing: 0) {
                        content()
                            .padding(.horizontal, horizontalPadding)
                            .padding(.vertical, 18)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Spacer(minLength: 0)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .clipped()
                    .background(StudioColors.bg)
                } else {
                    ScrollView(.vertical, showsIndicators: true) {
                        content()
                            .padding(.horizontal, horizontalPadding)
                            .padding(.vertical, 18)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(StudioColors.bg)
                }

                footer()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(StudioColors.bg)
        }
        .background(StudioColors.bg)
    }
}
