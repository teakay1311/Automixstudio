import SwiftUI
import StudioDesignSystem
import StudioFixtures

/// Missing Plugin Engine V6.0 views from `PLUGIN_SPEC.md` §11 & `plugin_ui_actions.json`:
/// - `plugin.generic_editor` (`PluginGenericEditorView`)
/// - `plugin.resolve_required` (`PluginResolveRequiredModal`)
/// - `plugin.missing` (`PluginMissingPlaceholderView`)
/// - Scan Roots manager (`PluginScanRootsModal` for `addRoot` / `removeRoot`)
@MainActor
public struct PluginGenericEditorView: View {
    public var state: StudioUIState
    public let pluginName: String

    @State private var mode = "Tự động"
    @State private var threshold: CGFloat = 0.58
    @State private var mixAmount: CGFloat = 0.72
    @State private var lockThreshold = false
    @State private var nativeEditorOpen = false
    @State private var pendingNativeParameters: [String: Double] = [:]
    @State private var inFlightParameterSaves: [(token: String, values: [String: Double])] = []
    @State private var parameterSaveTask: Task<Void, Never>?
    private let effectID: String?
    private let projectID: String?

    public init(state: StudioUIState, pluginName: String) {
        self.state = state
        self.pluginName = pluginName
        self.effectID = state.liveSelectedEffectID
        self.projectID = state.liveProjectId
    }

    private var liveEffect: LiveEffectItem? { state.liveEffects.first { $0.id == effectID && $0.type == "external_plugin" } }
    private var isNativeEditing: Bool {
        StudioRenderEnvironment.isSnapshotMode ? nativeEditorOpen : effectID != nil && state.livePluginEditorEffectID == effectID
    }
    private var nativeEditorBusy: Bool { !StudioRenderEnvironment.isSnapshotMode && (isNativeEditing || state.livePluginEditorPending) }
    private var displayedMode: String {
        if StudioRenderEnvironment.isSnapshotMode { return mode }
        switch liveEffect?.mode { case "auto": return "Tự động"; case "off": return "Bypass"; default: return "Thủ công" }
    }

    private func flushNativeParameters() {
        guard state.liveProjectId == projectID, let effectID else { return }
        let unsent = pendingNativeParameters.filter { id, value in
            inFlightParameterSaves.last(where: { $0.values[id] != nil })?.values[id] != value
        }
        guard !unsent.isEmpty, let data = try? JSONSerialization.data(withJSONObject: unsent, options: [.sortedKeys]) else { return }
        let token = UUID().uuidString
        inFlightParameterSaves.append((token, unsent))
        state.livePluginPendingParameterSaves.insert(token)
        state.dispatchPluginUIAction("plugin.ui.setParams", payload: ["effectId": effectID, "valuesJson": String(decoding: data, as: UTF8.self), "editToken": token])
    }

    private func stageNativeParameter(_ id: String, value: CGFloat) {
        guard value.isFinite else { return }
        pendingNativeParameters[id] = Double(min(1, max(0, value)))
        parameterSaveTask?.cancel()
        parameterSaveTask = Task { @MainActor in
            do { try await Task.sleep(for: .milliseconds(180)) } catch { return }
            flushNativeParameters()
        }
    }

    private var hasLiveEffectTarget: Bool {
        if StudioRenderEnvironment.isSnapshotMode { return true }
        return liveEffect != nil
    }

    public var body: some View {
        ZStack {
            StudioColors.pluginScrim.ignoresSafeArea().onTapGesture { state.activePluginModal = nil }
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(pluginName)
                            .studioFont(18, weight: .semibold)
                            .foregroundStyle(StudioColors.pluginInk)
                        Text(hasLiveEffectTarget ? "Generic Parameter Editor · VST3 / AUv2" : "Chưa gắn plugin vào track · hãy thêm vào chuỗi FX trước")
                            .studioFont(12)
                            .foregroundStyle(StudioColors.muted)
                    }
                    Spacer()
                    Button { state.activePluginModal = nil } label: {
                        StudioIcon(.close, size: 18, color: StudioColors.muted)
                    }.buttonStyle(.plain)
                }

