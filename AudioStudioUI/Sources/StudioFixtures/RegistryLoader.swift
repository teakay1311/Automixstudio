import Foundation

public struct LocalizedText: Decodable, Sendable {
    public let vi: String
    public let en: String
}

public struct ManifestEntry: Decodable, Sendable {
    public let id: String
    public let title: String
    public let group: String
    public let description: String
    public let file: String
}

public struct DSPParameterEntry: Decodable, Sendable {
    public let id: String
    public let label: LocalizedText?
    public let tooltip: LocalizedText?
    public let type: String?
    public let reference: String?
    public let unit: String?
    public let min: Double?
    public let max: Double?
    public let step: Double?
    public let defaultText: String?
    public let defaultNumber: Double?
    public let enumValues: [String]?

    private enum CodingKeys: String, CodingKey {
        case id, label, tooltip, type, unit, min, max, step, reference
        case defaultValue = "default"
        case enumValues = "enum"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        label = try c.decodeIfPresent(LocalizedText.self, forKey: .label)
        tooltip = try c.decodeIfPresent(LocalizedText.self, forKey: .tooltip)
        if let s = try? c.decodeIfPresent(String.self, forKey: .type) {
            type = s
        } else if let arr = try? c.decodeIfPresent([String].self, forKey: .type) {
            type = arr.first(where: { $0 != "null" }) ?? arr.first
        } else {
            type = nil
        }
        reference = try c.decodeIfPresent(String.self, forKey: .reference)
        unit = try c.decodeIfPresent(String.self, forKey: .unit)
        min = try c.decodeIfPresent(Double.self, forKey: .min)
        max = try c.decodeIfPresent(Double.self, forKey: .max)
        step = try c.decodeIfPresent(Double.self, forKey: .step)
        if let d = try? c.decodeIfPresent(Double.self, forKey: .defaultValue) {
            defaultNumber = d
        } else if let i = try? c.decodeIfPresent(Int.self, forKey: .defaultValue) {
            defaultNumber = Double(i)
        } else {
            defaultNumber = nil
        }
        if let text = try? c.decode(String.self, forKey: .defaultValue) { defaultText = text }
        else if let boolean = try? c.decode(Bool.self, forKey: .defaultValue) { defaultText = boolean ? "true" : "false" }
        else { defaultText = defaultNumber.map { String($0) } }
        enumValues = try? c.decodeIfPresent([String].self, forKey: .enumValues)
    }
}

public struct DSPEffectGroup: Decodable, Sendable {
    public let id: String
    public let artboards: [Int]?
    public let parameters: [DSPParameterEntry]
}

public struct DSPParametersRegistry: Decodable, Sendable {
    public let effects: [DSPEffectGroup]
}

public struct NotificationEventEntry: Decodable, Sendable {
    public let code: String
    public let severity: String
    public let text: LocalizedText?
}

public struct NotificationsRegistry: Decodable, Sendable {
    public let events: [NotificationEventEntry]
}

public struct UIActionsRegistry: Decodable, Sendable {
    public let actions: [String: UIActionRecord]
    public let artboards: [UIArtboardRecord]
}

public struct UIActionRecord: Decodable, Sendable {
    public let command: String
    public let label: LocalizedText?
}

public struct UIArtboardRecord: Decodable, Sendable {
    public let artboard: Int
    public let file: String
}

public struct PluginUIActionsRegistry: Decodable, Sendable {
    public let schemaVersion: Int
    public let actions: [PluginUIActionItem]
    public let localActions: [PluginLocalActionItem]
}

public struct PluginUIActionItem: Decodable, Sendable {
    public let id: String
    public let command: String
    public let view: String
}

public struct PluginLocalActionItem: Decodable, Sendable {
    public let id: String
}

public struct ModelRegistryEntry: Decodable, Sendable {
    public let id: String
    public let name: String?
    public let backendCandidate: String?
    private struct Release: Decodable, Sendable {
        private enum Keys: String, CodingKey { case version }
        let version: String?

        init(from decoder: Decoder) throws {
            // Malformed optional release data must not invalidate the entire registry.
            let fields = try? decoder.container(keyedBy: Keys.self)
            version = try? fields?.decode(String.self, forKey: .version)
        }
    }
    private let release: Release?

