import SwiftUI
import StudioDesignSystem
import StudioFixtures

public struct EffectEditorView: View {
    public var state: StudioUIState
    public let spec: EffectSpec
    public var sidebarWidth: CGFloat

    @State private var activeMode: String
    @State private var activeBand = StudioRenderEnvironment.isSnapshotMode ? "Dải 2" : "Dải 1"
    @State private var selectedBandID: String?
    @State private var touchedSourceControls = Set<String>()
    #if DEBUG
    var onHydrateForTesting: ((EffectEditorView) -> Void)?
    #endif

    private var isSourceEditor: Bool { spec.id == .a87_phase || spec.id == .a90_parallel }

    @State private var editedRegions = Set<String>()
    @State private var liveSelectValues: [String: String] = [:]
    @State private var sourceSelections: [String: EffectSourceSelection] = [:]

    private var sourceNodes: [(String, String)] {
        (state.liveTracks.map { ($0.id, $0.name) } + state.liveRoutingNodes.map { ($0.id, $0.name) }).filter { $0.0 != resolvedTargetID }
    }

    public init(state: StudioUIState, spec: EffectSpec, sidebarWidth: CGFloat = StudioMetrics.sidebarWidth) {
        self.state = state
        self.spec = spec
        self.sidebarWidth = sidebarWidth
        self._activeMode = State(initialValue: spec.activeMode)
    }

    private var canonicalEffectType: String {
        StudioRegistryStore.shared.effectGroup(forArtboardID: spec.id)?.id ?? "parametric_eq"
    }

    private var allArtboardGroupIDs: [String] {
        var ids: [String] = [canonicalEffectType]
        if let num = spec.id.rawValue.split(separator: "-").first.flatMap({ Int($0) }) {
            for grp in StudioRegistryStore.shared.effectGroups(forArtboardNumber: num) where !ids.contains(grp.id) {
                ids.append(grp.id)
            }
        }
        return ids
    }

    private var masterContext: String? {
        if case let .effectEditor(id, master?) = state.currentRoute, id == spec.id { return master }
        return spec.isMastering ? state.liveMasterBusID : nil
    }

    private var resolvedTargetID: String {
        if let masterContext { return masterContext }
        if spec.isMastering { return "" }
        return state.liveSelectedTrackID ?? state.liveTracks.first?.id ?? ""
    }

    private var variantPairs: [(groupID: String, label: String)] {
        switch spec.id {
        case .a82_gate_expander: [("expander", "Expander"), ("gate", "Gate")]
        case .a142_declick: [("declick", "De-click"), ("decrackle", "De-crackle")]
        case .a144_plosive_breath: [("deplosive", "De-plosive"), ("breath", "Breath")]
        default: []
        }
    }

    private var activeVariantGroupID: String? {
        guard !StudioRenderEnvironment.isSnapshotMode,
              let kindCtrl = spec.controls.first(where: { EffectParamCodec.foldVietnamese($0.label) == "kieu" }) else {
            return nil
        }
        let chosen = liveSelectValues[scopedKey(for: kindCtrl)] ?? kindCtrl.value
        return EffectParamCodec.variantGroupID(for: spec.id, kindLabel: chosen)
    }

    private var activeCanonicalGroupID: String {
        activeVariantGroupID ?? canonicalEffectType
    }

    private func resolveParameter(forLabel label: String) -> (groupID: String, entry: DSPParameterEntry)? {
        if let variant = activeVariantGroupID {
            if EffectParamCodec.foldVietnamese(label) == "kieu" { return nil }
            return StudioRegistryStore.shared.dspParameter(inGroup: variant, forLabel: label).map { (variant, $0) }
        }
        return StudioRegistryStore.shared.dspParameter(forArtboardID: spec.id, label: label)
    }

    private func persistedEffect(forGroup groupID: String) -> LiveEffectItem? {
        if groupID == activeCanonicalGroupID,
           let sel = state.liveSelectedEffectID,
           let byId = state.liveEffects.first(where: { $0.id == sel && $0.targetId == resolvedTargetID && $0.type == groupID }) {
            return byId
        }
        return state.liveEffects.first(where: { $0.targetId == resolvedTargetID && $0.type == groupID })
    }

    private var persistedEffect: LiveEffectItem? {
        persistedEffect(forGroup: activeCanonicalGroupID)
    }

    private var resolvedEffectID: String {
        persistedEffect?.id ?? activeCanonicalGroupID
    }

    private func scopedKey(for ctrl: EffectParamSpec) -> String {
        "\(state.liveProjectId ?? "none")::\(resolvedTargetID)::\(resolvedEffectID)::\(spec.id.rawValue).\(ctrl.id)"
    }

    private var contextEffects:[LiveEffectItem] { state.liveEffects.filter { $0.targetId == resolvedTargetID && allArtboardGroupIDs.contains($0.type) } }
    private var selectedBandIndex:Int {
        if StudioRenderEnvironment.isSnapshotMode { return max(0,(Int(activeBand.replacingOccurrences(of:"Dải ",with:"")) ?? 2)-1) }
        return persistedEffect?.bands.firstIndex(where:{ $0.id == selectedBandID }) ?? 0
    }

