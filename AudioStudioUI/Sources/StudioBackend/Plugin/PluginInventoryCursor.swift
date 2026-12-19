import Foundation

enum PluginInventoryCursor {
    static func encode(pluginID: String, installationID: String) -> String {
        func b64(_ value: String) -> String { Data(value.utf8).base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "") }
        return "v1.\(b64(pluginID)).\(b64(installationID))"
    }

    static func decode(_ cursor: String?) throws -> (pluginID: String, installationID: String?)? {
        guard let cursor, !cursor.isEmpty else { return nil }
        if !cursor.hasPrefix("v1.") {
            guard cursor.count <= 128 else { throw DatabaseError.invalidMutation("plugin.list.invalidCursor") }
            return (cursor, nil)
        }
        let parts = cursor.split(separator: ".", omittingEmptySubsequences: false)
        func decodePart(_ raw: Substring) throws -> String {
            guard raw.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }) else { throw DatabaseError.invalidMutation("plugin.list.invalidCursor") }
            var value = raw.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
            value += String(repeating: "=", count: (4 - value.count % 4) % 4)
            guard let data = Data(base64Encoded: value), let result = String(data: data, encoding: .utf8), !result.isEmpty, result.count <= 128 else { throw DatabaseError.invalidMutation("plugin.list.invalidCursor") }
            return result
        }
        guard cursor.count <= 2048, parts.count == 3 else { throw DatabaseError.invalidMutation("plugin.list.invalidCursor") }
        return try (decodePart(parts[1]), decodePart(parts[2]))
    }
}

extension DatabaseStore {
    func relinkPluginExactly(_ request: IPCRequestEnvelope, effectID: String, installationID: String, projectID: String, revision: Int) throws -> IPCResponseEnvelope {
        try requestTransaction(request) { store in
            let effectRows = try store.query("SELECT document FROM effects WHERE id=? AND project_id=?", params: [.text(effectID), .text(projectID)])
            guard case .text(let raw) = effectRows.first?.first,
                  var effect = try JSONValue.decode(Data(raw.utf8)).object,
                  effect["type"] == .string("external_plugin"), var pin = effect["pluginPin"]?.object else { throw DatabaseError.scopeMismatch }
            let rows = try store.query("SELECT i.plugin_id,c.format,i.fingerprint,i.availability,i.quarantined FROM plugin_installations i JOIN plugin_catalog c ON c.plugin_id=i.plugin_id WHERE i.installation_id=?",params:[.text(installationID)])
            guard let row = rows.first, row.count == 5, case .text(let pluginID) = row[0], case .text(let format) = row[1], case .text(let hash) = row[2],
                  row[3] == .text("present"), row[4] == .int(0) else { throw DatabaseError.invalidMutation("plugin.unavailable") }
            guard pin["pluginId"] == .string(pluginID), pin["format"] == .string(format), pin["fingerprint"] == .string(hash) else { throw DatabaseError.invalidMutation("plugin.relink.pinMismatch") }
            let saved = try store.query("SELECT installation_id,profile_id,state_artifact_id,document FROM plugin_effect_pins WHERE effect_id=?", params:[.text(effectID)])
            guard let savedRow=saved.first, savedRow[0] == pin["installationId"]?.string.map(SQLiteValue.text),
                  savedRow[1] == (pin["profileId"]?.string.map(SQLiteValue.text) ?? .null),
                  savedRow[2] == (pin["stateArtifactId"]?.string.map(SQLiteValue.text) ?? .null),
                  case .text(let savedRaw)=savedRow[3],var tablePin=try JSONValue.decode(Data(savedRaw.utf8)).object else { throw DatabaseError.invalidMutation("plugin.relink.pinChanged") }
            for (key,value) in pin where tablePin[key] != nil && tablePin[key] != value { throw DatabaseError.invalidMutation("plugin.relink.pinChanged") }
            if let profile = pin["profileId"]?.string {
                guard !(try store.query("SELECT 1 FROM plugin_profiles WHERE profile_id=? AND installation_id=? AND fingerprint=?",params:[.text(profile),.text(installationID),.text(hash)])).isEmpty else { throw DatabaseError.invalidMutation("plugin.relink.profileMismatch") }
            }
            if let artifact=pin["stateArtifactId"]?.string {
                guard try store.query("SELECT sha256 FROM artifacts WHERE id=? AND kind='plugin_state' AND state='ready'",params:[.text(artifact)]).first?.first == pin["stateHash"]?.string.map(SQLiteValue.text) else { throw DatabaseError.invalidMutation("plugin.relink.pinChanged") }
            }
            pin["installationId"] = .string(installationID)
            effect["pluginPin"] = .object(pin)
            _ = try ExternalPluginEffectState.read(.object(effect))
            tablePin.merge(pin) { _,new in new }
            let pinJSON = try CanonicalJSON.serialize(JSONValue.object(tablePin).foundation)
            let effectJSON = try CanonicalJSON.serialize(JSONValue.object(effect).foundation)
            let next = try store.mutateProject(projectID:projectID,expectedRevision:revision,checks:[("SELECT 1 FROM plugin_effect_pins WHERE effect_id=?",[.text(effectID)])],statements:[
                ("UPDATE plugin_effect_pins SET installation_id=?,document=? WHERE effect_id=?",[.text(installationID),.text(pinJSON),.text(effectID)]),
                ("UPDATE effects SET document=? WHERE id=? AND project_id=?",[.text(effectJSON),.text(effectID),.text(projectID)])])
            return ["effectId":effectID,"installationId":installationID,"revision":String(next)]
        }
    }
}
