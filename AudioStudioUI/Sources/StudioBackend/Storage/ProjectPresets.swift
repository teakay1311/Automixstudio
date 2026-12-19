import Foundation

extension DatabaseStore {
    private func presetDocument(_ raw: String) throws -> JSONValue {
        let stored = try JSONValue.decode(Data(raw.utf8))
        if stored["schemaVersion"] == .integer(1) {
            try validatePreset(stored)
            return stored
        }
        // Historical files are adapted in memory; listing never rewrites them.
        let old = try JSONDecoder().decode(PresetPayload.self, from: Data(raw.utf8))
        var intent = ProjectIntent.read(document: .object([:])).object!
        if !old.goals.isEmpty { intent["goals"] = .object(old.goals.mapValues(JSONValue.number)) }
        intent["styleTarget"] = .string(old.styleTarget.lowercased() == "auto" ? "balanced" : old.styleTarget.lowercased())
        intent["loudness"] = .object(["mode": .string("custom"), "targetLUFS": .number(old.loudnessTargetLUFS), "maxTruePeakDBTP": .integer(-1)])
        let value: JSONValue = .object(["id": .string(old.id), "name": .string(old.name), "schemaVersion": .integer(1),
            "intent": .object(intent), "policies": .object([:]),
            "roleParams": .object(["targets": .array([]), "legacyEffectParameters": .object(old.effectParameters.mapValues { .object($0.mapValues(JSONValue.number)) })]),
            "createdAt": .string("legacy"), "updatedAt": .string("legacy")])
        try validatePreset(value)
        return value
    }

    private func validatePreset(_ value: JSONValue) throws {
        let schema = try JSONValue.decode(Data(contentsOf: repoRoot.appendingPathComponent("contracts/domain.schema.json")))
        try JSONSchemaValidator(root: schema).validate(value, schema: .object(["$ref": .string("#/$defs/preset")]))
        try ProjectIntent.validate(value["intent"] ?? .null, repoRoot: repoRoot)
        guard value["intent"]?["permissions"] == .array([]), value["intent"]?["referenceId"] == nil || value["intent"]?["referenceId"] == .null else {
            throw DatabaseError.invalidMutation("preset.unsafeInheritedContext")
        }
    }

    private func capturedPresetTargets(_ archive: ProjectArchive) throws -> [JSONValue] {
        let sourceIDs = try Set((archive.tables["effects"] ?? []).compactMap { row -> String? in
            guard case .text(let raw) = row["document"] else { return nil }
            let document = try JSONValue.decode(Data(raw.utf8))
            let type = document["type"]?.string ?? document["effectType"]?.string ?? document["effectId"]?.string ?? ""
            guard ["offset_phase", "parallel_compression"].contains(type) else { return nil }
            return try NativeEffectState.read(document, repoRoot: repoRoot)["params"]?[type + ".source"]?.string
        })
        var targets: [JSONValue] = []
        for (table, kind) in [("tracks", "track"), ("buses", "bus")] {
            for row in archive.tables[table] ?? [] {
                guard case .text(let id) = row["id"], case .text(let raw) = row["document"] else { throw DatabaseError.integrityCheckFailed("preset.target") }
                let document = try JSONValue.decode(Data(raw.utf8))
                let effects = try (archive.tables["effects"] ?? []).filter {
                    $0[kind == "track" ? "target_track_id" : "target_bus_id"] == .text(id)
                }.compactMap { effect -> JSONValue? in
                    guard case .text(let eid) = effect["id"], case .text(let raw) = effect["document"] else { throw DatabaseError.integrityCheckFailed("preset.effect") }
                    let decoded = try JSONValue.decode(Data(raw.utf8))
                    let rawType = decoded["type"]?.string ?? decoded["effectType"]?.string ?? decoded["effectId"]?.string
                    if rawType == "external_plugin" || rawType == "reference" { return nil }
                    var state = try NativeEffectState.read(decoded, repoRoot: repoRoot)
                    state["id"] = .string(eid)
                    return .object(state)
                }
                if !effects.isEmpty || sourceIDs.contains(id) {
                    targets.append(.object(["id": .string(id), "kind": .string(kind),
                        "role": document["role"] ?? .string("other"), "name": document["name"] ?? .string(""),
                        "busType": document["type"] ?? document["kind"] ?? .string(row["parent_id"] == .null ? "master" : "group"),
                        "effects": .array(effects)]))
                }
            }
        }
        return targets
    }