    public func backendCandidate(for version: String?) -> String? {
        guard let version, !version.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              release?.version == version else { return nil }
        return backendCandidate
    }
    public let downloadEnabled: Bool?
    public let tier: String?
    public let status: String?
}

public struct ModelRegistryFile: Decodable, Sendable {
    public let models: [ModelRegistryEntry]
}

public enum RegistryLoader {
    public static func locateRepoRoot(from filePath: String = #filePath) -> URL {
        let fm = FileManager.default
        if let runtime = Bundle.main.resourceURL?.appendingPathComponent("Runtime", isDirectory: true),
           fm.fileExists(atPath: runtime.appendingPathComponent("UI_Kit/manifest.json").path) {
            return runtime
        }
        var dir = URL(fileURLWithPath: filePath).deletingLastPathComponent()
        for _ in 0..<8 {
            if fm.fileExists(atPath: dir.appendingPathComponent("UI_Kit/manifest.json").path) {
                return dir
            }
            let parent = dir.deletingLastPathComponent()
            if parent.path == dir.path { break }
            dir = parent
        }
        return URL(fileURLWithPath: fm.currentDirectoryPath)
    }

    public static func loadManifest(repoRoot: URL = locateRepoRoot()) throws -> [ManifestEntry] {
        let data = try Data(contentsOf: repoRoot.appendingPathComponent("UI_Kit/manifest.json"))
        return try JSONDecoder().decode([ManifestEntry].self, from: data)
    }

    public static func loadDSPRegistry(repoRoot: URL = locateRepoRoot()) throws -> DSPParametersRegistry {
        let data = try Data(contentsOf: repoRoot.appendingPathComponent("registries/dsp_parameters.json"))
        return try JSONDecoder().decode(DSPParametersRegistry.self, from: data)
    }

    public static func loadNotificationsRegistry(repoRoot: URL = locateRepoRoot()) throws -> NotificationsRegistry {
        let data = try Data(contentsOf: repoRoot.appendingPathComponent("registries/notifications.json"))
        return try JSONDecoder().decode(NotificationsRegistry.self, from: data)
    }

    public static func loadUIActionsRegistry(repoRoot: URL = locateRepoRoot()) throws -> UIActionsRegistry {
        let data = try Data(contentsOf: repoRoot.appendingPathComponent("registries/ui_actions.json"))
        return try JSONDecoder().decode(UIActionsRegistry.self, from: data)
    }

    public static func loadPluginUIActions(repoRoot: URL = locateRepoRoot()) throws -> PluginUIActionsRegistry {
        let data = try Data(contentsOf: repoRoot.appendingPathComponent("Plugin_Engine/registries/plugin_ui_actions.json"))
        return try JSONDecoder().decode(PluginUIActionsRegistry.self, from: data)
    }

    public static func loadModelRegistry(repoRoot: URL = locateRepoRoot()) throws -> [String: ModelRegistryEntry] {
        let data = try Data(contentsOf: repoRoot.appendingPathComponent("registries/model_registry.json"))
        let decoded = try JSONDecoder().decode(ModelRegistryFile.self, from: data)
        var models: [String: ModelRegistryEntry] = [:]
        for entry in decoded.models {
            guard models.updateValue(entry, forKey: entry.id) == nil else {
                throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "Duplicate model ID"))
            }
        }
        return models
    }
}

@MainActor
public final class StudioRegistryStore {
    public static let shared = StudioRegistryStore()

    public private(set) var dsp: DSPParametersRegistry?
    public private(set) var notifications: NotificationsRegistry?
    public private(set) var uiActions: UIActionsRegistry?
    public private(set) var pluginActions: PluginUIActionsRegistry?
    private let loadedModels: [String: ModelRegistryEntry]?
    public var modelRegistry: [String: ModelRegistryEntry] { loadedModels ?? [:] }
    public var recommendedModels: [ModelRegistryEntry]? {
        guard let models = loadedModels?.values, models.allSatisfy({ $0.tier?.isEmpty == false }) else { return nil }
        return models.filter { $0.tier == "recommended" }
    }

    private init() {
        self.dsp = try? RegistryLoader.loadDSPRegistry()
        self.notifications = try? RegistryLoader.loadNotificationsRegistry()
        self.uiActions = try? RegistryLoader.loadUIActionsRegistry()
        self.pluginActions = try? RegistryLoader.loadPluginUIActions()
        self.loadedModels = try? RegistryLoader.loadModelRegistry()
    }