    private func hydrateFromPersistedEffect() {
        guard !StudioRenderEnvironment.isSnapshotMode else { return }
        editedRegions = []
        touchedSourceControls = []
        sourceSelections = [:]
        if !variantPairs.isEmpty,
           let kindCtrl = spec.controls.first(where: { EffectParamCodec.foldVietnamese($0.label) == "kieu" }) {
            let kindKey = scopedKey(for: kindCtrl)
            if liveSelectValues[kindKey] == nil {
                let selectedMatch = variantPairs.first { pair in
                    if let eff = persistedEffect(forGroup: pair.groupID),
                       eff.id == state.liveSelectedEffectID,
                       eff.mode != "off" { return true }
                    return false
                }
                let activeMatch = variantPairs.first { pair in
                    if let eff = persistedEffect(forGroup: pair.groupID), eff.mode != "off" { return true }
                    return false
                }
                let anyMatch = variantPairs.first { persistedEffect(forGroup: $0.groupID) != nil }
                if let resolved = selectedMatch ?? activeMatch ?? anyMatch {
                    liveSelectValues[kindKey] = resolved.label
                }
            }
        }
        if let eff = persistedEffect {
            activeMode = eff.mode == "auto" ? "Tự động" : (eff.mode == "off" ? "Tắt" : "Thủ công")
        } else {
            activeMode = spec.activeMode
        }
        for ctrl in spec.controls where ctrl.kind != .read {
            let key = scopedKey(for: ctrl)
            let foldedLabel = EffectParamCodec.foldVietnamese(ctrl.label)
            if spec.id == .a13_pitch_timing && ctrl.kind == .toggle && foldedLabel.contains("pitch") {
                if let eff = persistedEffect(forGroup: "pitch") {
                    state.effectCheckboxValues[key] = (eff.mode != "off")
                } else {
                    state.effectCheckboxValues[key] = EffectParamCodec.mapBoolean(ctrl.value)
                }
                continue
            }
            if spec.id == .a88_timing && ctrl.kind == .toggle && foldedLabel.contains("bieu dien") {
                if let eff = persistedEffect(forGroup: "timing") {
                    state.effectCheckboxValues[key] = (eff.mode != "off")
                } else {
                    state.effectCheckboxValues[key] = EffectParamCodec.mapBoolean(ctrl.value)
                }
                continue
            }
            guard let resolved = resolveParameter(forLabel: ctrl.label) else { continue }
            let entry = resolved.entry
            if let eff = persistedEffect(forGroup: resolved.groupID) {
                if spec.id == .a13_pitch_timing && foldedLabel.contains("key") {
                    if let keyVal = eff.params["pitch.key"], !keyVal.isEmpty {
                        if keyVal.lowercased() == "auto" {
                            liveSelectValues[key] = "Auto"
                        } else if let scaleVal = eff.params["pitch.scale"], !scaleVal.isEmpty {
                            liveSelectValues[key] = "\(keyVal) \(scaleVal)"
                        } else {
                            liveSelectValues[key] = keyVal
                        }
                        continue
                    }
                }
                if entry.id == "limiter.release" {
                    if eff.params["limiter.adaptiveRelease"] == "true" {
                        liveSelectValues[key] = "Auto"
                        continue
                    } else if let rawRel = eff.params["limiter.release"], let num = Double(rawRel) {
                        liveSelectValues[key] = "\(Int(num.rounded())) ms"
                        continue
                    }
                }
            }
            if ["offset_phase.source", "parallel_compression.source"].contains(entry.id) {
                sourceSelections[key] = EffectSourceSelection(effect: persistedEffect(forGroup: resolved.groupID), parameter: entry.id)
                continue
            }
            if let eff = persistedEffect(forGroup: resolved.groupID), let rawVal = eff.params[entry.id] {
                if entry.type == "object", entry.reference == "region" {
                    liveSelectValues[key] = rawVal == "null" ? "Toàn bộ track" : (rawVal.hasPrefix("{") ? "Vùng đã chọn":"Vùng chưa xác định")
                    continue
                }
                switch ctrl.kind {
                case .slider:
                    if let num = Double(rawVal), let lo = entry.min, let hi = entry.max, hi > lo {
                        state.effectSliderValues[key] = CGFloat(min(1.0, max(0.0, (num - lo) / (hi - lo))))
                    }
                case .toggle:
                    if entry.id == "dc_offset.cutoff" {
                        state.effectCheckboxValues[key] = (eff.mode != "off")
                    } else {
                        state.effectCheckboxValues[key] = (rawVal == "true" || rawVal == "1")
                    }
                case .select:
                    liveSelectValues[key] = rawVal
                default:
                    break
                }
            } else if ctrl.kind == .toggle, entry.id == "dc_offset.cutoff", let eff = persistedEffect(forGroup: "dc_offset") {
                state.effectCheckboxValues[key] = (eff.mode != "off")
            } else {
                // Reset to physical fixture default so state never leaks across tracks/projects/undo.
                switch ctrl.kind {
                case .slider:
                    state.effectSliderValues[key] = EffectParamCodec.defaultProgress(for: ctrl, entry: entry, sampleRate: state.liveProjectSampleRate)
                case .toggle:
                    state.effectCheckboxValues[key] = EffectParamCodec.mapBoolean(ctrl.value)
                case .select:
                    liveSelectValues[key] = ctrl.value
                default:
                    break
                }
            }
        }
        if spec.id == .a10_eq {
            if !(persistedEffect?.bands.contains { $0.id == selectedBandID } ?? false) { selectedBandID=persistedEffect?.bands.first?.id }
            hydrateSelectedEQBandControls()
        }
        #if DEBUG
        onHydrateForTesting?(self)
        #endif
    }