                StudioControlRow(
                    label: "Chế độ xử lý",
                    value: displayedMode,
                    kind: .select,
                    isDisabled: !hasLiveEffectTarget || liveEffect?.pluginLocked == true || nativeEditorBusy,
                    options: ["Tự động", "Thủ công", "Bypass"],
                    onSelectOption: { chosen in
                        guard hasLiveEffectTarget else { return }
                        flushNativeParameters()
                        if StudioRenderEnvironment.isSnapshotMode { mode = chosen }
                        let mapped = chosen == "Tự động" ? "auto" : (chosen == "Bypass" ? "off" : "manual")
                        state.dispatchPluginUIAction("plugin.ui.setEffectMode", payload: ["effectId": effectID ?? "", "mode": mapped], message: "\(pluginName): \(chosen)")
                    }
                )

                if StudioRenderEnvironment.isSnapshotMode {
                StudioControlRow(
                    label: "Ngưỡng tác động",
                    value: "\(Int(threshold * 100))%",
                    kind: .slider,
                    isDisabled: !hasLiveEffectTarget,
                    sliderProgress: threshold,
                    onChangeProgress: { val in
                        guard hasLiveEffectTarget else { return }
                        threshold = val
                        state.dispatchPluginUIAction("plugin.ui.setParams", payload: ["effectId": state.liveSelectedEffectID ?? "", "paramId": "threshold", "value": String(Double(val))])
                    }
                )

                StudioControlRow(
                    label: "Mix (Wet/Dry)",
                    value: "\(Int(mixAmount * 100))%",
                    kind: .slider,
                    isDisabled: !hasLiveEffectTarget,
                    sliderProgress: mixAmount,
                    onChangeProgress: { val in
                        guard hasLiveEffectTarget else { return }
                        mixAmount = val
                        state.dispatchPluginUIAction("plugin.ui.setParams", payload: ["effectId": state.liveSelectedEffectID ?? "", "paramId": "mix", "value": String(Double(val))])
                    }
                )

                } else if let effect = liveEffect, !effect.nativeParameterNames.isEmpty {
                    ScrollView {
                        VStack(spacing: 10) {
                            ForEach(effect.nativeParameterNames.keys.sorted(), id: \.self) { id in
                                let value = pendingNativeParameters[id] ?? Double(effect.params[id] ?? "") ?? 0
                                StudioControlRow(label: effect.nativeParameterNames[id] ?? id, value: String(format: "%.1f%%", value * 100), kind: .slider,
                                    isDisabled: effect.pluginLocked || effect.nativeReadOnlyParameters.contains(id) || effect.nativeParamLocks.contains(id) || nativeEditorBusy,
                                    sliderProgress: CGFloat(value), onChangeProgress: { stageNativeParameter(id, value: $0) })
                            }
                        }
                    }.frame(maxHeight: 280)
                } else {
                    Text("Quét plugin để tải danh sách tham số.").studioFont(12).foregroundStyle(StudioColors.muted)
                }

                StudioCheckbox(StudioRenderEnvironment.isSnapshotMode ? "Khóa ngưỡng khi tự động hóa" : "Khóa plugin", isChecked: Binding(
                    get: { StudioRenderEnvironment.isSnapshotMode ? lockThreshold : liveEffect?.pluginLocked == true },
                    set: { val in
                        guard hasLiveEffectTarget else { return }
                        flushNativeParameters()
                        if StudioRenderEnvironment.isSnapshotMode { lockThreshold = val }
                        state.dispatchPluginUIAction("plugin.ui.setLocks", payload: ["effectId": effectID ?? "", "locked": String(val), "required": String(liveEffect?.pluginRequired ?? false)], message: val ? "Đã khóa tham số" : "Đã mở khóa tham số")
                    }
                ), isDisabled: !hasLiveEffectTarget || nativeEditorBusy)

                Rectangle().fill(StudioColors.pluginRowDivider).frame(height: 1)

