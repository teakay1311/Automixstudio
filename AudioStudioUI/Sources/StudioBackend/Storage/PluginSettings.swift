import Foundation

extension DatabaseStore {
    func updatePluginSettings(_ request: IPCRequestEnvelope, resolvedRoot: String? = nil) throws -> IPCResponseEnvelope {
        guard let number = request.jsonPayload?["expectedRevision"]?.number, let expected = Int64(exactly: number), expected >= 0 else { throw DatabaseError.invalidMutation("plugin.settingsRevisionRequired") }
        return try requestTransaction(request) { store in
            let rows = try store.query("SELECT revision,document FROM plugin_settings WHERE key='global'")
            guard let row = rows.first, case .int(let revision) = row[0], case .text(let raw) = row[1],
                  var document = try JSONValue.decode(Data(raw.utf8)).object else { throw DatabaseError.integrityCheckFailed("plugin.settingsMissing") }
            guard revision == expected else { throw DatabaseError.casConflict(entity: "plugin.settings", expected: Int(clamping: expected)) }
            switch request.command {
            case "plugin.setDiscoveryConsent", "plugin.setAutoEnabled":
                let key = request.command == "plugin.setDiscoveryConsent" ? "allowed" : "enabled"
                guard case .bool(let flag) = request.jsonPayload?[key] else { throw DatabaseError.invalidMutation("plugin.settingsBooleanRequired") }
                document[key == "allowed" ? "discoveryConsent" : "enabled"] = .bool(flag)
            case "plugin.addRoot", "plugin.removeRoot":
                guard let token = request.payload["locatorToken"] else { throw DatabaseError.invalidMutation("plugin.rootTokenRequired") }
                var roots = document["customRootTokens"]?.array?.compactMap(\.string) ?? []
                var locators = document["customRootLocators"]?.object ?? [:]
                if request.command == "plugin.addRoot" {
                    guard let resolvedRoot else { throw DatabaseError.invalidMutation("plugin.rootPermissionRequired") }
                    if !roots.contains(token) { roots.append(token) }
                    locators[token] = .string(resolvedRoot)
                } else { roots.removeAll { $0 == token }; locators.removeValue(forKey: token) }
                document["customRootTokens"] = .array(roots.map(JSONValue.string)); document["customRootLocators"] = .object(locators)
            default: throw DatabaseError.invalidMutation("plugin.unknownSettingsMutation")
            }
            try store.execute("UPDATE plugin_settings SET revision=revision+1,document=? WHERE key='global' AND revision=?", params: [.text(try CanonicalJSON.serialize(JSONValue.object(document).foundation)), .int(revision)])
            return ["revision": String(revision + 1), "settingsJson": try CanonicalJSON.serialize(JSONValue.object(document).foundation),
                "discoveryConsent": document["discoveryConsent"]?.legacyString ?? "false", "enabled": document["enabled"]?.legacyString ?? "false"]
        }
    }
}
