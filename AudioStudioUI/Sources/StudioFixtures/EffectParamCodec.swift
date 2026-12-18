import Foundation
import StudioDesignSystem

/// Pure physical-unit codec mapping `EffectEditorView` UI controls to canonical `registries/dsp_parameters.json` types.
public enum EffectParamCodec {
    public static func foldVietnamese(_ raw: String) -> String {
        raw.replacingOccurrences(of: "đ", with: "d")
            .replacingOccurrences(of: "Đ", with: "d")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
    }

    public static func parsePhysicalNumber(_ raw: String, targetUnit: String? = nil, sampleRate: Int = 48000) -> Double? {
        let normalized = raw
            .replacingOccurrences(of: "\u{2212}", with: "-")
            .replacingOccurrences(of: "\u{2013}", with: "-")
            .replacingOccurrences(of: "\u{2014}", with: "-")
            .replacingOccurrences(of: ",", with: ".")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = normalized.lowercased()
        let folded = foldVietnamese(normalized)
        let unitLower = (targetUnit ?? "").lowercased()
        if unitLower == "%" {
            switch folded {
            case "tat", "off", "khong": return 0.0
            case "nhe", "low": return 25.0
            case "vua", "medium", "tu dong", "auto", "bat", "on": return 50.0
            case "manh", "high": return 75.0
            default: break
            }
        }
        if unitLower == "hz" {
            if folded == "bat" || folded == "on" { return 5.0 }
            if folded == "tat" || folded == "off" { return 1.0 }
        }
        if folded == "auto" || folded == "tu dong" || folded == "tat" || folded == "off" {
            return nil
        }
        // Extract first signed number token (handles "3:1", "+2 dB", "-18 dB", "3.2 kHz", "±2 dB")
        let pattern = #"[-+]?\d+(?:\.\d+)?"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: normalized, range: NSRange(normalized.startIndex..., in: normalized)),
              let range = Range(match.range, in: normalized),
              var value = Double(normalized[range]) else {
            return nil
        }
        if lower.contains("khz") && (unitLower.isEmpty || unitLower == "hz") {
            value *= 1000.0
        } else if unitLower == "ms" && lower.hasSuffix("s") && !lower.hasSuffix("ms") && !lower.contains("sample") && !lower.contains("lufs") {
            value *= 1000.0
        } else if unitLower == "frames" && lower.contains("ms") {
            value = value * Double(max(1, sampleRate)) / 1000.0
        }
        return value
    }

    public static func defaultProgress(for param: EffectParamSpec, entry: DSPParameterEntry?, sampleRate: Int = 48000) -> CGFloat {
        guard let entry, let lo = entry.min, let hi = entry.max, hi > lo else { return 0.5 }
        let rawVal = parsePhysicalNumber(param.value, targetUnit: entry.unit, sampleRate: sampleRate) ?? entry.defaultNumber ?? ((lo + hi) * 0.5)
        let clamped = min(hi, max(lo, rawVal))
        return CGFloat((clamped - lo) / (hi - lo))
    }

    public static func variantGroupID(for artboard: ArtboardID, kindLabel: String?) -> String? {
        let folded = foldVietnamese(kindLabel ?? "")
        switch artboard {
        case .a82_gate_expander:
            return folded.contains("gate") ? "gate" : "expander"
        case .a142_declick:
            return folded.contains("crackle") ? "decrackle" : "declick"
        case .a144_plosive_breath:
            return (folded.contains("breath") || folded.contains("hoi tho")) ? "breath" : "deplosive"
        default:
            return nil
        }
    }

