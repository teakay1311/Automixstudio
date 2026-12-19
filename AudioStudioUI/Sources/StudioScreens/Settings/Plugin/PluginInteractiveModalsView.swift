import SwiftUI
import AppKit
import StudioDesignSystem
import StudioFixtures

public struct PluginBatchScopeModal: View {
    public var state: StudioUIState
    @State private var scope = "Chưa quét"
    private var scopes: [(String, String)] {
        if StudioRenderEnvironment.isSnapshotMode {
            return [("Chưa quét", "3 sẽ quét · 5 bỏ qua"), ("Cần quét lại", "1 sẽ quét · 7 bỏ qua"), ("Tất cả", "8 sẽ quét · 0 bỏ qua")]
        }
        return ["Chưa quét", "Cần quét lại", "Tất cả"].map { title in
            let count = eligibleCount(scope: title)
            return (title, String(format: state.t("%@ sẽ quét · %@ bỏ qua"), String(count), String(state.pluginItems.count-count)))
        }
    }

    func eligibleCount(scope: String) -> Int {
        state.pluginItems.filter { item in
            guard item.availability == "present", ![.queued, .scanning, .paused].contains(item.status) else { return false }
            switch scope {
            case "Chưa quét": return item.scanState == "unscanned"
            case "Cần quét lại": return item.scanState == "stale"
            default: return true
            }
        }.count
    }

    public init(state: StudioUIState) {
        self.state = state
    }

    public var body: some View {
        ZStack {
            StudioColors.pluginScrim.ignoresSafeArea().onTapGesture { state.activePluginModal = nil }
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text(state.t("Quét hàng loạt"))
                        .studioFont(18, weight: .semibold)
                        .foregroundStyle(StudioColors.pluginInk)
                    Spacer()
                    Button { state.activePluginModal = nil } label: {
                        StudioIcon(.close, size: 18, color: StudioColors.muted)
                    }.buttonStyle(.plain)
                }
                Text(state.t("Chọn phạm vi plugin để kiểm tra tuần tự (1 worker tại một thời điểm)."))
                    .studioFont(13)
                    .foregroundStyle(StudioColors.muted)

                ForEach(scopes, id: \.0) { name, summary in
                    Button { scope = name } label: {
                        HStack {
                            Circle()
                                .stroke(scope == name ? StudioColors.pluginInk : StudioColors.pluginCheckboxStroke, lineWidth: scope == name ? 5 : 1.5)
                                .frame(width: 16, height: 16)
                            Text(state.t(name))
                                .studioFont(14, weight: .medium)
                                .foregroundStyle(StudioColors.pluginInk)
                            Spacer()
                            Text(summary)
                                .studioFont(12)
                                .foregroundStyle(StudioColors.muted)
                        }
                        .padding(.horizontal, 12)
                        .frame(height: 44)
                        .background(RoundedRectangle(cornerRadius: 8).fill(scope == name ? StudioColors.pluginSide : StudioColors.bg))
                        .overlay(RoundedRectangle(cornerRadius: 8).stroke(StudioColors.pluginBorder, lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                }

                Rectangle().fill(StudioColors.pluginRowDivider).frame(height: 1)
                HStack {
                    Spacer()
                    StudioButton("Hủy", kind: .secondary, width: 96, height: 34, pluginStyle: true) {
                        state.activePluginModal = nil
                    }
                    StudioButton("Bắt đầu", kind: .primary, width: 112, height: 34, pluginStyle: true) {
                        let mappedScope = switch scope {
                        case "Chưa quét": "unscanned"
                        case "Tất cả": "all"
                        case "Đã chọn": "selected"
                        case "Cần quét lại", "Cũ": "stale"
                        default: scope
                        }
                        state.startMockBatchScan(scope: mappedScope)
                    }
                }
            }
            .padding(24)
            .frame(width: 460)
            .background(RoundedRectangle(cornerRadius: 12).fill(StudioColors.bg))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(StudioColors.pluginBorder, lineWidth: 1))
        }
    }
}

public struct PluginLogModal: View {
    public var state: StudioUIState
    public let pluginName: String

    public init(state: StudioUIState, pluginName: String) {
        self.state = state
        self.pluginName = pluginName
    }

    public var body: some View {
        ZStack {
            StudioColors.pluginScrim.ignoresSafeArea().onTapGesture { state.activePluginModal = nil }
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(String(format: state.t("Nhật ký chẩn đoán · %@"), pluginName))
                            .studioFont(18, weight: .semibold)
                            .foregroundStyle(StudioColors.pluginInk)
                        Text(state.t("Đường dẫn cá nhân đã được ẩn (redacted)"))
                            .studioFont(12)
                            .foregroundStyle(StudioColors.muted)
                    }
                    Spacer()
                    Button { state.activePluginModal = nil } label: {
                        StudioIcon(.close, size: 18, color: StudioColors.muted)
                    }.buttonStyle(.plain)
                }

