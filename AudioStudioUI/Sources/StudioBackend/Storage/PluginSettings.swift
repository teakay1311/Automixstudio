import Foundation

extension DatabaseStore {
    func pluginSettings() throws -> (document: JSONValue, revision: Int64) {
        try inTransaction {
            let rows = try query("SELECT revision,document FROM plugin_settings WHERE key='global'")
            guard let row = rows.first, case .int(let revision) = row[0], case .text(let raw) = row[1],
                  var document = try JSONValue.decode(Data(raw.utf8)).object else { throw DatabaseError.integrityCheckFailed("plugin.settingsMissing") }
            if let old = document.removeValue(forKey: "customRootLocators")?.object {
                var locators = try pluginRootLocators()
                for (token, path) in old where locators[token] == nil { locators[token] = path }
                try savePluginRootLocators(locators)
            }
            document["revision"] = .integer(revision)
            let value = JSONValue.object(document)
            let schema = try JSONValue.decode(Data(contentsOf: repoRoot.appendingPathComponent("Plugin_Engine/contracts/plugin_domain.schema.json")))
            try JSONSchemaValidator(root: schema).validate(value, schema: .object(["$ref": .string("#/$defs/settings")]))
            let normalized = try CanonicalJSON.serialize(value.foundation)
            if normalized != raw {
                let before = try CanonicalJSON.serialize(["version": 1, "revision": revision, "document": raw] as [String: Any])
                try execute("INSERT OR IGNORE INTO settings(key,document) VALUES('repair.plugin-settings.v1',?)", params: [.text(before)])
                try execute("UPDATE plugin_settings SET document=? WHERE key='global' AND revision=?", params: [.text(normalized), .int(revision)])
            }
            return (value, revision)
        }
    }

    func pluginRootLocators() throws -> [String: JSONValue] {
        guard case .text(let raw) = try query("SELECT document FROM settings WHERE key='plugin.root-locators.v1'").first?.first else { return [:] }
        return try JSONValue.decode(Data(raw.utf8))["locators"]?.object ?? [:]
    }

    private func savePluginRootLocators(_ locators: [String: JSONValue]) throws {
        let value: JSONValue = .object(["version": .integer(1), "locators": .object(locators)])
        try execute("INSERT INTO settings(key,document) VALUES('plugin.root-locators.v1',?) ON CONFLICT(key) DO UPDATE SET document=excluded.document",
                    params: [.text(try CanonicalJSON.serialize(value.foundation))])
    }

    func updatePluginSettings(_ request: IPCRequestEnvelope, resolvedRoot: String? = nil) throws -> IPCResponseEnvelope {
        guard let number = request.jsonPayload?["expectedRevision"]?.number, let expected = Int64(exactly: number), expected >= 0 else { throw DatabaseError.invalidMutation("plugin.settingsRevisionRequired") }
        return try requestTransaction(request) { store in
            let current = try store.pluginSettings(), revision = current.revision
            guard var document = current.document.object else { throw DatabaseError.integrityCheckFailed("plugin.settingsMissing") }
            guard revision == expected else { throw DatabaseError.casConflict(entity: "plugin.settings", expected: Int(clamping: expected)) }
            guard revision < Int64.max else { throw DatabaseError.invalidMutation("plugin.settingsRevisionLimit") }
            switch request.command {
            case "plugin.setDiscoveryConsent", "plugin.setAutoEnabled":
                let key = request.command == "plugin.setDiscoveryConsent" ? "allowed" : "enabled"
                guard case .bool(let flag) = request.jsonPayload?[key] else { throw DatabaseError.invalidMutation("plugin.settingsBooleanRequired") }
                document[key == "allowed" ? "discoveryConsent" : "enabled"] = .bool(flag)
            case "plugin.addRoot", "plugin.removeRoot":
                guard let token = request.payload["locatorToken"] else { throw DatabaseError.invalidMutation("plugin.rootTokenRequired") }
                var roots = document["customRootTokens"]?.array?.compactMap(\.string) ?? []
                var locators = try store.pluginRootLocators()
                if request.command == "plugin.addRoot" {
                    guard let resolvedRoot else { throw DatabaseError.invalidMutation("plugin.rootPermissionRequired") }
                    if !roots.contains(token) { roots.append(token) }
                    locators[token] = .string(resolvedRoot)
                } else { roots.removeAll { $0 == token }; locators.removeValue(forKey: token) }
                document["customRootTokens"] = .array(roots.map(JSONValue.string))
                try store.savePluginRootLocators(locators)
            default: throw DatabaseError.invalidMutation("plugin.unknownSettingsMutation")
            }
            document["revision"] = .integer(revision + 1)
            try store.execute("UPDATE plugin_settings SET revision=revision+1,document=? WHERE key='global' AND revision=?", params: [.text(try CanonicalJSON.serialize(JSONValue.object(document).foundation)), .int(revision)])
            guard store.changesCount() == 1 else { throw DatabaseError.casConflict(entity: "plugin.settings", expected: Int(clamping: expected)) }
            return ["revision": String(revision + 1), "settingsJson": try CanonicalJSON.serialize(JSONValue.object(document).foundation),
                "discoveryConsent": document["discoveryConsent"]?.legacyString ?? "false", "enabled": document["enabled"]?.legacyString ?? "false"]
        }
    }
}