    public static func selectOptions(
        for param: EffectParamSpec,
        entry: DSPParameterEntry?,
        artboardID: ArtboardID? = nil,
        trackNames: [String] = []
    ) -> [String] {
        let foldedLabel = foldVietnamese(param.label)
        if foldedLabel == "kieu" {
            switch artboardID {
            case .a82_gate_expander: return ["Expander", "Gate"]
            case .a142_declick: return ["De-click", "De-crackle"]
            case .a144_plosive_breath: return ["De-plosive", "Breath"]
            default: break
            }
        }
        if artboardID == .a13_pitch_timing && foldedLabel.contains("key") || entry?.id == "pitch.key" {
            return [
                "Auto",
                "C major", "C minor", "D major", "D minor", "E major", "E minor",
                "F major", "F minor", "G major", "G minor", "A major", "A minor",
                "B major", "B minor",
            ]
        }
        if entry?.type == "object", entry?.reference == "region" { return ["Toàn bộ track", "Vùng đã chọn"] }
        switch entry?.id {
        case "dehum.mode":
            return ["Tự động", "50 Hz", "60 Hz", "Tùy chỉnh"]
        case "declick.amount", "declip.strength", "deplosive.sensitivity", "breath.amount", "dereverb.strength":
            return ["Tắt", "Nhẹ", "Vừa", "Mạnh", "Tự động"]
        case "sidechain.source", "offset_phase.source", "parallel_compression.source", "reverb.duckSource", "delay.duckSource":
            var list = trackNames.filter { !$0.isEmpty }
            if list.isEmpty {
                list = ["Lead Vocal", "Instrumental", "Drum Bus", "Kick", "Bass", "Mic 2"]
            }
            if !param.value.isEmpty && !list.contains(param.value) {
                list.insert(param.value, at: 0)
            }
            return list
        case "breath.region", "noise_reduction.region":
            var list = ["Toàn bộ track", "Vùng đã chọn", "Intro", "Verse", "Chorus", "Outro"]
            if !param.value.isEmpty && !list.contains(param.value) {
                list.insert(param.value, at: 0)
            }
            return list
        default:
            break
        }
        if let enums = entry?.enumValues, !enums.isEmpty {
            return enums
        }
        if entry?.type == "boolean" {
            return ["Tự động", "Bật", "Tắt"]
        }
        switch entry?.id {
        case "reverb.highPass", "delay.highPass":
            return ["60 Hz", "80 Hz", "120 Hz", "180 Hz", "250 Hz", "400 Hz"]
        case "reverb.lowPass", "delay.lowPass":
            return ["4 kHz", "7 kHz", "10 kHz", "14 kHz", "18 kHz"]
        case "limiter.release":
            return ["Auto", "20 ms", "50 ms", "100 ms", "250 ms", "500 ms"]
        case "dehum.frequency":
            return ["50 Hz", "60 Hz"]
        case "dehum.harmonics":
            return ["1", "2", "3", "4", "6", "8"]
        case "loudness.targetLUFS":
            return ["−14 LUFS", "−16 LUFS", "−18 LUFS", "−23 LUFS"]
        default:
            return param.value.isEmpty ? [] : [param.value]
        }
    }

    public static func mapBoolean(_ raw: String) -> Bool {
        let lower = foldVietnamese(raw)
        if ["tat", "false", "off", "0", "khong", "no"].contains(lower) {
            return false
        }
        return ["tu dong", "auto", "bat", "true", "on", "1", "co", "yes"].contains(lower)
    }

