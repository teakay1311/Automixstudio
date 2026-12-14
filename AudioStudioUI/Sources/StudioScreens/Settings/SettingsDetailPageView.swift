import SwiftUI
import StudioDesignSystem
import StudioFixtures

public struct SettingsDetailPageView: View {
    public var state: StudioUIState
    public let spec: DetailPageSpec
    public var sidebarWidth: CGFloat

    public init(state: StudioUIState, spec: DetailPageSpec, sidebarWidth: CGFloat = StudioMetrics.sidebarWidth) {
        self.state = state
        self.spec = spec
        self.sidebarWidth = sidebarWidth
    }

    public var body: some View {
        let activeTab: StudioSettingsTab = spec.id == .a132_backup_restore ? .storage : .models
        StudioShellView(
            title: "Cài đặt",
            subtitle: "Thiết lập ứng dụng · Lưu tự động",
            headerMode: .settings(activeTab: activeTab),
            sidebarWidth: sidebarWidth,
            sidebarSelection: .settings,
            unreadNotifications: state.unreadNotifications,
            onSelectSidebar: { state.selectSidebar($0) },
            onToggleSidebar: { state.isSidebarCollapsed.toggle() },
            onOpenNotifications: { state.currentRoute = .tableOrDetail(.a124_notification_center) },
            onSelectSettingsTab: { state.selectSettingsTab($0) }
        ) {
            VStack(alignment: .leading, spacing: 14) {
                Text(spec.title)
                    .studioFont(17, weight: .semibold)
                    .foregroundStyle(StudioColors.ink)
                Text(spec.subtitle)
                    .studioFont(13)
                    .foregroundStyle(StudioColors.muted)
                Rectangle().fill(StudioColors.line).frame(height: 1)

                VStack(spacing: 0) {
                    ForEach(spec.rows) { row in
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
                            if !row.action.isEmpty {
                                StudioButton(row.action, kind: .secondary, width: 222, height: 35) {
                                    if row.action.contains("Kiểm tra") { state.dispatchAction("runtime.check") }
                                    else if row.action.contains("Xuất") { state.onRequestExportDiagnostics?() }
                                    else { state.toastMessage = row.action }
                                }
                            }
                        }
                        .frame(height: 67)
                        Rectangle().fill(StudioColors.line).frame(height: 1)
                    }
                }

                Spacer(minLength: 24)
                Rectangle().fill(StudioColors.line).frame(height: 1)
                HStack {
                    Spacer()
                    if let sec = spec.secondaryAction {
                        StudioButton(sec, kind: .secondary, width: 174, height: 38) {
                            if sec.contains("Xuất") { state.onRequestExportDiagnostics?() }
                            else { state.dispatchAction("runtime.check") }
                        }
                    }
                    StudioButton(spec.primaryAction, kind: .primary, width: 240, height: 38) {
                        state.selectSettingsTab(activeTab)
                    }
                }
            }
        }
    }
}
