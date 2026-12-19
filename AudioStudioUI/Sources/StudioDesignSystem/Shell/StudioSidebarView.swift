import SwiftUI

public enum StudioSidebarSelection: Hashable, Sendable {
    case newProject
    case search
    case queue
    case project(String)
    case settings
}

public struct StudioSidebarView: View {
    @Environment(\.studioLanguage) private var lang
    @Environment(\.studioProjects) private var projects
    @Environment(\.studioActiveProject) private var activeProject
    public let width: CGFloat
    public let selection: StudioSidebarSelection
    public let pluginStyle: Bool
    public let unreadNotifications: Int
    public var onSelect: ((StudioSidebarSelection) -> Void)?
    public var onToggleCollapse: (() -> Void)?
    public var onOpenNotifications: (() -> Void)?

    public init(
        width: CGFloat = StudioMetrics.sidebarWidth,
        selection: StudioSidebarSelection = .project("Summer Night"),
        pluginStyle: Bool = false,
        unreadNotifications: Int = 0,
        onSelect: ((StudioSidebarSelection) -> Void)? = nil,
        onToggleCollapse: (() -> Void)? = nil,
        onOpenNotifications: (() -> Void)? = nil
    ) {
        self.width = width
        self.selection = selection
        self.pluginStyle = pluginStyle
        self.unreadNotifications = unreadNotifications
        self.onSelect = onSelect
        self.onToggleCollapse = onToggleCollapse
        self.onOpenNotifications = onOpenNotifications
    }

    private var isRail: Bool { width <= 80 }
    private var bgColor: Color { pluginStyle ? StudioColors.pluginSide : StudioColors.side }
    private var lineColor: Color { pluginStyle ? StudioColors.pluginLine : StudioColors.line }
    private var hoverColor: Color { pluginStyle ? StudioColors.pluginHover : StudioColors.hover }
    private var dotColor: Color { pluginStyle ? StudioColors.pluginDotGreen : StudioColors.green }

    public var body: some View {
        HStack(spacing: 0) {
            if isRail {
                railContent
            } else {
                fullContent
            }
            Rectangle()
                .fill(lineColor)
                .frame(width: 1)
        }
        .frame(width: width)
        .background(bgColor)
    }

    private var railContent: some View {
        VStack(spacing: 0) {
            if StudioRenderEnvironment.isSnapshotMode {
                HStack(spacing: 6) {
                    Circle().fill(StudioColors.trafficRed).frame(width: 9, height: 9)
                    Circle().fill(StudioColors.trafficYellow).frame(width: 9, height: 9)
                    Circle().fill(StudioColors.trafficGreen).frame(width: 9, height: 9)
                }
                .padding(.top, 14)
                .padding(.bottom, 22)
            } else {
                Spacer().frame(height: 36)
            }

            VStack(spacing: 22) {
                Button { onToggleCollapse?() } label: {
                    StudioIcon(.panel, size: 21, color: StudioColors.ink)
                }
                .buttonStyle(.plain)
                .help(StudioStrings.t("Mở rộng sidebar", language: lang))

                Button { onSelect?(.newProject) } label: {
                    StudioIcon(.plus, size: 21, color: StudioColors.ink)
                }
                .buttonStyle(.plain)
                .help(StudioStrings.t("Dự án mới", language: lang))

                Button { onSelect?(.search) } label: {
                    StudioIcon(.search, size: 21, color: StudioColors.ink)
                }
                .buttonStyle(.plain)
                .help(StudioStrings.t("Tìm kiếm dự án", language: lang))

                Button { onSelect?(.queue) } label: {
                    StudioIcon(.queue, size: 21, color: StudioColors.ink)
                }
                .buttonStyle(.plain)
                .help(StudioStrings.t("Hàng đợi xử lý", language: lang))

                Button { if let project = StudioRenderEnvironment.isSnapshotMode ? StudioProjectItem(id: "Summer Night", name: "Summer Night") : (activeProject ?? projects.first) { onSelect?(.project(project.id)) } } label: {
                    StudioIcon(.folder, size: 21, color: StudioColors.ink)
                }
                .buttonStyle(.plain)
                .help(StudioRenderEnvironment.isSnapshotMode ? "Summer Night" : (activeProject?.name ?? "Dự án"))
            }

            Spacer()

            Button { onSelect?(.settings) } label: {
                StudioIcon(.settings, size: 21, color: StudioColors.ink)
            }
            .buttonStyle(.plain)
            .help(StudioStrings.t("Cài đặt", language: lang))
            .padding(.bottom, 20)
        }
        .frame(maxWidth: .infinity)
    }

    private var fullContent: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                if StudioRenderEnvironment.isSnapshotMode {
                    HStack(spacing: 6) {
                        Circle().fill(StudioColors.trafficRed).frame(width: 12, height: 12)
                        Circle().fill(StudioColors.trafficYellow).frame(width: 12, height: 12)
                        Circle().fill(StudioColors.trafficGreen).frame(width: 12, height: 12)
                    }
                }
                Spacer()
                Button { onToggleCollapse?() } label: {
                    StudioIcon(.panel, size: 19, color: StudioColors.muted)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(StudioStrings.t("Thu gọn thanh bên", language: lang))
            }
            .padding(.horizontal, 14)
            .padding(.top, 14)
            .padding(.bottom, 24)