    public static func mapEnum(_ chosen: String, allowed: [String]) -> String {
        if let exact = allowed.first(where: { $0.caseInsensitiveCompare(chosen) == .orderedSame }) {
            return exact
        }
        let folded = foldVietnamese(chosen)
            .replacingOccurrences(of: "×", with: "x")
        let aliases: [String: [String]] = [
            "soft clip": ["soft_clip", "soft"],
            "hard clip": ["hard_clip", "hard"],
            "1/8 dotted": ["1/8d", "1/8_dotted"],
            "1/4 dotted": ["1/4d", "1/4_dotted"],
            "1/16 dotted": ["1/16d", "1/16_dotted"],
            "band / peak": ["band_peak", "peak"],
            "band / rms": ["band_rms", "rms"],
            "giu nguyen": ["normal", "none"],
            "dao pha": ["invert_all", "invert"],
            "split-band": ["split_band", "split"],
            "wideband": ["wideband", "wide"],
            "2x": ["2x", "2"],
            "4x": ["4x", "4"],
            "8x": ["8x", "8"],
            "1x": ["1x", "1"],
            "high pass": ["high_pass", "highpass"],
            "low pass": ["low_pass", "lowpass"],
            "high shelf": ["high_shelf", "highshelf"],
            "low shelf": ["low_shelf", "lowshelf"],
            "50 hz": ["50"],
            "60 hz": ["60"],
            "tu dong": ["auto"],
            "tuy chinh": ["custom"],
            "tu dong / vung chon": ["auto"],
            "vung chon": ["selection"],
        ]
        if let candidates = aliases[folded] {
            for cand in candidates {
                if let hit = allowed.first(where: { $0.caseInsensitiveCompare(cand) == .orderedSame }) {
                    return hit
                }
            }
        }
        let slug = folded
            .replacingOccurrences(of: " / ", with: "_")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "-", with: "_")
            .replacingOccurrences(of: " ", with: "_")
        if let hit = allowed.first(where: { $0.lowercased() == slug }) {
            return hit
        }
        let stripped = folded.replacingOccurrences(of: "x", with: "")
        if let hit = allowed.first(where: { $0.lowercased() == stripped }) {
            return hit
        }
        return allowed[0]
    }

    public static func encodeControlValue(
        param: EffectParamSpec,
        entry: DSPParameterEntry,
        sliderProgress: CGFloat?,
        toggleValue: Bool?,
        selectValue: String?,
        sampleRate: Int = 48000,
        allowDisabled: Bool = false
    ) -> Any? {
        guard param.kind != .read && (allowDisabled || !param.isDisabled) else { return nil }
        if entry.type == "object", entry.reference == "region" {
            // A selected region needs the actual timeline context supplied by the editor.
            return foldVietnamese(selectValue ?? param.value).contains("vung da chon") ? nil : NSNull()
        }
        switch param.kind {
        case .slider:
            let p = Double(sliderProgress ?? defaultProgress(for: param, entry: entry, sampleRate: sampleRate))
            let lo = entry.min ?? 0.0
            let hi = entry.max ?? 1.0
            var val = lo + p * (hi - lo)
            if let step = entry.step, step > 0 {
                val = (val / step).rounded() * step
            }
            val = min(hi, max(lo, val))
            return entry.type == "integer" ? Int(val.rounded()) : (val * 1000.0).rounded() / 1000.0
        case .toggle:
            let defaultOn = mapBoolean(param.value)
            let on = toggleValue ?? defaultOn
            if entry.type == "boolean" { return on }
            if entry.type == "integer" {
                let lo = entry.min ?? 0.0
                let hi = entry.max ?? 1.0
                let val = on ? (entry.defaultNumber ?? min(hi, max(lo, 1.0))) : min(hi, max(lo, 0.0))
                return Int(val.rounded())
            }
            if entry.type == "number" {
                let lo = entry.min ?? 0.0
                let hi = entry.max ?? 1.0
                let val = on ? (entry.defaultNumber ?? min(hi, max(lo, 1.0))) : min(hi, max(lo, 0.0))
                return (val * 1000.0).rounded() / 1000.0
            }
            if let allowed = entry.enumValues, !allowed.isEmpty {
                return on ? (allowed.last ?? allowed[0]) : allowed[0]
            }
            return on
        case .select:
            let chosen = selectValue ?? param.value
            if entry.type == "boolean" {
                return mapBoolean(chosen)
            }
            if entry.type == "number" || entry.type == "integer" {
                let lo = entry.min ?? -Double.greatestFiniteMagnitude
                let hi = entry.max ?? Double.greatestFiniteMagnitude
                let fallback = entry.defaultNumber ?? ((entry.min != nil && entry.max != nil) ? ((lo + hi) * 0.5) : 0.0)
                var val = parsePhysicalNumber(chosen, targetUnit: entry.unit, sampleRate: sampleRate) ?? fallback
                if let step = entry.step, step > 0 {
                    val = (val / step).rounded() * step
                }
                val = min(hi, max(lo, val))
                return entry.type == "integer" ? Int(val.rounded()) : (val * 1000.0).rounded() / 1000.0
            }
            if let allowed = entry.enumValues, !allowed.isEmpty {
                return mapEnum(chosen, allowed: allowed)
            }
            if entry.type == "string" {
                return chosen
            }
            return nil
        default:
            return nil
        }
    }

    @MainActor
    public static func buildGroupedParams(
        spec: EffectSpec,
        store: StudioRegistryStore = .shared,
        keyFor: (EffectParamSpec) -> String,
        sliders: [String: CGFloat],
        toggles: [String: Bool],
        selects: [String: String],
        sampleRate: Int = 48000
    ) -> [String: [String: Any]] {
        var grouped: [String: [String: Any]] = [:]
        let pitchUnlocked: Bool = {
            guard spec.id == .a13_pitch_timing,
                  let toggleCtrl = spec.controls.first(where: { $0.kind == .toggle && foldVietnamese($0.label).contains("pitch") }) else {
                return false
            }
            return toggles[keyFor(toggleCtrl)] ?? mapBoolean(toggleCtrl.value)
        }()
        let timingUnlocked: Bool = {
            guard spec.id == .a88_timing,
                  let toggleCtrl = spec.controls.first(where: { $0.kind == .toggle && foldVietnamese($0.label).contains("bieu dien") }) else {
                return false
            }
            return toggles[keyFor(toggleCtrl)] ?? mapBoolean(toggleCtrl.value)
        }()
        let dynamicUnlock = pitchUnlocked || timingUnlocked
        let forcedGroupID: String? = {
            guard let kindCtrl = spec.controls.first(where: { foldVietnamese($0.label) == "kieu" }) else {
                return nil
            }
            return variantGroupID(for: spec.id, kindLabel: selects[keyFor(kindCtrl)] ?? kindCtrl.value)
        }()

        for ctrl in spec.controls where ctrl.kind != .read && (dynamicUnlock || !ctrl.isDisabled) {
            let key = keyFor(ctrl)
            if spec.id == .a13_pitch_timing && foldVietnamese(ctrl.label).contains("key") {
                let chosen = (selects[key] ?? ctrl.value).trimmingCharacters(in: .whitespacesAndNewlines)
                let foldedChosen = foldVietnamese(chosen)
                var bag = grouped["pitch"] ?? [:]
                if foldedChosen == "auto" || foldedChosen == "tu dong" {
                    bag["pitch.key"] = "auto"
                } else {
                    let parts = chosen.split(separator: " ", maxSplits: 1).map(String.init)
                    if let keyNote = parts.first, !keyNote.isEmpty {
                        bag["pitch.key"] = keyNote
                        if parts.count > 1, !parts[1].isEmpty {
                            bag["pitch.scale"] = parts[1].lowercased()
                        }
                    }
                }
                if !bag.isEmpty { grouped["pitch"] = bag }
                continue
            }
            let resolved: (groupID: String, entry: DSPParameterEntry)?
            if let forcedGroupID {
                if foldVietnamese(ctrl.label) == "kieu" { continue }
                resolved = store.dspParameter(inGroup: forcedGroupID, forLabel: ctrl.label).map { (forcedGroupID, $0) }
            } else {
                resolved = store.dspParameter(forArtboardID: spec.id, label: ctrl.label)
            }
            guard let resolved else { continue }
            if resolved.entry.id == "limiter.release" {
                let chosen = selects[key] ?? ctrl.value
                let isAuto = foldVietnamese(chosen) == "auto" || foldVietnamese(chosen) == "tu dong"
                var bag = grouped[resolved.groupID] ?? [:]
                bag["limiter.adaptiveRelease"] = isAuto
                if let encoded = encodeControlValue(
                    param: ctrl,
                    entry: resolved.entry,
                    sliderProgress: sliders[key],
                    toggleValue: toggles[key],
                    selectValue: selects[key],
                    sampleRate: sampleRate,
                    allowDisabled: dynamicUnlock
                ) {
                    bag["limiter.release"] = encoded
                }
                grouped[resolved.groupID] = bag
                continue
            }
            if let encoded = encodeControlValue(
                param: ctrl,
                entry: resolved.entry,
                sliderProgress: sliders[key],
                toggleValue: toggles[key],
                selectValue: selects[key],
                sampleRate: sampleRate,
                allowDisabled: dynamicUnlock
            ) {
                var bag = grouped[resolved.groupID] ?? [:]
                bag[resolved.entry.id] = encoded
                grouped[resolved.groupID] = bag
            }
        }
        return grouped
    }
}