    private func hydrateSelectedEQBandControls() {
        guard !StudioRenderEnvironment.isSnapshotMode,
              let bands = persistedEffect?.bands, !bands.isEmpty else { return }
        let idx = selectedBandIndex
        guard idx < bands.count else { return }
        let b = bands[idx]
        for ctrl in spec.controls {
            let key = scopedKey(for: ctrl)
            guard let resolved = StudioRegistryStore.shared.dspParameter(forArtboardID: spec.id, label: ctrl.label) else { continue }
            let entry = resolved.entry
            switch entry.id {
            case "parametric_eq.frequency":
                if let lo = entry.min, let hi = entry.max, hi > lo {
                    state.effectSliderValues[key] = CGFloat(min(1.0, max(0.0, (b.frequency - lo) / (hi - lo))))
                }
            case "parametric_eq.gain":
                if let lo = entry.min, let hi = entry.max, hi > lo {
                    state.effectSliderValues[key] = CGFloat(min(1.0, max(0.0, (b.gain - lo) / (hi - lo))))
                }
            case "parametric_eq.q":
                if let lo = entry.min, let hi = entry.max, hi > lo {
                    state.effectSliderValues[key] = CGFloat(min(1.0, max(0.0, (b.q - lo) / (hi - lo))))
                }
            case "parametric_eq.filterType":
                liveSelectValues[key] = b.filterType
            case "parametric_eq.bandEnabled":
                state.effectCheckboxValues[key] = b.isEnabled
            default:
                break
            }
        }
    }

    private func markTouched(_ control: EffectParamSpec) {
        if isSourceEditor { touchedSourceControls.insert(scopedKey(for: control)) }
    }

    func setControlToggle(_ on: Bool, for control: EffectParamSpec) {
        state.effectCheckboxValues[scopedKey(for: control)] = on
        markTouched(control)
    }

    func setControlProgress(_ progress: CGFloat, for control: EffectParamSpec) {
        state.effectSliderValues[scopedKey(for: control)] = progress
        markTouched(control)
    }

    func selectSource(_ chosen: String, for control: EffectParamSpec) {
        guard let selection = EffectSourceSelection.chosen(chosen, nodes: sourceNodes, none: state.t("Không có")) else { return }
        sourceSelections[scopedKey(for: control)] = selection
        markTouched(control)
    }

    func selectControlOption(_ chosen: String, for control: EffectParamSpec) {
        liveSelectValues[scopedKey(for: control)] = chosen
        markTouched(control)
    }

    func buildGroupedParamsJSON() -> [(groupID: String, effectID: String, json: String)] {
        if isSourceEditor, let error = persistedEffect?.parameterReadError {
            state.showError(error)
            return []
        }
        var grouped = EffectParamCodec.buildGroupedParams(
            spec: spec,
            store: .shared,
            keyFor: { scopedKey(for: $0) },
            sliders: state.effectSliderValues,
            toggles: state.effectCheckboxValues,
            selects: liveSelectValues,
            sampleRate: state.liveProjectSampleRate
        )
        for group in ["pitch", "timing", "noise_reduction", "breath"] where grouped[group] != nil {
            let control = spec.controls.first { resolveParameter(forLabel: $0.label)?.entry.id == group + ".region" }
            let selected = control.map { liveSelectValues[scopedKey(for: $0)] ?? $0.value } ?? "Toàn bộ track"
            if selected == "Vùng chưa xác định",let raw=persistedEffect(forGroup:group)?.params[group+".region"] {
                grouped[group]?[group+".region"]=raw
                continue
            }
            if EffectParamCodec.foldVietnamese(selected).contains("vung da chon") {
                if !editedRegions.contains(group), let raw = persistedEffect(forGroup:group)?.params[group + ".region"],
                   let region = try? JSONSerialization.jsonObject(with:Data(raw.utf8)) as? [String:Int],
                   let start = region["startFrame"], let end = region["endFrame"], start < end {
                    grouped[group]?[group + ".region"] = region
                } else {
                    guard let start = state.liveSelectionStartSec, let end = state.liveSelectionEndSec, start < end else {
                        state.showError("effect.regionSelectionRequired")
                        return []
                    }
                    grouped[group]?[group + ".region"] = ["startFrame": Int((start * Double(state.liveProjectSampleRate)).rounded()), "endFrame": Int((end * Double(state.liveProjectSampleRate)).rounded())]
                }
            } else {
                grouped[group]?[group + ".region"] = NSNull()
            }
        }
        for group in ["offset_phase","parallel_compression"] where grouped[group] != nil {
            let key=group+".source"
            if let control=spec.controls.first(where: { resolveParameter(forLabel:$0.label)?.entry.id == key }) {
                let selection=sourceSelections[scopedKey(for:control)] ?? EffectSourceSelection(effect:persistedEffect(forGroup:group),parameter:key)
                grouped[group]?[key]=selection.foundation
            }
        }
        // Existing source effects send only edits; the backend preserves the typed merged baseline.
        if isSourceEditor {
            for group in ["offset_phase", "parallel_compression"] where grouped[group] != nil && persistedEffect(forGroup: group) != nil {
                let touchedParameters = Set(spec.controls.compactMap { control -> String? in
                    guard touchedSourceControls.contains(scopedKey(for: control)),
                          let resolved = resolveParameter(forLabel: control.label), resolved.groupID == group else { return nil }
                    return resolved.entry.id
                })
                grouped[group] = grouped[group]?.filter { touchedParameters.contains($0.key) }
            }
        }
        var results: [(groupID: String, effectID: String, json: String)] = []
        let orderedKeys = grouped.keys.sorted { lhs, rhs in
            if lhs == canonicalEffectType { return true }
            if rhs == canonicalEffectType { return false }
            return lhs < rhs
        }
        for groupID in orderedKeys {
            let allowsEmptyPatch = isSourceEditor && persistedEffect(forGroup: groupID) != nil && ["offset_phase", "parallel_compression"].contains(groupID)
            guard let bag = grouped[groupID], !bag.isEmpty || allowsEmptyPatch,
                  let data = try? JSONSerialization.data(withJSONObject: bag, options: [.sortedKeys]),
                  let str = String(data: data, encoding: .utf8) else { continue }
            let effId = persistedEffect(forGroup: groupID)?.id ?? groupID
            results.append((groupID: groupID, effectID: effId, json: str))
        }
        return results
    }