            HStack(spacing: 10) {
                StudioIcon(.audio, size: 25, color: StudioColors.ink)
                Text("Audio Studio")
                    .studioFont(pluginStyle ? 19 : 18, weight: .semibold)
                    .foregroundStyle(StudioColors.ink)
            }
            .padding(.horizontal, 18)
            .padding(.bottom, 20)

            VStack(spacing: 6) {
                navRow(icon: .plus, title: StudioStrings.t("Dự án mới", language: lang), isSelected: selection == .newProject) {
                    onSelect?(.newProject)
                }
                navRow(icon: .search, title: StudioStrings.t("Tìm kiếm dự án", language: lang), isSelected: selection == .search) {
                    onSelect?(.search)
                }
                navRow(icon: .queue, title: StudioStrings.t("Hàng đợi xử lý", language: lang), isSelected: selection == .queue) {
                    onSelect?(.queue)
                }
            }
            .padding(.horizontal, 10)
            .padding(.bottom, 26)

            Text(StudioStrings.t("Hôm nay", language: lang))
                .studioFont(12, weight: .medium)
                .foregroundStyle(pluginStyle ? StudioColors.pluginSub : StudioColors.muted)
                .padding(.horizontal, 20)
                .padding(.bottom, 8)

            let projectRows = VStack(spacing: 3) {
                ForEach(StudioRenderEnvironment.isSnapshotMode ? ["Summer Night", "Acoustic Session", "Bản master 03"].map { StudioProjectItem(id: $0, name: $0) } : projects) { project in
                    projectRow(id: project.id, name: project.name, isSelected: StudioRenderEnvironment.isSnapshotMode ? selection == .project(project.id) : activeProject?.id == project.id)
                }
            }
            .padding(.horizontal, 10)
            .padding(.bottom, 24)
            if StudioRenderEnvironment.isSnapshotMode { projectRows }
            else { ScrollView { projectRows }.frame(maxHeight:min(320,CGFloat(projects.count*42+24))) }


            if StudioRenderEnvironment.isSnapshotMode {
            Text(StudioStrings.t("7 ngày trước", language: lang))
                .studioFont(12, weight: .medium)
                .foregroundStyle(pluginStyle ? StudioColors.pluginSub : StudioColors.muted)
                .padding(.horizontal, 20)
                .padding(.bottom, 8)

            VStack(spacing: 3) {
                ForEach(["Vocal Demo 02", "Instrumental Master"], id: \.self) { name in
                    projectRow(id: name, name: name, isSelected: selection == .project(name))
                }
            }
            .padding(.horizontal, 10)
            }

            Spacer()

            Rectangle()
                .fill(lineColor)
                .frame(height: 1)
                .padding(.horizontal, 16)
                .padding(.bottom, 14)

            HStack(spacing: 8) {
                Circle()
                    .fill(dotColor)
                    .frame(width: 8, height: 8)
                Text(StudioStrings.t("Xử lý trên thiết bị", language: lang))
                    .studioFont(12)
                    .foregroundStyle(StudioColors.muted)
                Spacer()
                if !StudioRenderEnvironment.isSnapshotMode, unreadNotifications > 0 {
                    Button {
                        onOpenNotifications?()
                    } label: {
                        Text("\(unreadNotifications)")
                            .studioFont(11, weight: .semibold)
                            .foregroundStyle(StudioColors.ink)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(hoverColor))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(StudioStrings.t("Thông báo chưa đọc", language: lang))
                }
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 12)

            Button {
                onSelect?(.settings)
            } label: {
                HStack(spacing: 11) {
                    StudioIcon(.settings, size: 20, color: StudioColors.muted)
                    Text(StudioStrings.t("Cài đặt", language: lang))
                        .studioFont(14, weight: selection == .settings ? .semibold : .medium)
                        .foregroundStyle(StudioColors.ink)
                    Spacer()
                    StudioIcon(.chev, size: 16, color: StudioColors.muted)
                }
                .padding(.horizontal, 12)
                .frame(height: 39)
                .background(
                    RoundedRectangle(cornerRadius: pluginStyle ? 8 : 7)
                        .fill(selection == .settings ? hoverColor : .clear)
                )
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 10)
            .padding(.bottom, 22)
        }
    }

    private func navRow(icon: StudioIconName, title: String, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 11) {
                StudioIcon(icon, size: 19, color: StudioColors.muted)
                Text(title)
                    .studioFont(14, weight: isSelected ? .semibold : .medium)
                    .foregroundStyle(StudioColors.ink)
                    .lineLimit(1)
                Spacer()
            }
            .padding(.horizontal, 11)
            .frame(height: 34)
            .background(
                RoundedRectangle(cornerRadius: 7)
                    .fill(isSelected ? hoverColor : .clear)
            )
        }
        .buttonStyle(.plain)
    }

    private func projectRow(id: String, name: String, isSelected: Bool) -> some View {
        Button {
            onSelect?(.project(id))
        } label: {
            HStack {
                Text(name)
                    .studioFont(13)
                    .foregroundStyle(StudioColors.ink)
                    .lineLimit(1)
                Spacer()
                if isSelected {
                    StudioIcon(.more, size: 16, color: StudioColors.muted)
                }
            }
            .padding(.horizontal, 10)
            .frame(height: 34)
            .background(
                RoundedRectangle(cornerRadius: 7)
                    .fill(isSelected ? hoverColor : .clear)
            )
        }
        .buttonStyle(.plain)
    }
}