    public func presetContentHash(id:String) throws -> String {
        guard case .text(let raw)=try query("SELECT document FROM presets WHERE id=?",params:[.text(id)]).first?.first else { throw DatabaseError.invalidMutation("preset.notFound") }
        return CanonicalJSON.sha256Hex(data:Data(raw.utf8))
    }

    public func performPresetCommand(_ request: IPCRequestEnvelope,confirmedPresetHash:String? = nil) throws -> IPCResponseEnvelope {
        if request.command == "preset.list" {
            let items = try query("SELECT document FROM presets ORDER BY name_key").map { row -> Any in
                guard case .text(let raw) = row[0] else { throw DatabaseError.integrityCheckFailed("preset.document") }
                return try presetDocument(raw).foundation
            }
            return .success(requestId: request.requestId, result: ["count": String(items.count), "presetsJson": try CanonicalJSON.serialize(items)])
        }
        return try requestTransaction(request) { store in
            let requestedID = request.payload["presetId"] ?? request.payload["id"]
            if request.command == "preset.save" || request.command == "preset.replace" {
                let replacing = request.command == "preset.replace"
                let id = requestedID ?? UUID().uuidString
                let name = (request.payload["name"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                guard !name.isEmpty else { throw DatabaseError.invalidMutation("preset.emptyName") }
                let key = name.precomposedStringWithCanonicalMapping.lowercased()
                let conflicts = try store.query("SELECT id FROM presets WHERE name_key=? AND id<>?", params: [.text(key), .text(id)])
                guard conflicts.isEmpty else { throw DatabaseError.invalidMutation("preset.nameConflict") }
                let previous = try store.query("SELECT document FROM presets WHERE id=?", params: [.text(id)])
                if replacing { guard confirmedPresetHash == (try store.presetContentHash(id:id)) else { throw DatabaseError.invalidMutation("preset.confirmationStale") } }
                guard replacing ? !previous.isEmpty : previous.isEmpty else { throw DatabaseError.invalidMutation(replacing ? "preset.notFound" : "preset.idConflict") }
                var archive: ProjectArchive?
                if let pid = request.projectId {
                    guard let revision = request.expectedRevision else { throw DatabaseError.invalidMutation("preset.revisionRequired") }
                    archive = try store.projectArchive(projectID: pid)
                    guard archive?.tables["projects"]?.first?["revision"] == .int(Int64(revision)) else { throw DatabaseError.casConflict(entity: "project:\(pid)", expected: revision) }
                }
                let root = archive?.tables["projects"]?.first
                let project: JSONValue
                if case .text(let raw) = root?["document"] { project = try JSONValue.decode(Data(raw.utf8)) } else { project = .object([:]) }
                let imported = try request.jsonPayload?["importedPreset"].map { try store.sanitizeImportedPreset($0) }
                guard var intent = (imported?["intent"] ?? request.jsonPayload?["intent"] ?? ProjectIntent.read(document: project)).object else { throw DatabaseError.invalidMutation("preset.intentRequired") }
                intent["permissions"] = .array([]); intent["referenceId"] = .null
                let now = ISO8601DateFormatter().string(from: Date())
                let created: JSONValue
                if case .text(let raw) = previous.first?.first { created = try store.presetDocument(raw)["createdAt"] ?? .string(now) } else { created = .string(now) }
                let targets = try imported?["roleParams"]?["targets"]?.array ?? archive.map { try store.capturedPresetTargets($0) } ?? []
                let document: JSONValue = .object(["id": .string(id), "name": .string(name), "schemaVersion": .integer(1),
                    "intent": .object(intent), "policies": imported?["policies"] ?? .object([:]),
                    "roleParams": .object(["sourceProjectId": imported == nil ? (request.projectId.map(JSONValue.string) ?? .null) : .null, "targets": .array(targets)]),
                    "createdAt": created, "updatedAt": .string(now)])
                try store.validatePreset(document)
                let json = try CanonicalJSON.serialize(document.foundation)
                if replacing { try store.execute("UPDATE presets SET name_key=?,document=? WHERE id=?", params: [.text(key), .text(json), .text(id)]) }
                else { try store.execute("INSERT INTO presets(id,name_key,document) VALUES(?,?,?)", params: [.text(id), .text(key), .text(json)]) }
                return ["id": id, "name": name, "presetJson": json]
            }
            guard let id = requestedID else { throw DatabaseError.invalidMutation("preset.idRequired") }
            let rows = try store.query("SELECT document FROM presets WHERE id=?", params: [.text(id)])
            guard case .text(let raw) = rows.first?.first else { throw DatabaseError.invalidMutation("preset.notFound") }
            let preset = try store.presetDocument(raw)
            switch request.command {
            case "preset.rename":
                let name = (request.payload["name"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                guard !name.isEmpty else { throw DatabaseError.invalidMutation("preset.emptyName") }
                let key = name.precomposedStringWithCanonicalMapping.lowercased()
                guard try store.query("SELECT id FROM presets WHERE name_key=? AND id<>?", params: [.text(key), .text(id)]).isEmpty else { throw DatabaseError.invalidMutation("preset.nameConflict") }
                var updated = preset.object!; updated["name"] = .string(name); updated["updatedAt"] = .string(ISO8601DateFormatter().string(from: Date()))
                try store.execute("UPDATE presets SET name_key=?,document=? WHERE id=?", params: [.text(key), .text(try CanonicalJSON.serialize(JSONValue.object(updated).foundation)), .text(id)])
                return ["id": id, "name": name]
            case "preset.delete":
                guard confirmedPresetHash == CanonicalJSON.sha256Hex(data:Data(raw.utf8)) else { throw DatabaseError.invalidMutation("preset.confirmationStale") }
                try store.execute("DELETE FROM plugin_saved_pins WHERE owner_type='preset' AND owner_id=?", params: [.text(id)])
                try store.execute("DELETE FROM presets WHERE id=?", params: [.text(id)])
                return ["deleted": id]
            case "preset.apply":
                guard let pid = request.projectId, let revision = request.expectedRevision else { throw DatabaseError.invalidMutation("preset.projectAndRevisionRequired") }
                let archive = try store.projectArchive(projectID: pid)
                let statements = try store.presetEffectStatements(preset, archive: archive, projectID: pid)
                let intent = preset["intent"]!
                let json = try CanonicalJSON.serialize(intent.foundation)
                let next = try store.mutateProject(projectID: pid, expectedRevision: revision, statements: statements + [
                    ("UPDATE projects SET document=json_set(document,'$.intent',json(?),'$.intentGoals',json(?)) WHERE id=?", [.text(json), .text(try CanonicalJSON.serialize(intent["goals"]!.foundation)), .text(pid)])])
                try RoutingGraph.validateDSPBindings(archive: store.projectArchive(projectID: pid),repoRoot:store.repoRoot)
                return ["id": id, "name": preset["name"]!.string!, "revision": String(next), "intentJson": json, "consentInherited": "false", "graphJson": try store.projectArchive(projectID: pid).json()]
            default: throw DatabaseError.invalidMutation("preset.unknownCommand")
            }
        }
    }

    private func presetEffectStatements(_ preset: JSONValue, archive: ProjectArchive, projectID: String) throws -> [(String, [SQLiteValue])] {
        guard (preset["roleParams"]?["legacyEffectParameters"]?.object ?? [:]).isEmpty else { throw DatabaseError.invalidMutation("preset.legacyTargetMappingRequired") }
        guard let targets = preset["roleParams"]?["targets"]?.array else { throw DatabaseError.invalidMutation("preset.invalidTargets") }
        let sameProject = preset["roleParams"]?["sourceProjectId"] == .string(projectID)
        var statements: [(String, [SQLiteValue])] = [], mappedEffects = Set<String>()
        func resolveTarget(_ target: JSONValue) throws -> String {
            guard let kind = target["kind"]?.string, ["track", "bus"].contains(kind) else { throw DatabaseError.invalidMutation("preset.invalidTarget") }
            let candidates = try (archive.tables[kind == "track" ? "tracks" : "buses"] ?? []).filter { row in
                if sameProject { return row["id"] == target["id"]?.string.map(SQLiteValue.text) }
                guard case .text(let raw) = row["document"] else { throw DatabaseError.integrityCheckFailed("preset.target") }
                let doc = try JSONValue.decode(Data(raw.utf8))
                if kind == "track" { return (doc["role"] ?? .string("other")) == target["role"] }
                let type = doc["type"] ?? doc["kind"] ?? .string(row["parent_id"] == .null ? "master" : "group")
                return type == target["busType"] && (doc["name"] ?? .string("")) == target["name"]
            }
            guard candidates.count == 1, case .text(let id) = candidates[0]["id"] else { throw DatabaseError.invalidMutation("preset.targetMappingRequired") }
            return id
        }
        var targetMap: [String: String] = [:]
        for target in targets {
            let targetID = try resolveTarget(target)
            if let savedID = target["id"]?.string { targetMap[savedID] = targetID }
        }
        for target in targets {
            guard let kind = target["kind"]?.string, let savedEffects = target["effects"]?.array else { throw DatabaseError.invalidMutation("preset.invalidTarget") }
            let targetID = try resolveTarget(target)
            for saved in savedEffects {
                var state = try NativeEffectState.read(saved, repoRoot: repoRoot)
                if let type = state["type"]?.string, ["offset_phase", "parallel_compression"].contains(type),
                   let source = state["params"]?[type + ".source"]?.string {
                    let nodes=Set(((archive.tables["tracks"] ?? []) + (archive.tables["buses"] ?? [])).compactMap { row -> String? in if case .text(let id)=row["id"] { return id };return nil })
                    guard let mapped = targetMap[source] ?? (sameProject && nodes.contains(source) ? source:nil) else { throw DatabaseError.invalidMutation("preset.targetMappingRequired") }
                    var params = state["params"]!.object!; params[type + ".source"] = .string(mapped)
                    state["params"] = .object(params)
                }
                let existing = try (archive.tables["effects"] ?? []).filter { row in
                    guard row[kind == "track" ? "target_track_id" : "target_bus_id"] == .text(targetID), case .text(let raw) = row["document"] else { return false }
                    if sameProject { return row["id"] == saved["id"]?.string.map(SQLiteValue.text) }
                    let doc = try JSONValue.decode(Data(raw.utf8))
                    return (doc["type"] ?? doc["effectType"] ?? doc["effectId"]) == state["type"]
                }
                guard existing.count <= 1 else { throw DatabaseError.invalidMutation("preset.effectMappingRequired") }
                let effectID: String
                var document: [String: JSONValue] = [:]
                if let row = existing.first, case .text(let eid) = row["id"], case .text(let raw) = row["document"] {
                    effectID = eid; document = try JSONValue.decode(Data(raw.utf8)).object ?? [:]
                    let current = try NativeEffectState.read(.object(document), repoRoot: repoRoot)
                    guard current["type"] == state["type"] else { throw DatabaseError.invalidMutation("preset.effectTypeMismatch") }
                    for lock in current["paramLocks"]?.array?.compactMap(\.string) ?? [] {
                        guard current["params"]?[lock] == state["params"]?[lock] else { throw DatabaseError.invalidMutation("preset.parameterLocked") }
                    }
                    let locks = Set((current["paramLocks"]?.array?.compactMap(\.string) ?? []) + (state["paramLocks"]?.array?.compactMap(\.string) ?? []))
                    state["paramLocks"] = .array(locks.sorted().map(JSONValue.string))
                } else { effectID = UUID().uuidString }
                guard mappedEffects.insert(effectID).inserted else { throw DatabaseError.invalidMutation("preset.effectMappingRequired") }
                document.merge(state) { _, new in new }; document.removeValue(forKey: "paramsJson"); document.removeValue(forKey: "bands")
                let json = try CanonicalJSON.serialize(JSONValue.object(document).foundation)
                if existing.isEmpty {
                    statements.append(("INSERT INTO effects(id,project_id,target_track_id,target_bus_id,document) VALUES(?,?,?,?,?)", [.text(effectID), .text(projectID), kind == "track" ? .text(targetID) : .null, kind == "bus" ? .text(targetID) : .null, .text(json)]))
                } else { statements.append(("UPDATE effects SET document=? WHERE id=? AND project_id=?", [.text(json), .text(effectID), .text(projectID)])) }
            }
        }
        return statements
    }
}

extension DatabaseStore {
    /// Canonical JSON import is data. It cannot import permission, source or plugin ownership.
    public func sanitizeImportedPreset(_ value: JSONValue) throws -> JSONValue {
        let schema = try JSONValue.decode(Data(contentsOf:repoRoot.appendingPathComponent("contracts/domain.schema.json")))
        try JSONSchemaValidator(root:schema).validate(value,schema:.object(["$ref":.string("#/$defs/preset")]))
        var intent = value["intent"]!.object!
        intent["permissions"] = .array([]); intent["referenceId"] = .null
        var targets: [JSONValue] = []
        guard let sourceTargets = value["roleParams"]?["targets"]?.array else { throw DatabaseError.invalidMutation("preset.invalidTargets") }
        for target in sourceTargets {
            guard let kind = target["kind"]?.string, ["track","bus"].contains(kind), let effects = target["effects"]?.array else { throw DatabaseError.invalidMutation("preset.invalidTarget") }
            var cleaned: [JSONValue] = []
            for effect in effects {
                let type = effect["type"]?.string ?? effect["effectType"]?.string ?? effect["effectId"]?.string
                if ["external_plugin","reference"].contains(type ?? "") { continue }
                var native = try NativeEffectState.read(effect,repoRoot:repoRoot)
                var params = native["params"]?.object ?? [:]
                let registry = try JSONValue.decode(Data(contentsOf:repoRoot.appendingPathComponent("registries/dsp_parameters.json")))
                let definitions = registry["effects"]?.array?.first { $0["id"]?.string == native["type"]?.string }?["parameters"]?.array ?? []
                for definition in definitions where definition["reference"] != nil {
                    if let id = definition["id"]?.string { params[id] = definition["default"] ?? .null }
                }
                native["params"] = .object(params)
                cleaned.append(.object(native))
            }
            targets.append(.object(["kind":.string(kind),"role":target["role"] ?? .string("other"),"name":target["name"] ?? .string(""),"busType":target["busType"] ?? .string("group"),"effects":.array(cleaned)]))
        }
        var clean = value.object!
        clean["intent"] = .object(intent); clean["roleParams"] = .object(["sourceProjectId":.null,"targets":.array(targets)])
        // The current preset application has no executable policy/import context.
        clean["policies"] = .object([:])
        try validatePreset(.object(clean))
        return .object(clean)
    }
}
