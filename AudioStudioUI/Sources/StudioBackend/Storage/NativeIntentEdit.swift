import Foundation

/// A native dialog submits one revision-checked intent edit. These fields cannot
/// be supplied by a wire decoder and are part of the existing deduplication hash.
public enum NativeIntentEdit: Sendable {
    case reference(fileToken: String, preserveDynamics: Bool)
    case advanced(policy: String, modes: [String: String])

    var semanticValue: [String: Any] {
        switch self {
        case let .reference(token, preserve): ["fileToken": token, "preserveDynamics": preserve]
        case let .advanced(policy, modes): ["policy": policy, "modes": modes]
        }
    }
}

extension IPCCommandRouter {
    public func dispatchIntentFromNative(_ request: IPCRequestEnvelope, edit: NativeIntentEdit) async -> IPCResponseEnvelope {
        guard request.command == "intent.apply", request.projectId != nil,
              request.expectedRevision != nil, request.jsonPayload?["intent"] != nil else {
            return .failure(requestId: request.requestId, code: "INVALID_ARGUMENT", messageKey: "intent.projectRevisionAndDraftRequired")
        }
        var native = request
        native.nativeIntentEdit = edit
        return await dispatch(native)
    }
}

extension DatabaseStore {
    /// Called inside requestTransaction so a missing target, locked parameter or
    /// stale revision rolls back the entire dialog, including its asset binding.
    func intentEditStatements(_ request: IPCRequestEnvelope, intent: inout JSONValue,
                              reference: PreparedAssetImport?) throws -> [(String, [SQLiteValue])] {
        guard let edit = request.nativeIntentEdit, let pid = request.projectId else { return [] }
        var statements: [(String, [SQLiteValue])] = []
        switch edit {
        case let .advanced(policy, modes):
            guard ["inherit", "auto", "hybrid", "manual"].contains(policy) else {
                throw DatabaseError.invalidMutation("plugin.setProjectPolicy.invalidPolicy")
            }
            for (id, mode) in modes {
                let rows = try query("SELECT document FROM effects WHERE id=? AND project_id=?", params: [.text(id), .text(pid)])
                guard case .text(let raw) = rows.first?.first else { throw DatabaseError.scopeMismatch }
                let doc = try JSONValue.decode(Data(raw.utf8))
                let state = try NativeEffectState.read(doc, repoRoot: repoRoot)
                guard ["auto", "manual", "off"].contains(mode) else { throw DatabaseError.invalidMutation("effect.invalidMode") }
                guard state["paramLocks"]?.array?.isEmpty == true,
                      !(state["params"]?["bands"]?.array ?? []).contains(where: { $0["locked"] == .bool(true) }) else {
                    throw DatabaseError.invalidMutation("effect.parameterLocked")
                }
                statements.append(("UPDATE effects SET document=json_set(document,'$.mode',?) WHERE id=? AND project_id=?",
                                   [.text(mode), .text(id), .text(pid)]))
            }
            statements.append(("INSERT INTO plugin_project_extensions(project_id,policy,document) VALUES(?,?,'{}') ON CONFLICT(project_id) DO UPDATE SET policy=excluded.policy",
                               [.text(pid), .text(policy)]))
        case let .reference(token, preserve):
            guard let asset = reference, token == asset.token, var values = intent.object,
                  let strength = values["referenceStrength"]?.integer, (0...100).contains(strength) else {
                throw DatabaseError.invalidMutation("reference.invalidStrength")
            }
            let masters = try query("SELECT id FROM buses WHERE project_id=? AND parent_id IS NULL AND coalesce(json_extract(document,'$.kind'),json_extract(document,'$.type'),'master')='master'", params: [.text(pid)])
            guard masters.count == 1, case .text(let bus) = masters[0][0] else { throw DatabaseError.scopeMismatch }
            let rows = try query("SELECT id,document FROM effects WHERE project_id=? AND target_bus_id=? AND coalesce(json_extract(document,'$.type'),json_extract(document,'$.effectType'))='reference'",
                                 params: [.text(pid), .text(bus)])
            guard rows.count <= 1 else { throw DatabaseError.invalidMutation("reference.ambiguousTarget") }
            let prior = try query("SELECT id FROM assets WHERE project_id=? AND sha256=? AND json_extract(document,'$.path')=? AND NOT EXISTS (SELECT 1 FROM tracks WHERE asset_id=assets.id) LIMIT 1",
                                  params: [.text(pid), .text(asset.sha256), .text(asset.path)])
            let assetID: String
            if case .text(let id) = prior.first?.first {
                assetID = id
                statements.append(("UPDATE assets SET locator_token=? WHERE project_id=? AND id=?", [.text(token), .text(pid), .text(id)]))
            } else {
                assetID = asset.assetID
                statements.append(("INSERT INTO assets(id,project_id,sha256,locator_token,document) VALUES(?,?,?,?,?)",
                                   [.text(assetID), .text(pid), .text(asset.sha256), .text(token), .text(asset.document)]))
            }
            values["referenceId"] = .string(assetID)
            intent = .object(values)
            try ProjectIntent.validate(intent, repoRoot: repoRoot)
            var id = bus + "::reference"
            var doc: [String: JSONValue] = ["id": .string(id), "effectType": .string("reference"), "mode": .string("manual")]
            if let row = rows.first, case .text(let eid) = row[0], case .text(let raw) = row[1],
               let existing = try JSONValue.decode(Data(raw.utf8)).object {
                id = eid
                doc = existing
            }
            let current = try NativeEffectState.read(.object(doc), repoRoot: repoRoot)
            var params = current["params"]?.object ?? [:]
            let patch: [String: JSONValue] = ["reference.referenceId": .string(assetID),
                "reference.strength": .integer(strength), "reference.preserveDynamics": .bool(preserve)]
            for (key, value) in patch {
                if current["paramLocks"]?.array?.contains(.string(key)) == true, params[key] != value {
                    throw DatabaseError.invalidMutation("effect.parameterLocked")
                }
                params[key] = value
            }
            doc["params"] = .object(params)
            doc.removeValue(forKey: "paramsJson")
            if current["mode"] == .string("off") {
                guard current["paramLocks"]?.array?.isEmpty == true else { throw DatabaseError.invalidMutation("effect.parameterLocked") }
                doc["mode"] = .string("manual")
            }
            _ = try NativeEffectState.read(.object(doc), repoRoot: repoRoot)
            let encoded = try CanonicalJSON.serialize(JSONValue.object(doc).foundation)
            if rows.isEmpty {
                statements.append(("INSERT INTO effects(id,project_id,target_bus_id,document) VALUES(?,?,?,?)",
                                   [.text(id), .text(pid), .text(bus), .text(encoded)]))
            } else {
                statements.append(("UPDATE effects SET document=? WHERE id=? AND project_id=? AND target_bus_id=?",
                                   [.text(encoded), .text(id), .text(pid), .text(bus)]))
            }
        }
        return statements
    }
}