                if !StudioRenderEnvironment.isSnapshotMode {
                    HStack(spacing: 8) {
                        if isNativeEditing {
                            StudioButton("Áp dụng", kind: .primary, height: 32, isDisabled: state.livePluginEditorPending, pluginStyle: true) {
                                state.dispatchPluginUIAction("plugin.ui.editorClose", payload: ["effectId": effectID ?? "", "apply": "true"])
                            }
                            StudioButton("Hủy thay đổi", kind: .secondary, height: 32, isDisabled: state.livePluginEditorPending, pluginStyle: true) {
                                state.dispatchPluginUIAction("plugin.ui.editorClose", payload: ["effectId": effectID ?? "", "apply": "false"])
                            }
                            Text("Thay đổi trong giao diện gốc chỉ được lưu khi Áp dụng.").studioFont(11).foregroundStyle(StudioColors.muted)
                        } else {
                            StudioButton("Mở giao diện gốc", kind: .secondary, height: 32, isDisabled: !hasLiveEffectTarget || state.livePluginEditorPending, pluginStyle: true) {
                                flushNativeParameters()
                                state.dispatchPluginUIAction("plugin.ui.editorOpen", payload: ["effectId": effectID ?? ""])
                            }
                        }
                    }
                }

                HStack(spacing: 8) {
                    if StudioRenderEnvironment.isSnapshotMode {
                    StudioButton(nativeEditorOpen ? "Đóng giao diện gốc" : "Mở giao diện gốc", kind: .secondary, height: 32, isDisabled: !hasLiveEffectTarget, pluginStyle: true) {
                        guard hasLiveEffectTarget else {
                            state.toastMessage = "Hãy gắn plugin vào track trước khi mở giao diện gốc."
                            return
                        }
                        nativeEditorOpen.toggle()
                        state.dispatchPluginUIAction(
                            nativeEditorOpen ? "plugin.ui.editorOpen" : "plugin.ui.editorClose",
                            payload: ["effectId": state.liveSelectedEffectID ?? "", "apply": "true"],
                            message: nativeEditorOpen ? "Đã mở giao diện gốc \(pluginName)" : "Đã đóng giao diện gốc"
                        )
                    }
                    }
                    StudioButton("Thay thế", kind: .secondary, height: 32, isDisabled: !hasLiveEffectTarget || nativeEditorBusy, pluginStyle: true) {
                        guard hasLiveEffectTarget else { return }
                        flushNativeParameters()
                        if !StudioRenderEnvironment.isSnapshotMode {
                            state.pendingReplaceEffectID = state.liveSelectedEffectID
                        }
                        state.activePluginModal = .picker(targetName: pluginName, targetID: state.liveEffects.first { $0.id == state.liveSelectedEffectID }?.targetId)
                    }
                    Menu(state.t("Sắp xếp")) {
                        let chain=state.liveEffects.filter { $0.targetId == liveEffect?.targetId }
                        let index=chain.firstIndex { $0.id == effectID } ?? -1
                        ForEach([-1,1],id:\.self) { delta in
                            Button(state.t(delta<0 ? "Di chuyển lên":"Di chuyển xuống")) {
                                flushNativeParameters()
                                state.dispatchPluginUIAction("plugin.ui.reorderEffect",payload:["effectId":effectID ?? "","insertIndex":String(index+delta)])
                            }.disabled(index<0 || !chain.indices.contains(index+delta))
                        }
                    }.disabled(!hasLiveEffectTarget || nativeEditorBusy || liveEffect?.pluginLocked == true)
                    StudioButton("Gỡ", kind: .danger, width: 64, height: 32, isDisabled: !hasLiveEffectTarget || nativeEditorBusy) {
                        guard hasLiveEffectTarget else { return }
                        flushNativeParameters()
                        state.activePluginModal = nil
                        state.dispatchPluginUIAction("plugin.ui.removeEffect", payload: ["effectId": state.liveSelectedEffectID ?? ""], message: "Đã gỡ \(pluginName) khỏi chuỗi")
                    }
                    Spacer()
                    StudioButton("Đóng", kind: .primary, width: 84, height: 32, pluginStyle: true) {
                        state.activePluginModal = nil
                    }
                }
            }
            .padding(24)
            .frame(width: 620)
            .background(RoundedRectangle(cornerRadius: 12).fill(StudioColors.bg))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(StudioColors.pluginBorder, lineWidth: 1))
        }
        .onChange(of: state.livePluginCompletedParameterSaves) { _, completed in
            for operation in inFlightParameterSaves where completed.contains(operation.token) {
                for (id, value) in operation.values where pendingNativeParameters[id] == value && inFlightParameterSaves.last(where: { $0.values[id] != nil })?.token == operation.token {
                    pendingNativeParameters.removeValue(forKey: id)
                }
                state.livePluginPendingParameterSaves.remove(operation.token)
                state.livePluginCompletedParameterSaves.remove(operation.token)
            }
            inFlightParameterSaves.removeAll { completed.contains($0.token) }
        }
        .onDisappear {
            parameterSaveTask?.cancel()
            flushNativeParameters()
            if !StudioRenderEnvironment.isSnapshotMode, state.liveProjectId == projectID, isNativeEditing {
                state.dispatchPluginUIAction("plugin.ui.editorClose", payload: ["effectId": effectID ?? "", "apply": "false"])
            }
            for operation in inFlightParameterSaves {
                state.livePluginPendingParameterSaves.remove(operation.token)
                state.livePluginCompletedParameterSaves.remove(operation.token)
            }
        }
    }
}