    func saveParameters(pitchUnlocked: Bool = false, timingUnlocked: Bool = false) {
        if !StudioRenderEnvironment.isSnapshotMode {
            let preparedSourcePayloads = isSourceEditor ? buildGroupedParamsJSON() : nil
            if let preparedSourcePayloads, preparedSourcePayloads.isEmpty { return }
            // Disable any persisted active sibling variant BEFORE saving the active variant
            // so liveSelectedEffectID stays anchored on the active variant.
            if !variantPairs.isEmpty {
                for pair in variantPairs where pair.groupID != activeCanonicalGroupID {
                    if let oldEff = persistedEffect(forGroup: pair.groupID), oldEff.mode != "off" {
                        state.dispatchAction("effect.setMode", payload: [
                            "effectId": oldEff.id,
                            "trackId": resolvedTargetID,
                            "effectType": pair.groupID,
                            "mode": "off",
                        ])
                    }
                }
            }
            let groupedPayloads = preparedSourcePayloads ?? buildGroupedParamsJSON()
            guard !groupedPayloads.isEmpty else { return }
            for item in groupedPayloads {
                var payload = [
                    "effectId": item.effectID,
                    "trackId": resolvedTargetID,
                    "effectType": item.groupID,
                    "paramsJson": item.json,
                ]
                if item.groupID == "parametric_eq", let bands = persistedEffect(forGroup: item.groupID)?.bands, !bands.isEmpty {
                    let index = selectedBandIndex
                    guard bands.indices.contains(index) else { state.toastMessage = state.t("Chọn dải EQ cần lưu."); return }
                    payload["bandId"] = bands[index].id
                }
                state.dispatchAction("effect.setParams", payload: payload)
            }
            if spec.id == .a12_restoration,
               let dcCtrl = spec.controls.first(where: { $0.kind == .toggle && StudioRegistryStore.shared.dspParameter(forArtboardID: spec.id, label: $0.label)?.entry.id == "dc_offset.cutoff" }) {
                let dcOn = state.effectCheckboxValues[scopedKey(for: dcCtrl)] ?? EffectParamCodec.mapBoolean(dcCtrl.value)
                state.dispatchAction("effect.setMode", payload: [
                    "effectId": persistedEffect(forGroup: "dc_offset")?.id ?? "dc_offset",
                    "trackId": resolvedTargetID,
                    "effectType": "dc_offset",
                    "mode": dcOn ? "manual" : "off",
                ])
            } else if spec.id == .a13_pitch_timing {
                state.dispatchAction("effect.setMode", payload: [
                    "effectId": persistedEffect(forGroup: "pitch")?.id ?? "pitch",
                    "trackId": resolvedTargetID,
                    "effectType": "pitch",
                    "mode": pitchUnlocked ? "manual" : "off",
                ])
            } else if spec.id == .a88_timing {
                state.dispatchAction("effect.setMode", payload: [
                    "effectId": persistedEffect(forGroup: "timing")?.id ?? "timing",
                    "trackId": resolvedTargetID,
                    "effectType": "timing",
                    "mode": timingUnlocked ? "manual" : "off",
                ])
            }
        } else {
            state.dispatchMockAction("effect.setParams", message: "Đã lưu thông số nháp cho \(spec.title)")
        }
    }