                let logContent = VStack(alignment: .leading, spacing: 6) {
                    Text(StudioRenderEnvironment.isSnapshotMode ? PluginFixtures.sampleSanitizedLog.joined(separator: "\n") : state.livePluginLogText)
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(StudioColors.pluginInk)
                        .lineSpacing(6)
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 8).fill(StudioColors.pluginSide))
                if StudioRenderEnvironment.isSnapshotMode { logContent }
                else { ScrollView { logContent }.frame(maxHeight:320) }

                HStack(spacing: 10) {
                    StudioButton("Sao chép nhật ký", kind: .secondary, height: 32, pluginStyle: true) {
                        let text = StudioRenderEnvironment.isSnapshotMode ? PluginFixtures.sampleSanitizedLog.joined(separator: "\n") : state.livePluginLogText
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(text, forType: .string)
                        state.dispatchPluginUIAction("plugin.ui.copyLog", message: "Đã sao chép nhật ký đã làm sạch")
                    }
                    .disabled(!StudioRenderEnvironment.isSnapshotMode && state.livePluginLogDiagnosticID == nil)
                    StudioButton("Xuất log", kind: .secondary, height: 32, pluginStyle: true) {
                        state.dispatchPluginUIAction("plugin.ui.exportLog", payload: ["diagnosticId": state.livePluginLogDiagnosticID ?? ""])
                    }
                    .disabled(!StudioRenderEnvironment.isSnapshotMode && state.livePluginLogDiagnosticID == nil)
                    StudioButton("Kiểm tra sâu", kind: .secondary, height: 32, pluginStyle: true) {
                        let iid = state.livePluginLogInstallationID ?? state.pluginItems.first(where: { $0.name == pluginName })?.id ?? ""
                        if StudioRenderEnvironment.isSnapshotMode {
                            state.dispatchPluginUIAction("plugin.ui.diagnose", message: "Đã đưa vào hàng đợi kiểm tra sâu")
                        } else if !iid.isEmpty {
                            state.dispatchPluginUIAction("plugin.ui.diagnose", payload: ["installationId": iid, "strictness": "6"], message: "Đang chạy kiểm tra sâu \(pluginName)…")
                        }
                    }
                    StudioButton("Xóa kiến thức đã lưu", kind: .danger, height: 32) {
                        let iid = state.livePluginLogInstallationID ?? state.pluginItems.first(where: { $0.name == pluginName })?.id ?? ""
                        state.activePluginModal = nil
                        state.dispatchPluginUIAction("plugin.ui.forgetProfile", payload: ["installationId": iid], message: "Đã hủy kích hoạt hồ sơ auto cho \(pluginName)")
                    }
                    Spacer()
                    StudioButton("Đóng", kind: .primary, width: 88, height: 32, pluginStyle: true) {
                        state.activePluginModal = nil
                    }
                }
            }
            .padding(24)
            .frame(width: 640)
            .background(RoundedRectangle(cornerRadius: 12).fill(StudioColors.bg))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(StudioColors.pluginBorder, lineWidth: 1))
        }
    }
}

public struct PluginPickerSheet: View {
    public var state: StudioUIState
    public let targetName: String
    public let targetID: String?

    public init(state: StudioUIState, targetName: String, targetID: String? = nil) {
        self.state = state
        self.targetName = targetName
        self.targetID = targetID
    }

    var availablePlugins: [PluginRowItem] {
        state.pluginItems.filter { [.ready, .partial, .manualOnly].contains($0.status) && $0.availability == "present" && !$0.quarantined && !["disabled", "Vô hiệu hóa"].contains($0.policy) }
    }

    public var body: some View {
        ZStack {
            StudioColors.pluginScrim.ignoresSafeArea().onTapGesture {
                state.pendingReplaceEffectID = nil
                state.activePluginModal = nil
            }
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(String(format: state.t("Thêm bộ xử lý · %@"), targetName))
                            .studioFont(18, weight: .semibold)
                            .foregroundStyle(StudioColors.pluginInk)
                        Text(state.t("Native DSP luôn sẵn sàng; plugin ngoài lọc theo mức tương thích."))
                            .studioFont(12)
                            .foregroundStyle(StudioColors.muted)
                    }
                    Spacer()
                    Button {
                        state.pendingReplaceEffectID = nil
                        state.activePluginModal = nil
                    } label: {
                        StudioIcon(.close, size: 18, color: StudioColors.muted)
                    }.buttonStyle(.plain)
                }