public struct PluginResolveRequiredModal: View {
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
                HStack(spacing: 10) {
                    StudioIcon(.warning, size: 22, color: StudioColors.amber)
                    Text("Plugin bắt buộc chưa sẵn sàng")
                        .studioFont(18, weight: .semibold)
                        .foregroundStyle(StudioColors.pluginInk)
                    Spacer()
                    Button { state.activePluginModal = nil } label: {
                        StudioIcon(.close, size: 18, color: StudioColors.muted)
                    }.buttonStyle(.plain)
                }

                Text("Dự án sử dụng \(pluginName) nhưng plugin này chưa được cài hoặc bị vô hiệu hóa trên máy.")
                    .studioFont(13)
                    .foregroundStyle(StudioColors.muted)

                Rectangle().fill(StudioColors.pluginRowDivider).frame(height: 1)

                HStack(spacing: 10) {
                    Spacer()
                    StudioButton("Mở chỉ xem", kind: .secondary, height: 34, pluginStyle: true) {
                        state.activePluginModal = nil
                        state.dispatchPluginUIAction("plugin.ui.resolveRequired", payload: ["resolutionId": state.liveSelectedEffectID ?? pluginName, "choice": "bypass"], message: "Đã bỏ qua plugin thiếu để mở dự án")
                    }
                    StudioButton("Liên kết lại", kind: .secondary, height: 34, pluginStyle: true) {
                        state.activePluginModal = .missing(pluginName: pluginName)
                    }
                    StudioButton("Thay bằng Native DSP", kind: .primary, height: 34, pluginStyle: true) {
                        state.activePluginModal = nil
                        state.dispatchPluginUIAction("plugin.ui.resolveRequired", payload: ["resolutionId": state.liveSelectedEffectID ?? pluginName, "choice": "native"], message: "Đã thay \(pluginName) bằng Native DSP")
                    }
                }
            }
            .padding(24)
            .frame(width: 540)
            .background(RoundedRectangle(cornerRadius: 12).fill(StudioColors.bg))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(StudioColors.pluginBorder, lineWidth: 1))
        }
    }
}

