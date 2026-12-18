import Foundation

extension DatabaseStore {
    private func defaultApplicationSettings() throws -> JSONValue {
        let example = try JSONValue.decode(Data(contentsOf: repoRoot.appendingPathComponent("contracts/snapshot.example.json")))
        guard let intent = example["intent"] else { throw DatabaseError.integrityCheckFailed("settings.defaultIntentMissing") }
        return .object([
            "schemaVersion": .integer(1), "locale": .string("vi"), "defaults": intent,
            "performance": .object(["profile": .string("balanced"), "budgetGB": .integer(6), "acceleration": .bool(true), "unloadModel": .bool(true)]),
            "storage": .object(["projectToken": .string("managed:projects"), "modelToken": .string("managed:models"), "exportToken": .string("managed:exports"), "cacheToken": .string("managed:cache"), "cacheGB": .integer(20), "cacheDays": .integer(30), "backupEnabled": .bool(true)]),
            "audio": .object(["deviceId": .string("system-default"), "bufferFrames": .integer(512), "defaultRate": .integer(48000), "exportFormat": .string("wav")]),
            "autoSave": .bool(true), "openResultOnCompletion": .bool(true)])
    }

    private func validateApplicationSettings(_ value: JSONValue) throws {
        let schema = try JSONValue.decode(Data(contentsOf: repoRoot.appendingPathComponent("contracts/domain.schema.json")))
        do { try JSONSchemaValidator(root: schema).validate(value, schema: .object(["$ref": .string("#/$defs/settings")])) }
        catch { throw DatabaseError.invalidMutation("settings.invalidValue") }
        // Application defaults cannot grant track consent or inherit a project-owned reference.
        guard value["defaults"]?["permissions"] == .array([]), value["defaults"]?["referenceId"] == .null else { throw DatabaseError.invalidMutation("settings.projectContextRequired") }
        guard let gb = value["storage"]?["cacheGB"]?.integer, !gb.multipliedReportingOverflow(by: 1_073_741_824).overflow else { throw DatabaseError.invalidMutation("settings.invalidCacheLimits") }
    }

    private func replacingSetting(_ current: JSONValue, path: [String], value: JSONValue) throws -> JSONValue {
        guard let key = path.first, !key.isEmpty, var object = current.object, let child = object[key] else { throw DatabaseError.invalidMutation("settings.unknownPath") }
        object[key] = path.count == 1 ? value : try replacingSetting(child, path: Array(path.dropFirst()), value: value)
        return .object(object)
    }

    public func applicationSettings() throws -> (revision: Int, document: JSONValue) {
        let rows = try query("SELECT document FROM settings WHERE key='application.settings'")
        if case .text(let raw) = rows.first?.first {
            let wrapper = try JSONValue.decode(Data(raw.utf8))
            guard let revision = wrapper["revision"]?.integer, revision >= 0, let document = wrapper["settings"] else { throw DatabaseError.integrityCheckFailed("settings.invalidDocument") }
            try validateApplicationSettings(document)
            return (Int(clamping: revision), document)
        }
        var document = try defaultApplicationSettings()
        // Read compatible historical values without modifying or deleting their original rows.
        for row in try query("SELECT key,document FROM settings ORDER BY key") {
            guard case .text(let key) = row[0], key != "schemaVersion", case .text(let raw) = row[1],
                  let old = try? JSONValue.decode(Data(raw.utf8)), let saved = old["value"] else { continue }
            let value: JSONValue
            if case .string(let text) = saved { value = (try? JSONValue.decode(Data(text.utf8))) ?? saved } else { value = saved }
            if let candidate = try? replacingSetting(document, path: key.components(separatedBy: "."), value: value),
               (try? validateApplicationSettings(candidate)) != nil { document = candidate }
        }
        try validateApplicationSettings(document)
        return (0, document)
    }

    public func settingsResetConfirmationHash(expectedRevision: Int) throws -> String {
        let current = try applicationSettings()
        guard current.revision == expectedRevision else { throw DatabaseError.casConflict(entity: "settings", expected: expectedRevision) }
        return try CanonicalJSON.sha256Hex(of: ["revision": current.revision, "settings": current.document.foundation])
    }

