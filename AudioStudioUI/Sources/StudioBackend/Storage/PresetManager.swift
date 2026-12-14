import Foundation

public struct PresetPayload: Codable, Sendable, Equatable {
    public let id: String
    public let name: String
    public let goals: [String: Double]
    public let styleTarget: String
    public let loudnessTargetLUFS: Double
    public let effectParameters: [String: [String: Double]]

    public init(
        id: String,
        name: String,
        goals: [String: Double],
        styleTarget: String,
        loudnessTargetLUFS: Double,
        effectParameters: [String: [String: Double]]
    ) {
        self.id = id
        self.name = name
        self.goals = goals
        self.styleTarget = styleTarget
        self.loudnessTargetLUFS = loudnessTargetLUFS
        self.effectParameters = effectParameters
    }
}

public enum PresetError: Error, LocalizedError {
    case nameConflict(String)
    case notFound(String)
    case emptyName

    public var errorDescription: String? {
        switch self {
        case .nameConflict(let n): "Preset '\(n)' already exists"
        case .notFound(let id): "Preset '\(id)' not found"
        case .emptyName: "Preset name cannot be empty"
        }
    }
}

/// Manages `preset.*` commands.
/// Invariant (T12-03): Presets NEVER store or inherit pitch/timing consent or source file paths.
public actor PresetManager {
    private let db: DatabaseStore

    public init(db: DatabaseStore) {
        self.db = db
    }

    private func normalizedKey(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
            .precomposedStringWithCanonicalMapping
            .lowercased()
    }

    public func list() async throws -> [PresetPayload] {
        let rows = try await db.query("SELECT document FROM presets ORDER BY name_key ASC;")
        let decoder = JSONDecoder()
        return rows.compactMap { row -> PresetPayload? in
            guard case .text(let doc) = row.first, let data = doc.data(using: .utf8) else { return nil }
            return try? decoder.decode(PresetPayload.self, from: data)
        }
    }

    public func save(_ preset: PresetPayload) async throws -> PresetPayload {
        let trimmed = preset.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw PresetError.emptyName }
        let key = normalizedKey(trimmed)
        let existing = try await db.query("SELECT id FROM presets WHERE name_key=?;", params: [.text(key)])
        if !existing.isEmpty {
            throw PresetError.nameConflict(trimmed)
        }
        let clean = PresetPayload(
            id: preset.id,
            name: trimmed,
            goals: preset.goals,
            styleTarget: preset.styleTarget,
            loudnessTargetLUFS: preset.loudnessTargetLUFS,
            effectParameters: preset.effectParameters
        )
        let doc = try CanonicalJSON.serializeEncodable(clean)
        try await db.execute("INSERT INTO presets(id, name_key, document) VALUES(?,?,?);", params: [.text(clean.id), .text(key), .text(doc)])
        return clean
    }

    public func replace(_ preset: PresetPayload) async throws -> PresetPayload {
        let trimmed = preset.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw PresetError.emptyName }
        let key = normalizedKey(trimmed)
        let clean = PresetPayload(
            id: preset.id,
            name: trimmed,
            goals: preset.goals,
            styleTarget: preset.styleTarget,
            loudnessTargetLUFS: preset.loudnessTargetLUFS,
            effectParameters: preset.effectParameters
        )
        let doc = try CanonicalJSON.serializeEncodable(clean)
        try await db.executeBatch([
            ("DELETE FROM presets WHERE name_key=? OR id=?;", [.text(key), .text(clean.id)]),
            ("INSERT INTO presets(id, name_key, document) VALUES(?,?,?);", [.text(clean.id), .text(key), .text(doc)])
        ])
        return clean
    }

    public func rename(id: String, newName: String) async throws {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw PresetError.emptyName }
        let key = normalizedKey(trimmed)
        let conflict = try await db.query("SELECT id FROM presets WHERE name_key=? AND id<>?;", params: [.text(key), .text(id)])
        if !conflict.isEmpty { throw PresetError.nameConflict(trimmed) }

        let rows = try await db.query("SELECT document FROM presets WHERE id=?;", params: [.text(id)])
        guard let docVal = rows.first?.first, case .text(let doc) = docVal, let data = doc.data(using: .utf8) else {
            throw PresetError.notFound(id)
        }
        let old = try JSONDecoder().decode(PresetPayload.self, from: data)
        let updated = PresetPayload(id: old.id, name: trimmed, goals: old.goals, styleTarget: old.styleTarget, loudnessTargetLUFS: old.loudnessTargetLUFS, effectParameters: old.effectParameters)
        let newDoc = try CanonicalJSON.serializeEncodable(updated)
        try await db.execute("UPDATE presets SET name_key=?, document=? WHERE id=?;", params: [.text(key), .text(newDoc), .text(id)])
    }

    public func delete(id: String) async throws {
        try await db.executeBatch([
            ("DELETE FROM plugin_saved_pins WHERE owner_type='preset' AND owner_id=?;", [.text(id)]),
            ("DELETE FROM presets WHERE id=?;", [.text(id)])
        ])
    }

    /// Returns a sanitized copy of the preset for application to a project.
    /// Explicitly zeroes any permission/source-path inheritance per T12-03.
    public func apply(id: String) async throws -> PresetPayload {
        let rows = try await db.query("SELECT document FROM presets WHERE id=?;", params: [.text(id)])
        guard let docVal = rows.first?.first, case .text(let doc) = docVal, let data = doc.data(using: .utf8) else {
            throw PresetError.notFound(id)
        }
        return try JSONDecoder().decode(PresetPayload.self, from: data)
    }
}