public struct PluginMissingPlaceholderView: View {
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
                    Text("Không tìm thấy plugin · \(pluginName)")
                        .studioFont(18, weight: .semibold)
                        .foregroundStyle(StudioColors.pluginInk)
                    Spacer()
                    Button { state.activePluginModal = nil } label: {
                        StudioIcon(.close, size: 18, color: StudioColors.muted)
                    }.buttonStyle(.plain)
                }

                Text("Giữ nguyên thông số đã lưu của slot. Bạn có thể liên kết lại đường dẫn hoặc thay bằng bộ xử lý khác.")
                    .studioFont(13)
                    .foregroundStyle(StudioColors.muted)

                let hasExternalTarget = StudioRenderEnvironment.isSnapshotMode
                    || state.liveEffects.contains(where: { $0.id == state.liveSelectedEffectID && $0.type == "external_plugin" })
                HStack(spacing: 10) {
                    Spacer()
                    StudioButton("Thay thế", kind: .secondary, height: 34, isDisabled: !hasExternalTarget, pluginStyle: true) {
                        guard hasExternalTarget else { return }
                        if !StudioRenderEnvironment.isSnapshotMode {
                            state.pendingReplaceEffectID = state.liveSelectedEffectID
                        }
                        state.activePluginModal = .picker(targetName: pluginName, targetID: state.liveEffects.first { $0.id == state.liveSelectedEffectID }?.targetId)
                    }
                    StudioButton("Liên kết lại plugin", kind: .primary, height: 34, isDisabled: !hasExternalTarget, pluginStyle: true) {
                        guard hasExternalTarget else { return }
                        let iid = state.pluginItems.first(where: { $0.name == pluginName })?.id ?? ""
                        state.activePluginModal = nil
                        state.dispatchPluginUIAction("plugin.ui.relink", payload: ["effectId": state.liveSelectedEffectID ?? "", "installationId": iid], message: "Đã liên kết lại \(pluginName)")
                    }
                }
            }
            .padding(24)
            .frame(width: 500)
            .background(RoundedRectangle(cornerRadius: 12).fill(StudioColors.bg))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(StudioColors.pluginBorder, lineWidth: 1))
        }
    }
}

public struct PluginScanRootsModal: View {
    public var state: StudioUIState
    @State private var newPath = "~/Library/Audio/Plug-Ins/VST3"

    public init(state: StudioUIState) {
        self.state = state
    }

    public var body: some View {
        ZStack {
            StudioColors.pluginScrim.ignoresSafeArea().onTapGesture { state.activePluginModal = nil }
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text("Thư mục quét plugin")
                        .studioFont(18, weight: .semibold)
                        .foregroundStyle(StudioColors.pluginInk)
                    Spacer()
                    Button { state.activePluginModal = nil } label: {
                        StudioIcon(.close, size: 18, color: StudioColors.muted)
                    }.buttonStyle(.plain)
                }

                VStack(spacing: 8) {
                    ForEach(state.pluginScanRoots, id: \.self) { root in
                        HStack {
                            StudioIcon(.folder, size: 16, color: StudioColors.muted)
                            Text(state.pluginRootLabels[root] ?? root)
                                .font(.system(size: 12, design: .monospaced))
                                .foregroundStyle(StudioColors.pluginInk)
                            Spacer()
                            StudioButton("Xóa", kind: .secondary, width: 64, height: 28, pluginStyle: true) {
                                if StudioRenderEnvironment.isSnapshotMode { state.pluginScanRoots.removeAll { $0 == root } }
                                state.dispatchPluginUIAction("plugin.ui.removeRoot", payload: ["locatorToken": root])
                            }
                        }
                        .padding(.horizontal, 10)
                        .frame(height: 38)
                        .background(RoundedRectangle(cornerRadius: 7).fill(StudioColors.pluginSide))
                    }
                }

                HStack(spacing: 8) {
                    TextField("Đường dẫn thư mục plugin…", text: $newPath)
                        .textFieldStyle(.roundedBorder)
                    StudioButton("Thêm thư mục", kind: .primary, width: 130, height: 32, pluginStyle: true) {
                        let trimmed = newPath.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !StudioRenderEnvironment.isSnapshotMode { state.dispatchPluginUIAction("plugin.ui.addRoot", payload: ["directoryHint": trimmed]); return }
                        guard !trimmed.isEmpty, !state.pluginScanRoots.contains(trimmed) else { return }
                        state.pluginScanRoots.append(trimmed)
                        state.dispatchPluginUIAction("plugin.ui.addRoot", message: "Đã thêm thư mục \(trimmed)")
                    }
                }

                HStack {
                    Spacer()
                    StudioButton("Đóng", kind: .secondary, width: 90, height: 32, pluginStyle: true) {
                        state.activePluginModal = nil
                    }
                }
            }
            .padding(24)
            .frame(width: 560)
            .background(RoundedRectangle(cornerRadius: 12).fill(StudioColors.bg))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(StudioColors.pluginBorder, lineWidth: 1))
        }
    }
}
