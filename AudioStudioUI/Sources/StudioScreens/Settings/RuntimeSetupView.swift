import SwiftUI
import StudioDesignSystem
import StudioFixtures

public struct RuntimeSetupView: View {
    public var state: StudioUIState
    public var sidebarWidth: CGFloat

    public init(state: StudioUIState, sidebarWidth: CGFloat = StudioMetrics.sidebarWidth) {
        self.state = state
        self.sidebarWidth = sidebarWidth
    }

    func componentStatus(_ key: String) -> String {
        switch state.liveRuntimeReport[key] {
        case "true": return state.language == .vi ? "Sẵn sàng" : "Ready"
        case "false": return state.language == .vi ? "Chưa sẵn sàng" : "Not ready"
        default: return state.language == .vi ? "Chưa xác minh" : "Unverified"
        }
    }

    public var body: some View {
        StudioShellView(
            title: state.t("Cài đặt"),
            subtitle: state.t("Thiết lập ứng dụng · Lưu tự động"),
            headerMode: .settings(activeTab: .diagnostics),
            sidebarWidth: sidebarWidth,
            sidebarSelection: .settings,
            unreadNotifications: state.unreadNotifications,
            onSelectSidebar: { state.selectSidebar($0) },
            onToggleSidebar: { state.isSidebarCollapsed.toggle() },
            onOpenNotifications: { state.currentRoute = .tableOrDetail(.a124_notification_center) },
            onSelectSettingsTab: { state.selectSettingsTab($0) }
        ) {
            VStack(alignment: .leading, spacing: 14) {
                Text(state.t("Kiểm tra & thiết lập môi trường"))
                    .studioFont(17, weight: .semibold)
                    .foregroundStyle(StudioColors.ink)
                Text(StudioRenderEnvironment.isSnapshotMode
                    ? "Cài đặt tự động, không cần Terminal. Kiểm tra phiên bản trước khi tải."
                    : (state.language == .vi ? "Kiểm tra trạng thái từng thành phần trước khi cài đặt thủ công."
                        : "Check each component before installing it manually."))
                    .studioFont(13)
                    .foregroundStyle(StudioColors.muted)

                let rows: [(String, String, String)] = {
                    if StudioRenderEnvironment.isSnapshotMode {
                        return SettingsFixtures.runtimeRows
                    }
                    return [
                        ("Python AudioEngine Worker", componentStatus("pythonReady"), "Kiểm tra lại"),
                        ("JUCE PluginWorker (VST3/AUv2)", componentStatus("pluginWorkerReady"), "Kiểm tra lại"),
                        ("Pluginval Validator", componentStatus("pluginvalReady"), "Kiểm tra lại"),
                    ]
                }()
                VStack(spacing: 0) {
                    ForEach(rows, id: \.0) { row in
                        Rectangle().fill(StudioColors.line).frame(height: 1)
                        HStack {
                            Text(row.0)
                                .studioFont(14, weight: .medium)
                                .foregroundStyle(StudioColors.ink)
                                .frame(width: 520, alignment: .leading)
                            Text(row.1)
                                .studioFont(13)
                                .foregroundStyle(StudioColors.muted)
                            Spacer()
                            StudioButton(state.t(row.2), kind: .secondary, width: 180, height: 34) {
                                state.dispatchAction("runtime.check")
                            }
                        }
                        .frame(height: 66)
                    }
                    Rectangle().fill(StudioColors.line).frame(height: 1)
                }

                StudioButton(state.t("Cài thành phần tương thích"), kind: .primary, icon: .download, width: 212, height: 36) {
                    state.dispatchMockAction("runtime.install", message: "Bắt đầu kiểm tra cài đặt runtime")
                }
                .padding(.top, 12)

                Text(state.t("Không kích hoạt AI chưa qua kiểm thử; DSP vẫn có thể hoạt động nếu môi trường cơ bản hợp lệ."))
                    .studioFont(12)
                    .foregroundStyle(StudioColors.muted)
            }
        }
    }
}