    public var body: some View {
        let projectSubtitle = StudioRenderEnvironment.isSnapshotMode
            ? "Beat + Vocal · 2 track · 48 kHz · Đã lưu"
            : "\(state.liveTracks.count) track · \(state.liveProjectSampleRate / 1000) kHz · \(state.liveSelectedMasteringProfile)"
        StudioShellView(
            title: state.selectedProjectName,
            subtitle: projectSubtitle,
            headerMode: .project(activeTab: (spec.isMastering || masterContext != nil) ? .mastering : .mixer, isLocked: false),
            sidebarWidth: sidebarWidth,
            sidebarSelection: .project(state.selectedProjectName),
            unreadNotifications: state.unreadNotifications,
            onSelectSidebar: { state.selectSidebar($0) },
            onToggleSidebar: { state.isSidebarCollapsed.toggle() },
            onOpenNotifications: { state.currentRoute = .tableOrDetail(.a124_notification_center) },
            onSelectProjectTab: { state.selectProjectTab($0) },
            onAddFile: { state.requestImportAudio() }
        ) {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(spec.title)
                            .studioFont(17, weight: .semibold)
                            .foregroundStyle(StudioColors.ink)
                        Text(spec.subtitle)
                            .studioFont(12)
                            .foregroundStyle(StudioColors.muted)
                    }
                    Spacer()
                    StudioPillTabs(labels: ["Tự động", "Thủ công", "Tắt"], active: activeMode) { chosen in
                        activeMode = chosen
                        if !StudioRenderEnvironment.isSnapshotMode {
                            let mode = chosen == "Tự động" ? "auto" : (chosen == "Tắt" ? "off" : "manual")
                            state.dispatchAction("effect.setMode", payload: [
                                "effectId": resolvedEffectID,
                                "trackId": resolvedTargetID,
                                "effectType": activeCanonicalGroupID,
                                "mode": mode,
                            ])
                        }
                    }
                }