                let pluginRows = VStack(spacing: 0) {
                    ForEach(availablePlugins) { item in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.name)
                                    .studioFont(14, weight: .medium)
                                    .foregroundStyle(StudioColors.pluginInk)
                                Text("\(item.category) · \(item.format) · \(item.status.rawValue)")
                                    .studioFont(12)
                                    .foregroundStyle(StudioColors.muted)
                            }
                            Spacer()
                            let resolvedLiveTargetID = targetID
                            let hasReplaceTarget = !(state.pendingReplaceEffectID ?? "").isEmpty
                            let canSubmitLive = StudioRenderEnvironment.isSnapshotMode || hasReplaceTarget || (resolvedLiveTargetID != nil)
                            StudioButton("Thêm", kind: .secondary, width: 88, height: 30, isDisabled: !canSubmitLive, pluginStyle: true) {
                                if StudioRenderEnvironment.isSnapshotMode {
                                    state.dispatchPluginUIAction("plugin.ui.addEffect", message: "Đã thêm \(item.name) vào \(targetName)")
                                    state.activePluginModal = .genericEditor(pluginName: item.name)
                                    return
                                }
                                if let replaceId = state.pendingReplaceEffectID, !replaceId.isEmpty {
                                    state.dispatchPluginUIAction(
                                        "plugin.ui.replaceEffect",
                                        payload: [
                                            "effectId": replaceId,
                                            "installationId": item.id,
                                            "openGenericEditor": item.name,
                                        ]
                                    )
                                } else if let targetID = resolvedLiveTargetID {
                                    state.dispatchPluginUIAction(
                                        "plugin.ui.addEffect",
                                        payload: [
                                            "targetId": targetID,
                                            "installationId": item.id,
                                            "mode": "manual",
                                            "required": "false",
                                            "insertIndex": "0",
                                            "openGenericEditor": item.name,
                                        ]
                                    )
                                }
                            }
                        }
                        .frame(height: 52)
                        Rectangle().fill(StudioColors.pluginRowDivider).frame(height: 1)
                    }
                }
                if StudioRenderEnvironment.isSnapshotMode { pluginRows }
                else { ScrollView { pluginRows }.frame(maxHeight: min(360,CGFloat(availablePlugins.count*54))) }

                HStack {
                    Spacer()
                    StudioButton("Đóng", kind: .primary, width: 96, height: 34, pluginStyle: true) {
                        state.pendingReplaceEffectID = nil
                        state.activePluginModal = nil
                    }
                }
            }
            .padding(24)
            .frame(width: 540)
            .background(RoundedRectangle(cornerRadius: 12).fill(StudioColors.bg))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(StudioColors.pluginBorder, lineWidth: 1))
            .onAppear {
                if !StudioRenderEnvironment.isSnapshotMode {
                    if let targetID {
                        state.dispatchPluginUIAction("plugin.ui.picker", payload: ["targetId": targetID, "effectType": "parametric_eq", "mode": "manual"])
                    }
                }
            }
        }
    }
}

public struct PluginDiscoveryConsentModal: View {
    public var state: StudioUIState

    public init(state: StudioUIState) {
        self.state = state
    }

    public var body: some View {
        ZStack {
            StudioColors.pluginScrim.ignoresSafeArea().onTapGesture { state.activePluginModal = nil }
            VStack(alignment: .leading, spacing: 14) {
                Text(state.t("Cho phép tìm plugin bên thứ ba?"))
                    .studioFont(18, weight: .semibold)
                    .foregroundStyle(StudioColors.pluginInk)
                Text(state.t("Quá trình kiểm tra chạy trên worker tách biệt cho plugin VST3 / AUv2. Bạn vẫn có thể bỏ qua và dùng toàn bộ Native DSP."))
                    .studioFont(13)
                    .foregroundStyle(StudioColors.muted)
                HStack {
                    Spacer()
                    StudioButton("Bỏ qua · Dùng DSP", kind: .secondary, height: 34, pluginStyle: true) {
                        if StudioRenderEnvironment.isSnapshotMode { state.pluginDiscoveryConsent = false }
                        state.dispatchPluginUIAction("plugin.ui.setDiscoveryConsent", payload: ["allowed": "false"])
                        state.activePluginModal = nil
                    }
                    StudioButton("Cho phép tìm plugin", kind: .primary, height: 34, pluginStyle: true) {
                        if StudioRenderEnvironment.isSnapshotMode { state.pluginDiscoveryConsent = true }
                        state.activePluginModal = nil
                        state.dispatchPluginUIAction("plugin.ui.setDiscoveryConsent", payload: ["allowed": "true"])
                    }
                }
            }
            .padding(24)
            .frame(width: 480)
            .background(RoundedRectangle(cornerRadius: 12).fill(StudioColors.bg))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(StudioColors.pluginBorder, lineWidth: 1))
        }
    }
}
