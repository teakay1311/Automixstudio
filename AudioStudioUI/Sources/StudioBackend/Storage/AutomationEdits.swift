import Foundation

extension DatabaseStore {
    func editAutomation(_ request: IPCRequestEnvelope) throws -> IPCResponseEnvelope {
        guard let pid = request.projectId, let revision = request.expectedRevision,
              let laneID = request.payload["laneId"], let operation = request.payload["operation"],
              let point = request.jsonPayload?["point"] else { throw DatabaseError.invalidMutation("automation.projectLaneAndPointRequired") }
        return try requestTransaction(request) { store in
            let context = request.nativeAutomationContext
            if let context {
                guard context.projectID == pid, context.expectedRevision == revision else { throw DatabaseError.scopeMismatch }
            }
            let rows = try store.query("SELECT a.effect_id,a.document FROM automation a JOIN effects e ON e.id=a.effect_id WHERE a.id=? AND e.project_id=?", params: [.text(laneID), .text(pid)])
            // An existing foreign lane must never be rebound to a local effect.
            if rows.isEmpty, !(try store.query("SELECT 1 FROM automation WHERE id=?", params: [.text(laneID)])).isEmpty { throw DatabaseError.scopeMismatch }
            let storedLane: JSONValue?
            let effectID: String
            if let row = rows.first, case .text(let id) = row[0], case .text(let raw) = row[1] {
                effectID = id; storedLane = try JSONValue.decode(Data(raw.utf8))
            } else if let context { effectID = context.effectID; storedLane = nil }
            else { throw DatabaseError.invalidMutation("automation.laneNotFound") }
            guard context == nil || context?.effectID == effectID else { throw DatabaseError.scopeMismatch }
            let effects = try store.query("SELECT document FROM effects WHERE id=? AND project_id=?", params: [.text(effectID), .text(pid)])
            guard case .text(let raw) = effects.first?.first else { throw DatabaseError.scopeMismatch }
            let state = try NativeEffectState.read(JSONValue.decode(Data(raw.utf8)), repoRoot: store.repoRoot)
            let kind = state["type"]!.string!
            guard let target = storedLane?["targetParam"]?.string ?? context?.targetParam else { throw DatabaseError.invalidMutation("automation.targetRequired") }
            guard context == nil || context?.targetParam == target else { throw DatabaseError.scopeMismatch }
            let registry = try JSONValue.decode(Data(contentsOf: store.repoRoot.appendingPathComponent("registries/dsp_parameters.json")))
            let definitions = Dictionary(uniqueKeysWithValues: (registry["effects"]?.array?.first { $0["id"]?.string == kind }?["parameters"]?.array ?? []).compactMap { parameter in
                parameter["id"]?.string.map { ($0, parameter) }
            })
            guard let definition = definitions[target], definition["automatable"] == .bool(true),
                  ["number", "integer"].contains(definition["type"]?.string ?? ""),
                  let lower = definition["min"]?.number, let upper = definition["max"]?.number else { throw DatabaseError.invalidMutation("automation.notAutomatable") }
            guard !(state["paramLocks"]?.array ?? []).contains(.string(target)) else { throw DatabaseError.invalidMutation("automation.parameterLocked") }
            let allRows = try store.query("SELECT id,document FROM automation WHERE effect_id=?", params: [.text(effectID)])
            let stored = try allRows.map { row -> (String, JSONValue) in
                guard case .text(let id) = row[0], case .text(let raw) = row[1] else { throw DatabaseError.integrityCheckFailed("automation.row") }
                return (id, try JSONValue.decode(Data(raw.utf8)))
            }
            let curves = try PersistedAutomation.normalize(stored, effectID: effectID, kind: kind, definitions: definitions)
            let curve = curves.first { $0.document["targetParam"] == .string(target) }
            guard curve == nil || curve!.sourceIDs.contains(laneID) else { throw DatabaseError.invalidMutation("automation.duplicateTarget") }
            var lane = curve?.document ?? [:]
            guard let frame = point["frame"]?.integer, frame >= 0, let value = point["value"]?.number,
                  value.isFinite, (lower...upper).contains(value), point["locked"]?.bool != nil,
                  definition["type"] != .string("integer") || value.rounded() == value else { throw DatabaseError.invalidMutation("automation.invalidPoint") }
            var points = lane["points"]?.array ?? []
            let index = points.firstIndex { $0["frame"]?.integer == frame }
            switch operation {
            case "add":
                guard index == nil else { throw DatabaseError.invalidMutation("automation.duplicateFrame") }; points.append(point)
            case "update", "remove":
                guard let index else { throw DatabaseError.invalidMutation("automation.pointNotFound") }
                guard points[index]["locked"] != .bool(true) else { throw DatabaseError.invalidMutation("automation.pointLocked") }
                if operation == "remove" { points.remove(at: index) } else { points[index] = point }
            case "reset": points.removeAll { $0["locked"] != .bool(true) }
            default: throw DatabaseError.invalidMutation("automation.operation")
            }
            let minimumSmoothing = kind == "gain" ? 20.0 : 50.0
            if let smoothing = context?.smoothingMs {
                guard smoothing.isFinite, smoothing >= minimumSmoothing else { throw DatabaseError.invalidMutation("automation.invalidSmoothing") }
            }
            points.sort { $0["frame"]!.integer! < $1["frame"]!.integer! }
            lane["id"] = .string(laneID); lane["effectId"] = .string(effectID); lane["targetParam"] = .string(target)
            lane["interpolation"] = context?.interpolation.map(JSONValue.string) ?? lane["interpolation"] ?? .string("linear")
            lane["bounds"] = .array([.number(lower), .number(upper)])
            lane["smoothingMs"] = context?.smoothingMs.map(JSONValue.number) ?? lane["smoothingMs"] ?? .number(minimumSmoothing)
            lane["points"] = .array(points); lane["mode"] = .string("manual")
            let schema = try JSONValue.decode(Data(contentsOf: store.repoRoot.appendingPathComponent("contracts/domain.schema.json")))
            try JSONSchemaValidator(root: schema).validate(.object(lane), schema: .object(["$ref": .string("#/$defs/automation")]))
            var statements: [(String, [SQLiteValue])] = (curve?.sourceIDs ?? []).map {
                ("DELETE FROM automation WHERE id=? AND effect_id=?", [.text($0), .text(effectID)])
            }
            statements.append(("INSERT INTO automation(id,effect_id,document) VALUES(?,?,?)", [.text(laneID), .text(effectID), .text(try CanonicalJSON.serialize(JSONValue.object(lane).foundation))]))
            let next = try store.mutateProject(projectID: pid, expectedRevision: revision, statements: statements)
            return ["laneId": laneID, "revision": String(next), "points": String(points.count)]
        }
    }
}