    public func dspTooltip(forLabel label: String, languageCode: String = "vi") -> String? {
        guard let effects = dsp?.effects else { return nil }
        for group in effects {
            for param in group.parameters {
                if param.label?.vi == label || param.label?.en == label {
                    return languageCode == "en" ? (param.tooltip?.en ?? param.tooltip?.vi) : (param.tooltip?.vi ?? param.tooltip?.en)
                }
            }
        }
        return nil
    }

    public func effectGroups(forArtboardNumber number: Int) -> [DSPEffectGroup] {
        guard let effects = dsp?.effects else { return [] }
        return effects.filter { ($0.artboards ?? []).contains(number) }
    }

    public func effectGroup(forArtboardID id: ArtboardID) -> DSPEffectGroup? {
        guard let effects = dsp?.effects else { return nil }
        let parts = id.rawValue.split(separator: "-", maxSplits: 1)
        let number = parts.first.flatMap { Int($0) }
        let slug = parts.count > 1 ? String(parts[1]).replacingOccurrences(of: "-", with: "_") : ""
        if !slug.isEmpty, let exact = effects.first(where: { $0.id == slug }) {
            return exact
        }
        if let number {
            return effectGroup(forArtboardNumber: number)
        }
        return nil
    }

    public func effectGroup(forArtboardNumber number: Int) -> DSPEffectGroup? {
        guard let effects = dsp?.effects else { return nil }
        // Exact match preference for primary artboard number (index 0 first, then any match)
        if let primary = effects.first(where: { $0.artboards?.first == number }) {
            return primary
        }
        return effects.first(where: { ($0.artboards ?? []).contains(number) })
    }

    public func dspParameter(forArtboardID id: ArtboardID, label: String) -> (groupID: String, entry: DSPParameterEntry)? {
        let primary = effectGroup(forArtboardID: id)
        if let primary, let hit = dspParameter(inGroup: primary.id, forLabel: label) {
            return (primary.id, hit)
        }
        if let num = id.rawValue.split(separator: "-").first.flatMap({ Int($0) }) {
            for grp in effectGroups(forArtboardNumber: num) where grp.id != primary?.id {
                if let hit = dspParameter(inGroup: grp.id, forLabel: label) {
                    return (grp.id, hit)
                }
            }
        }
        return nil
    }

    public func dspParameter(inGroup groupID: String, forLabel label: String) -> DSPParameterEntry? {
        guard let group = dsp?.effects.first(where: { $0.id == groupID }) else { return nil }
        let normalized = EffectParamCodec.foldVietnamese(label)
        let explicitAliases: [String: [String: String]] = [
            "loudness": ["loudness muc tieu": "loudness.targetLUFS"],
            "limiter": ["gioi han giam gain": "limiter.range"],
            "gain_rider": ["gioi han": "gain_rider.range"],
            "dehum": ["depth": "dehum.range", "de-hum": "dehum.mode"],
            "declick": ["de-click": "declick.amount"],
            "declip": ["de-clip": "declip.strength"],
            "dc_offset": ["dc offset": "dc_offset.cutoff"],
            "deplosive": ["de-plosive": "deplosive.sensitivity"],
            "breath": ["hoi tho": "breath.amount"],
            "dereverb": ["de-reverb": "dereverb.strength"],
            "offset_phase": ["track": "offset_phase.source"],
        ]
        if let mappedId = explicitAliases[groupID]?[normalized],
           let hit = group.parameters.first(where: { $0.id == mappedId }) {
            return hit
        }
        if let exact = group.parameters.first(where: {
            $0.label?.vi == label || $0.label?.en == label || $0.id == label
        }) {
            return exact
        }
        return group.parameters.first(where: { param in
            let vi = EffectParamCodec.foldVietnamese(param.label?.vi ?? "")
            let en = EffectParamCodec.foldVietnamese(param.label?.en ?? "")
            let suffix = param.id.split(separator: ".").last.map(String.init)?.lowercased() ?? ""
            return (!vi.isEmpty && (vi == normalized || vi.contains(normalized) || normalized.contains(vi)))
                || (!en.isEmpty && (en == normalized || en.contains(normalized) || normalized.contains(en)))
                || (!suffix.isEmpty && normalized.replacingOccurrences(of: " ", with: "").contains(suffix))
        })
    }
}
