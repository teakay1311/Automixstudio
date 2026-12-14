import Foundation

/// Read historical point rows as one curve. Reading never rewrites stored data.
enum PersistedAutomation {
    struct Lane {
        let id: String
        let sourceIDs: [String]
        let document: [String: JSONValue]
    }

    static func normalize(_ rows: [(String, JSONValue)], effectID: String, kind: String,
                          definitions: [String: JSONValue]) throws -> [Lane] {
        var groups: [String: [(String, JSONValue)]] = [:]
        for row in rows {
            guard let target = row.1["targetParam"]?.string else {
                throw DatabaseError.invalidMutation("snapshot.automationNeedsMigration")
            }
            groups[target, default: []].append(row)
        }
        return try groups.keys.sorted().map { target in
            let group = groups[target]!.sorted { $0.0 < $1.0 }
            guard let definition = definitions[target], definition["automatable"] == .bool(true),
                  let lower = definition["min"]?.number, let upper = definition["max"]?.number else {
                throw DatabaseError.invalidMutation("automation.notAutomatable")
            }
            let canonical = group.filter { $0.1["points"] != nil }
            guard canonical.isEmpty || group.count == 1 else {
                throw DatabaseError.invalidMutation("automation.ambiguousLanes")
            }
            let id = group[0].0
            var lane = canonical.first?.1.object ?? [:]
            let rawPoints = canonical.first?.1["points"]?.array ?? group.map { $0.1 }
            var frames = Set<Int64>()
            let points = try rawPoints.map { point -> JSONValue in
                let frame = point["frame"]?.integer
                    ?? point["frame"]?.number.flatMap { Int64(exactly: $0) }
                    ?? point["frame"]?.string.flatMap(Int64.init)
                let value = point["value"]?.number ?? point["value"]?.string.flatMap(Double.init)
                guard let frame, frame >= 0, frames.insert(frame).inserted,
                      let value, value.isFinite, (lower...upper).contains(value),
                      definition["type"]?.string != "integer" || value.rounded() == value else {
                    throw DatabaseError.invalidMutation("automation.invalidStoredPoint")
                }
                let locked: Bool
                switch point["locked"] {
                case nil: locked = false
                case .bool(let value): locked = value
                case .string("true"): locked = true
                case .string("false"): locked = false
                default: throw DatabaseError.invalidMutation("automation.invalidStoredLock")
                }
                return .object(["frame": .integer(frame), "value": .number(value), "locked": .bool(locked)])
            }.sorted { $0["frame"]!.integer! < $1["frame"]!.integer! }
            lane["id"] = .string(id); lane["effectId"] = .string(effectID)
            lane["targetParam"] = .string(target)
            lane["bounds"] = .array([.number(lower), .number(upper)])
            lane["interpolation"] = lane["interpolation"] ?? .string("linear")
            lane["smoothingMs"] = lane["smoothingMs"] ?? .integer(kind == "gain" ? 20 : 50)
            lane["mode"] = lane["mode"] ?? .string("manual")
            lane["points"] = .array(points)
            return Lane(id: id, sourceIDs: group.map { $0.0 }, document: lane)
        }
    }
}
