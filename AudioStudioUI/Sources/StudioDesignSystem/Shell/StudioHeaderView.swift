import SwiftUI

public enum StudioProjectTab: String, CaseIterable, Sendable {
    case overview = "Tổng quan"
    case mixer = "Mixer"
    case mastering = "Mastering"
    case results = "Kết quả"
}

public enum StudioSettingsTab: String, CaseIterable, Sendable {
    case general = "Chung"
    case models = "Model AI"
    case plugins = "Plugin"
    case performance = "Hiệu năng"
    case audio = "Âm thanh & xuất file"
    case storage = "Lưu trữ"
    case diagnostics = "Chẩn đoán"
}

public enum StudioHeaderMode: Sendable {
    case project(activeTab: StudioProjectTab, isLocked: Bool)
    case settings(activeTab: StudioSettingsTab, compactAudioLabel: Bool = false)
    case standalone
}

public struct StudioHeaderView: View {
    @Environment(\.studioLanguage) private var lang
    @Environment(\.studioProjectMenuAction) private var projectMenuAction
    public let title: String
    public let subtitle: String
    public let mode: StudioHeaderMode
    public let horizontalPadding: CGFloat
    public let showAddFile: Bool
    public var onSelectProjectTab: ((StudioProjectTab) -> Void)?
    public var onSelectSettingsTab: ((StudioSettingsTab) -> Void)?
    public var onAddFile: (() -> Void)?
    public var onMoreMenu: (() -> Void)?

    public init(
        title: String,
        subtitle: String,
        mode: StudioHeaderMode,
        horizontalPadding: CGFloat = StudioMetrics.contentHorizontalPadding,
        showAddFile: Bool = true,
        onSelectProjectTab: ((StudioProjectTab) -> Void)? = nil,
        onSelectSettingsTab: ((StudioSettingsTab) -> Void)? = nil,
        onAddFile: (() -> Void)? = nil,
        onMoreMenu: (() -> Void)? = nil
    ) {
        self.title = title
        self.subtitle = subtitle
        self.mode = mode
        self.horizontalPadding = horizontalPadding
        self.showAddFile = showAddFile
        self.onSelectProjectTab = onSelectProjectTab
        self.onSelectSettingsTab = onSelectSettingsTab
        self.onAddFile = onAddFile
        self.onMoreMenu = onMoreMenu
    }

    public var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(StudioStrings.t(title, language: lang))
                        .studioFont(17, weight: .semibold)
                        .foregroundStyle(StudioColors.ink)
                        .lineLimit(1)
                    if !subtitle.isEmpty {
                        Text(StudioStrings.t(subtitle, language: lang))
                            .studioFont(12)
                            .foregroundStyle(StudioColors.muted)
                            .lineLimit(1)
                    }
                }
                Spacer()
                if case .project = mode {
                    if !StudioRenderEnvironment.isSnapshotMode, let projectMenuAction {
                        Menu {
                            Button(StudioStrings.t("Đổi tên dự án", language: lang)) { projectMenuAction("project.rename") }
                            Button(StudioStrings.t("Sao lưu dự án", language: lang)) { projectMenuAction("project.backup") }
                            Button(StudioStrings.t("Khôi phục sao lưu", language: lang)) { projectMenuAction("project.restoreBackup") }
                            Button(StudioStrings.t("Cấu hình đã lưu", language: lang)) { projectMenuAction("preset.list") }
                            Divider()
                            Button(StudioStrings.t("Xóa dự án", language: lang), role: .destructive) { projectMenuAction("project.delete") }
                        } label: {
                            StudioIcon(.more, size: 22, color: StudioColors.muted)
                        }
                        .menuStyle(.borderlessButton)
                        .fixedSize()
                        .accessibilityLabel(StudioStrings.t("Tùy chọn dự án", language: lang))
                    } else {
                    Button {
                        onMoreMenu?()
                    } label: {
                        StudioIcon(.more, size: 22, color: StudioColors.muted)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Tùy chọn dự án")
                    }
                }
            }
            .padding(.horizontal, horizontalPadding)
            .frame(height: StudioMetrics.headerHeight)

            Rectangle()
                .fill(StudioColors.line)
                .frame(height: 1)

            switch mode {
            case .project(let activeTab, let isLocked):
                HStack(spacing: 16) {
                    let projectTabsRow = HStack(spacing: 28) {
                        ForEach(StudioProjectTab.allCases, id: \.self) { tab in
                            tabButton(title: StudioStrings.t(tab.rawValue, language: lang), isActive: tab == activeTab) {
                                onSelectProjectTab?(tab)
                            }
                        }
                    }
                    if StudioRenderEnvironment.isSnapshotMode {
                        projectTabsRow
                            .clipped()
                    } else {
                        ScrollView(.horizontal, showsIndicators: false) {
                            projectTabsRow
                        }
                    }
                    Spacer()
                    if showAddFile {
                        if isLocked {
                            StudioButton(StudioStrings.t("Đã khóa", language: lang), kind: .quiet, icon: .lock, width: 146, height: 30, isDisabled: true)
                        } else {
                            StudioButton(StudioStrings.t("Thêm file", language: lang), kind: .secondary, icon: .plus, width: 146, height: 30) {
                                onAddFile?()
                            }
                        }
                    }
                }
                .padding(.horizontal, horizontalPadding)
                .frame(height: StudioMetrics.tabBarHeight)

                Rectangle()
                    .fill(StudioColors.line)
                    .frame(height: 1)

            case .settings(let activeTab, let compactAudioLabel):
                let settingsTabsRow = HStack(spacing: 26) {
                    ForEach(StudioSettingsTab.allCases, id: \.self) { tab in
                        let label = (compactAudioLabel && tab == .audio) ? "Âm thanh" : tab.rawValue
                        tabButton(title: StudioStrings.t(label, language: lang), isActive: tab == activeTab) {
                            onSelectSettingsTab?(tab)
                        }
                    }
                }
                .padding(.horizontal, horizontalPadding)

                if StudioRenderEnvironment.isSnapshotMode {
                    HStack(spacing: 0) {
                        settingsTabsRow
                        Spacer(minLength: 0)
                    }
                    .frame(height: StudioMetrics.tabBarHeight)
                    .clipped()
                } else {
                    ScrollView(.horizontal, showsIndicators: false) {
                        settingsTabsRow
                    }
                    .frame(height: StudioMetrics.tabBarHeight)
                }

                Rectangle()
                    .fill(StudioColors.line)
                    .frame(height: 1)

            case .standalone:
                EmptyView()
            }
        }
        .background(StudioColors.bg)
    }

    private func tabButton(title: String, isActive: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 0) {
                Spacer()
                Text(title)
                    .studioFont(14, weight: isActive ? .semibold : .regular)
                    .foregroundStyle(isActive ? StudioColors.ink : StudioColors.muted)
                    .lineLimit(1)
                Spacer()
                Rectangle()
                    .fill(isActive ? StudioColors.ink : .clear)
                    .frame(height: 2)
            }
            .frame(height: StudioMetrics.tabBarHeight)
            .fixedSize(horizontal: true, vertical: false)
        }
        .buttonStyle(.plain)
    }
}