                HStack(alignment: .top, spacing: 24) {
                    VStack(alignment: .leading, spacing: 14) {
                        StudioGraphView(kind: spec.graphKind)
                            .frame(width: 704, height: 390)

                        contextFooterBelowGraph

                        Spacer()

                        HStack(spacing: 10) {
                            StudioButton("Khôi phục mặc định", kind: .secondary, width: 164, height: 36) {
                                if !StudioRenderEnvironment.isSnapshotMode {
                                    state.pendingResetEffectContext = (effectId: resolvedEffectID, targetId: resolvedTargetID, effectType: activeCanonicalGroupID)
                                    let existingGroups = allArtboardGroupIDs.compactMap { grp -> (effectId: String, targetId: String, effectType: String)? in
                                        guard let eff = persistedEffect(forGroup: grp) else { return nil }
                                        return (effectId: eff.id, targetId: resolvedTargetID, effectType: grp)
                                    }
                                    state.pendingResetEffectGroups = existingGroups.isEmpty
                                        ? [(effectId: resolvedEffectID, targetId: resolvedTargetID, effectType: activeCanonicalGroupID)]
                                        : existingGroups
                                }
                                state.activeDialog = .a69_reset_effect
                            }
                            StudioButton("Khóa thông số", kind: .secondary, icon: .lock, width: 152, height: 36) {
                                state.currentRoute = .tableOrDetail(.a127_effect_locks)
                            }
                        }
                    }

                    Rectangle().fill(StudioColors.line).frame(width: 1, height: 590)

                    VStack(alignment: .leading, spacing: 12) {
                        Text("Thông số")
                            .studioFont(17, weight: .semibold)
                            .foregroundStyle(StudioColors.ink)

                        let pitchUnlocked: Bool = {
                            guard !StudioRenderEnvironment.isSnapshotMode,
                                  spec.id == .a13_pitch_timing,
                                  let pCtrl = spec.controls.first(where: { $0.kind == .toggle && EffectParamCodec.foldVietnamese($0.label).contains("pitch") }) else {
                                return false
                            }
                            return state.effectCheckboxValues[scopedKey(for: pCtrl)] ?? EffectParamCodec.mapBoolean(pCtrl.value)
                        }()
                        let timingUnlocked: Bool = {
                            guard !StudioRenderEnvironment.isSnapshotMode,
                                  spec.id == .a88_timing,
                                  let tCtrl = spec.controls.first(where: { $0.kind == .toggle && EffectParamCodec.foldVietnamese($0.label).contains("bieu dien") }) else {
                                return false
                            }
                            return state.effectCheckboxValues[scopedKey(for: tCtrl)] ?? EffectParamCodec.mapBoolean(tCtrl.value)
                        }()
                        let dynamicUnlock = pitchUnlocked || timingUnlocked
                        ForEach(spec.controls) { param in
                            let resolvedParam = StudioRenderEnvironment.isSnapshotMode ? nil : resolveParameter(forLabel: param.label)
                            let entry = resolvedParam?.entry
                            let tip = StudioRenderEnvironment.isSnapshotMode ? nil : StudioRegistryStore.shared.dspTooltip(forLabel: param.label, languageCode: state.language == .en ? "en" : "vi")
                            let sliderKey = StudioRenderEnvironment.isSnapshotMode ? "\(spec.id.rawValue).\(param.id)" : scopedKey(for: param)
                            let resolvedProgress: CGFloat = {
                                if StudioRenderEnvironment.isSnapshotMode { return state.effectSliderValues[sliderKey] ?? 0.44 }
                                return state.effectSliderValues[sliderKey] ?? EffectParamCodec.defaultProgress(for: param, entry: entry, sampleRate: state.liveProjectSampleRate)
                            }()
                            let isBandSelector = !StudioRenderEnvironment.isSnapshotMode && spec.id == .a10_eq && EffectParamCodec.foldVietnamese(param.label) == "dai dang chon"
                            let bandChoices = (persistedEffect?.bands ?? []).indices.map { "\($0+1) / \(persistedEffect?.bands.count ?? 0)" }
                            let displayValue: String = {
                                if StudioRenderEnvironment.isSnapshotMode { return param.value }
                                if isBandSelector { return bandChoices.indices.contains(selectedBandIndex) ? bandChoices[selectedBandIndex] : state.t("Chưa chọn dải EQ hợp lệ") }
                                switch param.kind {
                                case .toggle:
                                    let on = state.effectCheckboxValues[sliderKey] ?? EffectParamCodec.mapBoolean(param.value)
                                    return on ? "Bật" : "Tắt"
                                case .select:
                                    if let entry, ["offset_phase.source", "parallel_compression.source"].contains(entry.id) {
                                        if persistedEffect?.parameterReadError != nil { return state.t("Chưa xác minh nguồn") }
                                        let selection = sourceSelections[sliderKey] ?? EffectSourceSelection(effect: persistedEffect, parameter: entry.id)
                                        return selection.label(nodes: sourceNodes, none: state.t("Không có"))
                                    }
                                    return liveSelectValues[sliderKey] ?? param.value
                                case .slider:
                                    if let entry, let lo = entry.min, let hi = entry.max, let p = state.effectSliderValues[sliderKey] {
                                        let v = lo + Double(p) * (hi - lo)
                                        if entry.id == "offset_phase.offsetFrames" && spec.id == .a88_timing {
                                            let ms = v * 1000.0 / Double(max(1, state.liveProjectSampleRate))
                                            return String(format: "%.1f ms", ms)
                                        }
                                        let unit = entry.unit.map { " \($0)" } ?? ""
                                        return String(format: "%.1f%@", v, unit)
                                    }
                                    return param.value
                                default:
                                    return param.value
                                }
                            }()
                            let isPitchPermissionToggle = spec.id == .a13_pitch_timing && param.kind == .toggle && EffectParamCodec.foldVietnamese(param.label).contains("pitch")
                            let isTimingPermissionToggle = spec.id == .a88_timing && param.kind == .toggle && EffectParamCodec.foldVietnamese(param.label).contains("bieu dien")
                            StudioControlRow(
                                label: param.label,
                                value: displayValue,
                                kind: param.kind,
                                isDisabled: (param.isDisabled && !dynamicUnlock) || (activeMode == "Tắt" && !isPitchPermissionToggle && !isTimingPermissionToggle),
                                sliderProgress: resolvedProgress,
                                options: StudioRenderEnvironment.isSnapshotMode ? [] : (isBandSelector ? bandChoices : ((entry?.id == "offset_phase.source" || entry?.id == "parallel_compression.source") ? [state.t("Không có")] + sourceNodes.map { "\($0.1) [\($0.0)]" } : EffectParamCodec.selectOptions(for:param,entry:entry,artboardID:spec.id,trackNames:state.liveTracks.map(\.name)))),
                                onToggle: { on in
                                    setControlToggle(on, for: param)
                                    if !StudioRenderEnvironment.isSnapshotMode && isPitchPermissionToggle && on {
                                        let tr = state.liveTracks.first(where: { $0.id == resolvedTargetID }) ?? state.liveTracks.first
                                        let startFrame = tr?.offsetFrames ?? 0
                                        let endFrame = startFrame + Int64(max(1.0, (tr?.durationSec ?? 1.0) * Double(state.liveProjectSampleRate)))
                                        state.dispatchAction("pitch.allow", payload: [
                                            "trackId": tr?.id ?? resolvedTargetID,
                                            "sourceHash": tr?.sha256 ?? "",
                                            "startFrame": String(startFrame),
                                            "endFrame": String(endFrame),
                                        ])
                                        if activeMode == "Tắt" { activeMode = "Thủ công" }
                                    }
                                    if !StudioRenderEnvironment.isSnapshotMode && isTimingPermissionToggle && on {
                                        let tr = state.liveTracks.first(where: { $0.id == resolvedTargetID }) ?? state.liveTracks.first
                                        let startFrame = tr?.offsetFrames ?? 0
                                        let endFrame = startFrame + Int64(max(1.0, (tr?.durationSec ?? 1.0) * Double(state.liveProjectSampleRate)))
                                        state.dispatchAction("timing.allow", payload: [
                                            "trackId": tr?.id ?? resolvedTargetID,
                                            "sourceHash": tr?.sha256 ?? "",
                                            "startFrame": String(startFrame),
                                            "endFrame": String(endFrame),
                                        ])
                                        if activeMode == "Tắt" { activeMode = "Thủ công" }
                                    }
                                },
                                onChangeProgress: { p in
                                    setControlProgress(p, for: param)
                                },
                                onSelectOption: { chosen in
                                    if let entry,["offset_phase.source","parallel_compression.source"].contains(entry.id) {
                                        selectSource(chosen, for: param)
                                        return
                                    }
                                    if isBandSelector,let index=bandChoices.firstIndex(of:chosen),let bands=persistedEffect?.bands,bands.indices.contains(index) {
                                        selectedBandID=bands[index].id;hydrateSelectedEQBandControls();return
                                    }
                                    selectControlOption(chosen, for: param)
                                    if let entry,entry.reference == "routing_node" { editedRegions.insert((resolvedParam?.groupID ?? activeCanonicalGroupID)+".source") }
                                    if let resolved = resolveParameter(forLabel:param.label), resolved.entry.reference == "region", resolved.entry.type == "object" { editedRegions.insert(resolved.groupID) }
                                    if !StudioRenderEnvironment.isSnapshotMode && EffectParamCodec.foldVietnamese(param.label) == "kieu" {
                                        hydrateFromPersistedEffect()
                                    }
                                }
                            )
                            .help(tip ?? "")
                        }

                        Spacer()

                        HStack {
                            Spacer()
                            StudioButton("Lưu thông số", kind: .secondary, width: 182, height: 36) {
                                saveParameters(pitchUnlocked: pitchUnlocked, timingUnlocked: timingUnlocked)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        } footer: {
            StudioTransportFooter(
                primaryTitle: "Tự động Mix & Master",
                secondaryTitle: "Nghe thử nhanh",
                isPlaying: state.isPlaying,
                seekProgress: StudioRenderEnvironment.isSnapshotMode ? 0.33 : state.livePlayheadProgress,
                timeLabel: StudioRenderEnvironment.isSnapshotMode ? "01:24 / 04:12" : state.liveTimeLabel ?? "00:00 / 00:00",
                onTogglePlay: { state.togglePlayback() },
                onSeek: { state.seekPlayback(to: $0) },
                onSecondary: { state.dispatchMockAction("processing.preview") },
                onPrimary: {
                    if !StudioRenderEnvironment.isSnapshotMode {
                        state.dispatchAction("processing.start", payload: ["styleTarget": state.liveSelectedMasteringProfile])
                    } else {
                        state.currentRoute = .results(stale: false)
                    }
                }
            )
        }
        .onAppear { hydrateFromPersistedEffect() }
        .onChange(of: contextEffects) { _, _ in hydrateFromPersistedEffect() }
        .onChange(of: state.liveSelectedTrackID) { _, _ in hydrateFromPersistedEffect() }
        .onChange(of: state.liveProjectId) { _, _ in hydrateFromPersistedEffect() }
        .onChange(of: state.liveSelectedEffectID) { _, _ in if isSourceEditor { hydrateFromPersistedEffect() } }
        .onChange(of: resolvedTargetID) { _, _ in if isSourceEditor { hydrateFromPersistedEffect() } }
    }

    @ViewBuilder
    private var contextFooterBelowGraph: some View {
        if spec.id == .a89_limiter {
            VStack(alignment: .leading, spacing: 12) {
                Text("Tắt limiter không tắt kiểm tra True Peak đầu ra. Nếu vượt ceiling, giảm gain hoặc chặn xuất.")
                    .studioFont(13)
                    .foregroundStyle(StudioColors.muted)
                    .frame(maxWidth: 680, alignment: .leading)
                StudioCheckbox(state.t("Kiểm tra an toàn đầu ra luôn bật"), isChecked: Binding(
                    get: { true }, set: { _ in }
                )).disabled(true)
            }
        } else if spec.id == .a10_eq {
            let liveBands = StudioRenderEnvironment.isSnapshotMode ? [] : (persistedEffect?.bands ?? [])
            let selectedBandIdx = selectedBandIndex
            let selectedLiveBand = liveBands.indices.contains(selectedBandIdx) ? liveBands[selectedBandIdx] : nil
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    StudioButton("Thêm dải", kind: .secondary, icon: .plus, width: 120, height: 36) {
                        let grouped = EffectParamCodec.buildGroupedParams(
                            spec: spec,
                            store: .shared,
                            keyFor: { scopedKey(for: $0) },
                            sliders: state.effectSliderValues,
                            toggles: state.effectCheckboxValues,
                            selects: liveSelectValues
                        )
                        let eqBag = grouped["parametric_eq"] ?? [:]
                        let freqStr = (eqBag["parametric_eq.frequency"] as? Double).map { String(format: "%.1f", $0) } ?? "320"
                        let gainStr = (eqBag["parametric_eq.gain"] as? Double).map { String(format: "%.2f", $0) } ?? "-2.0"
                        let qStr = (eqBag["parametric_eq.q"] as? Double).map { String(format: "%.2f", $0) } ?? "1.2"
                        let filterStr = (eqBag["parametric_eq.filterType"] as? String) ?? "bell"
                        state.dispatchAction("eq.addBand", payload: [
                            "effectId": resolvedEffectID,
                            "trackId": resolvedTargetID,
                            "effectType": "parametric_eq",
                            "frequency": freqStr,
                            "gain": gainStr,
                            "q": qStr,
                            "filterType": filterStr,
                        ])
                    }
                    StudioButton("Xóa dải", kind: .secondary, icon: .trash, width: 116, height: 36, isDisabled: !StudioRenderEnvironment.isSnapshotMode && selectedLiveBand == nil) {
                        guard let bandId = selectedLiveBand?.id else {
                            state.toastMessage = state.t("Chưa có dải EQ nào được lưu để xóa.")
                            return
                        }
                        state.dispatchAction("eq.removeBand", payload: [
                            "effectId": resolvedEffectID,
                            "trackId": resolvedTargetID,
                            "bandId": bandId,
                        ])
                    }
                }
                let labels = StudioRenderEnvironment.isSnapshotMode ? ["Dải 1","Dải 2","Dải 3","Dải 4"] : liveBands.indices.map { state.t("Dải") + " \($0+1)" }
                ScrollView(.horizontal) {
                    StudioPillTabs(labels:labels,active:StudioRenderEnvironment.isSnapshotMode ? activeBand : (labels.indices.contains(selectedBandIdx) ? labels[selectedBandIdx]:"")) { chosen in
                        if StudioRenderEnvironment.isSnapshotMode { activeBand=chosen }
                        else if let index=labels.firstIndex(of:chosen) { selectedBandID=liveBands[index].id;hydrateSelectedEQBandControls() }
                    }
                }.frame(height:32)
                let bandSummary: String = {
                    if StudioRenderEnvironment.isSnapshotMode { return "Dải 2 · Bell · 320 Hz · −2 dB" }
                    if let b = selectedLiveBand {
                        return "\(state.t("Dải")) \(selectedBandIdx+1) · \(b.filterType) · \(Int(b.frequency.rounded())) Hz · \(String(format: "%+.1f", b.gain)) dB"
                    }
                    return state.t("Chưa chọn dải EQ hợp lệ")
                }()
                Text(bandSummary)
                    .studioFont(13)
                    .foregroundStyle(StudioColors.muted)
            }
        } else if spec.graphKind == .compress || spec.graphKind == .limit || spec.graphKind == .gate {
            VStack(alignment: .leading, spacing: 10) {
                Text("Gain reduction")
                    .studioFont(13)
                    .foregroundStyle(StudioColors.muted)
                StudioProgressBar(progress: 0.30, height: 12, trackColor: StudioColors.soft, fillColor: Color(hex: 0x646464))
                    .frame(width: 704)
                Text("−3,2 dB · minh họa")
                    .studioFont(13, weight: .medium)
                    .foregroundStyle(StudioColors.ink)
                StudioCheckbox(state.t("Bù loudness khi nghe A/B"), isChecked: Binding(get:{ state.isLoudnessMatched },set:{ value in
                    state.isLoudnessMatched=value
                    if !StudioRenderEnvironment.isSnapshotMode { state.dispatchAction("playback.selectAB",payload:["side":state.abSelection,"timeSync":state.isTimeSynced ? "true":"false"]) }
                }))
            }
        } else if spec.graphKind == .automation {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    StudioButton("Thêm điểm", kind: .secondary, icon: .plus, width: 138, height: 36) {
                        state.activeDialog = .a128_automation_point
                    }
                    StudioButton("Xóa điểm", kind: .secondary, icon: .trash, width: 128, height: 36) {
                        var payload: [String: String] = [
                            "effectId": resolvedEffectID,
                            "trackId": resolvedTargetID,
                            "effectType": activeCanonicalGroupID,
                            "operation": "remove",
                            "value": "0",
                        ]
                        if let lastF = state.liveLastAutomationFrame {
                            payload["frame"] = String(lastF)
                        }
                        state.dispatchAction("automation.deletePoint", payload: payload)
                    }
                    StudioButton("Đặt lại đoạn", kind: .secondary, width: 158, height: 36) {
                        state.dispatchAction("automation.resetSegment", payload: [
                            "effectId": resolvedEffectID,
                            "trackId": resolvedTargetID,
                            "effectType": canonicalEffectType,
                            "operation": "reset",
                            "frame": "0",
                            "value": "0",
                        ])
                    }
                }
                Text("Intro · Verse · Chorus · Outro")
                    .studioFont(13)
                    .foregroundStyle(StudioColors.muted)
            }
        } else {
            VStack(alignment: .leading, spacing: 10) {
                StudioCheckbox(state.t("So sánh A/B tại cùng loudness"), isChecked: Binding(get:{ state.isLoudnessMatched },set:{ value in
                    state.isLoudnessMatched=value
                    if !StudioRenderEnvironment.isSnapshotMode { state.dispatchAction("playback.selectAB",payload:["side":state.abSelection,"timeSync":state.isTimeSynced ? "true":"false"]) }
                }))
                Text("Đồ thị và số liệu minh họa, không phải kết quả đo.")
                    .studioFont(12)
                    .foregroundStyle(StudioColors.muted)
            }
        }
    }
}
