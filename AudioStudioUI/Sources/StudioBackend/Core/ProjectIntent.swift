import Foundation

public enum ProjectIntent {
    public static func read(document: JSONValue) -> JSONValue {
        var intent: [String: JSONValue] = [
            "task": .string("mix_master"), "mode": .string("smart"),
            "styleContext": .string("auto"), "styleTarget": .string("balanced"),
            "intensity": .integer(50), "preserveCharacter": .bool(true), "permissions": .array([]),
            "loudness": .object(["mode": .string("auto"), "targetLUFS": .null, "maxTruePeakDBTP": .integer(-1)]),
            "goals": .object(["vocal": .integer(50), "bass": .integer(50), "space": .integer(50), "punch": .integer(50)]),
            "referenceId": .null, "referenceStrength": .integer(50)
        ]
        if let saved = document["intent"]?.object { intent.merge(saved) { _, new in new } }
        if document["intent"]?["goals"] == nil, let legacy = document["intentGoals"] { intent["goals"] = legacy }
        // Legacy transport hints are not part of the canonical intent. Reading
        // must never mutate the project revision or its immutable history.
        intent.removeValue(forKey: "fallbackDSP")
        return .object(intent)
    }

    public static func validate(_ intent: JSONValue, repoRoot: URL) throws {
        let schema = try JSONValue.decode(Data(contentsOf: repoRoot.appendingPathComponent("contracts/domain.schema.json")))
        try JSONSchemaValidator(root: schema).validate(intent, schema: .object(["$ref": .string("#/$defs/intent")]))
        let profiles = try JSONValue.decode(Data(contentsOf: repoRoot.appendingPathComponent("registries/mastering_profiles.json")))
        guard let style = intent["styleTarget"]?.string, profiles[style] != nil else {
            throw DatabaseError.invalidMutation("intent.unknownStyle")
        }
    }
}

extension DatabaseStore {
    public func projectIntent(projectID: String) throws -> (intent: JSONValue, revision: Int) {
        let rows = try query("SELECT document,revision FROM projects WHERE id=?", params: [.text(projectID)])
        guard let row = rows.first, case .text(let raw) = row[0], case .int(let revision) = row[1] else { throw DatabaseError.scopeMismatch }
        let intent = ProjectIntent.read(document: try JSONValue.decode(Data(raw.utf8)))
        try ProjectIntent.validate(intent, repoRoot: repoRoot)
        return (intent, Int(revision))
    }

}
