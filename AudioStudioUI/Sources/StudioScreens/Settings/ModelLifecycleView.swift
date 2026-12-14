import SwiftUI
import StudioDesignSystem
import StudioFixtures

public struct ModelLifecycleView: View {
    public var state: StudioUIState
    public var sidebarWidth: CGFloat

    public init(state: StudioUIState, sidebarWidth: CGFloat = StudioMetrics.sidebarWidth) {
        self.state = state
        self.sidebarWidth = sidebarWidth
    }

    public var body: some View {
        StudioShellView(
            title: "Cài đặt",
            subtitle: "Thiết lập ứng dụng · Lưu tự động",
            headerMode: .settings(activeTab: .models),
            sidebarWidth: sidebarWidth,
            sidebarSelection: .settings,
            unreadNotifications: state.unreadNotifications,
            onSelectSidebar: { state.selectSidebar($0) },
            onToggleSidebar: { state.isSidebarCollapsed.toggle() },
            onOpenNotifications: { state.currentRoute = .tableOrDetail(.a124_notification_center) },
            onSelectSettingsTab: { state.selectSettingsTab($0) }
        ) {
            VStack(alignment: .leading, spacing: 14) {
                Text("Trạng thái vòng đời model")
                    .studioFont(17, weight: .semibold)
                    .foregroundStyle(StudioColors.ink)
                Text("Mọi trạng thái dùng cùng Model Registry; nút hành động thay đổi theo trạng thái.")
                    .studioFont(13)
                    .foregroundStyle(StudioColors.muted)

                let displayedRows: [(String, String, String)] = {
                    if StudioRenderEnvironment.isSnapshotMode {
                        return SettingsFixtures.lifecycleRows
                    }
                    return state.currentModelRows.map { m in
                        let id = m["modelId"] ?? m["id"] ?? "model"
                        let st = m["state"] ?? "NOT_INSTALLED"
                        let action = st == "VERIFIED" ? "Kiểm tra lại" : "Xác minh cục bộ"
                        return (id, st, action)
                    }
                }()
                VStack(spacing: 0) {
                    if displayedRows.isEmpty && !StudioRenderEnvironment.isSnapshotMode {
                        Text(state.t(state.modelListRefreshFailed ? "Không thể cập nhật danh sách model." : "Danh sách model đang trống."))
                            .studioFont(13)
                    }
                    ForEach(displayedRows, id: \.0) { row in
                        let idx = displayedRows.firstIndex(where: { $0.0 == row.0 }) ?? 0
                        Rectangle().fill(StudioColors.line).frame(height: 1)
                        HStack {
                            Text(row.0)
                                .studioFont(14, weight: .medium)
                                .foregroundStyle(StudioColors.ink)
                                .frame(width: 560, alignment: .leading)
                            Text(row.1)
                                .studioFont(13)
                                .foregroundStyle(idx > 4 ? StudioColors.amber : StudioColors.muted)
                            Spacer()
                            StudioButton(row.2, kind: idx == 9 ? .quiet : .secondary, width: 180, height: 32, isDisabled: idx == 9) {
                                state.dispatchAction("model.list", payload: ["modelId": row.0])
                            }
                        }
                        .frame(height: 51)
                    }
                    Rectangle().fill(StudioColors.line).frame(height: 1)
                }

                Text("Tải xuống chỉ sử dụng SSD; inference chỉ bắt đầu sau khi kiểm tra thành công.")
                    .studioFont(12)
                    .foregroundStyle(StudioColors.muted)
                    .padding(.top, 10)
            }
        }
    }
}
