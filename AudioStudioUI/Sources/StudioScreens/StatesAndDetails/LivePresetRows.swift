import SwiftUI
import StudioDesignSystem
import StudioFixtures

struct LivePresetRows: View {
    var state: StudioUIState

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if state.livePresets.isEmpty {
                Text("Chưa có cấu hình đã lưu.").studioFont(13).foregroundStyle(StudioColors.muted)
            }
            ForEach(state.livePresets) { preset in
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(preset.name).studioFont(14, weight: .medium)
                        Text(preset.detail).studioFont(12).foregroundStyle(StudioColors.muted)
                    }
                    Spacer()
                    StudioButton("Áp dụng", kind: .secondary, width: 100, height: 34, isDisabled: state.livePresetBusy || state.liveProjectId == nil) {
                        state.dispatchAction("preset.apply", payload: ["presetId": preset.id])
                    }
                    Menu("Đổi tên / Xóa") {
                        Button("Đổi tên") { state.dispatchAction("preset.rename", payload: ["presetId": preset.id]) }
                        Button("Xóa", role: .destructive) { state.dispatchAction("preset.delete", payload: ["presetId": preset.id]) }
                    }.disabled(state.livePresetBusy)
                }
                Rectangle().fill(StudioColors.line).frame(height: 1)
            }
            StudioButton("Nhập preset JSON", kind: .secondary, width: 200, height: 34, isDisabled: state.livePresetBusy) {
                state.dispatchAction("preset.import")
            }
            StudioButton("Lưu cấu hình hiện tại", kind: .secondary, width: 200, height: 34, isDisabled: state.liveProjectId == nil) {
                state.activeDialog = .a115_save_preset
            }
        }
        .task { state.dispatchAction("preset.list") }
    }
}