    func mutateApplicationSettings(_ request: IPCRequestEnvelope, confirmedHash: String? = nil) throws -> IPCResponseEnvelope {
        try requestTransaction(request) { store in
            let current = try store.applicationSettings()
            if let expected = request.expectedRevision, expected != current.revision { throw DatabaseError.casConflict(entity: "settings", expected: expected) }
            let document: JSONValue
            if request.command == "settings.reset" {
                guard let expected = request.expectedRevision, confirmedHash == (try store.settingsResetConfirmationHash(expectedRevision: expected)) else { throw DatabaseError.invalidMutation("settings.confirmationRequired") }
                var defaults = try store.defaultApplicationSettings().object!
                var storage = defaults["storage"]!.object!
                for key in ["projectToken", "modelToken", "exportToken", "cacheToken"] { storage[key] = current.document["storage"]?[key] }
                defaults["storage"] = .object(storage); document = .object(defaults)
            } else {
                guard request.command == "settings.update", let path = request.jsonPayload?["path"]?.string, path != "schemaVersion",
                      let value = request.jsonPayload?["value"] else { throw DatabaseError.invalidMutation("settings.pathAndTypedValueRequired") }
                document = try store.replacingSetting(current.document, path: path.components(separatedBy: "."), value: value)
                for key in ["projectToken", "modelToken", "exportToken", "cacheToken"] {
                    guard document["storage"]?[key] == current.document["storage"]?[key] else { throw DatabaseError.invalidMutation("settings.storageMigrationRequired") }
                }
            }
            try store.validateApplicationSettings(document)
            guard current.revision < Int.max else { throw DatabaseError.invalidMutation("settings.revisionLimit") }
            let next = current.revision + 1
            let wrapper: JSONValue = .object(["revision": .integer(Int64(next)), "settings": document])
            try store.execute("INSERT INTO settings(key,document) VALUES('application.settings',?) ON CONFLICT(key) DO UPDATE SET document=excluded.document", params: [.text(try CanonicalJSON.serialize(wrapper.foundation))])
            return ["revision": String(next), "settingsJson": try CanonicalJSON.serialize(document.foundation)]
        }
    }

    func moveStorageLocation(_ request: IPCRequestEnvelope, destinationToken: String, resolvedRoot: URL? = nil) throws -> IPCResponseEnvelope {
        try requestTransaction(request) { store in
            let current = try store.applicationSettings()
            if let expected = request.expectedRevision, expected != current.revision {
                throw DatabaseError.casConflict(entity: "settings", expected: expected)
            }
            let kind = (request.jsonPayload?["kind"]?.string ?? request.payload["kind"] ?? "").lowercased()
            let keyMap: [String: String] = [
                "projects": "projectToken", "project": "projectToken",
                "models": "modelToken", "model": "modelToken",
                "exports": "exportToken", "export": "exportToken",
                "cache": "cacheToken",
            ]
            guard let storageKey = keyMap[kind] else {
                throw DatabaseError.invalidMutation("storage.invalidKind")
            }
            let updated = try store.replacingSetting(current.document, path: ["storage", storageKey], value: .string(destinationToken))
            try store.validateApplicationSettings(updated)
            guard current.revision < Int.max else { throw DatabaseError.invalidMutation("settings.revisionLimit") }
            let next = current.revision + 1
            let wrapper: JSONValue = .object(["revision": .integer(Int64(next)), "settings": updated])
            try store.execute("INSERT INTO settings(key,document) VALUES('application.settings',?) ON CONFLICT(key) DO UPDATE SET document=excluded.document", params: [.text(try CanonicalJSON.serialize(wrapper.foundation))])
            if let resolvedRoot {
                let canonical = kind == "project" ? "projects" : kind == "model" ? "models" : kind == "export" ? "exports" : kind
                let root: JSONValue = .object(["version": .integer(1), "path": .string(resolvedRoot.path)])
                try store.execute("INSERT INTO settings(key,document) VALUES(?,?) ON CONFLICT(key) DO UPDATE SET document=excluded.document", params: [.text("storage.resolved.\(canonical)"), .text(try CanonicalJSON.serialize(root.foundation))])
                try store.execute("UPDATE settings SET document=json_set(document,'$.phase','committed') WHERE key='storage.move.pending'")
            }
            return ["kind": kind, "destinationToken": destinationToken, "revision": String(next), "settingsJson": try CanonicalJSON.serialize(updated.foundation)]
        }
    }
}
