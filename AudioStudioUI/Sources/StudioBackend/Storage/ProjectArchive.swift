import Foundation

/// Metadata closure of one project. Audio and immutable artifacts remain linked, never overwritten.
public struct ProjectArchive: Codable, Sendable {
    public var tables: [String: [[String: SQLiteValue]]]

    static let snapshots = "SELECT hash FROM snapshots WHERE project_id=?"
    static let effects = "SELECT id FROM effects WHERE project_id=?"
    static let versions = "SELECT id FROM render_versions WHERE project_id=?"
    static let jobs = "SELECT id FROM jobs WHERE snapshot_hash IN (\(snapshots))"
    static let installations = "SELECT installation_id FROM plugin_effect_pins WHERE effect_id IN (\(effects)) UNION SELECT installation_id FROM plugin_snapshot_pins WHERE snapshot_hash IN (\(snapshots)) UNION SELECT installation_id FROM plugin_saved_pins WHERE owner_type='version' AND owner_id IN (\(versions))"
    static let profiles = "SELECT profile_id FROM plugin_effect_pins WHERE effect_id IN (\(effects)) UNION SELECT profile_id FROM plugin_snapshot_pins WHERE snapshot_hash IN (\(snapshots)) UNION SELECT profile_id FROM plugin_saved_pins WHERE owner_type='version' AND owner_id IN (\(versions))"
    static let evidence = "SELECT evidence_id FROM plugin_profile_evidence WHERE profile_id IN (\(profiles))"
    static let artifacts = "SELECT artifact_id FROM version_artifacts WHERE version_id IN (\(versions)) UNION SELECT state_artifact_id FROM plugin_effect_pins WHERE effect_id IN (\(effects)) UNION SELECT state_artifact_id FROM plugin_snapshot_pins WHERE snapshot_hash IN (\(snapshots)) UNION SELECT state_artifact_id FROM plugin_saved_pins WHERE owner_type='version' AND owner_id IN (\(versions)) UNION SELECT log_artifact_id FROM plugin_evidence WHERE evidence_id IN (\(evidence))"

    static let owned: [(String, String)] = [
        ("projects", "id=?"), ("assets", "project_id=?"), ("buses", "project_id=?"),
        ("tracks", "project_id=?"), ("effects", "project_id=?"), ("routing_edges", "project_id=?"),
        ("automation", "effect_id IN (\(effects))"), ("snapshots", "project_id=?"),
        ("jobs", "snapshot_hash IN (\(snapshots))"), ("job_events", "job_id IN (\(jobs))"),
        ("job_models", "job_id IN (\(jobs))"), ("checkpoints", "job_id IN (\(jobs))"),
        ("render_versions", "project_id=?"), ("qc_reports", "version_id IN (\(versions))"),
        ("version_artifacts", "version_id IN (\(versions))"), ("exports", "version_id IN (\(versions))"),
        ("plugin_project_extensions", "project_id=?"), ("plugin_effect_pins", "effect_id IN (\(effects))"),
        ("plugin_snapshot_pins", "snapshot_hash IN (\(snapshots))"),
        ("plugin_saved_pins", "owner_type='version' AND owner_id IN (\(versions))"),
    ]
    static let globals: [(String, String)] = [
        ("artifacts", "id IN (\(artifacts))"),
        ("model_versions", "(model_id,version) IN (SELECT model_id,version FROM job_models WHERE job_id IN (\(jobs)))"),
        ("plugin_catalog", "plugin_id IN (SELECT plugin_id FROM plugin_installations WHERE installation_id IN (\(installations)))"),
        ("plugin_installations", "installation_id IN (\(installations))"),
        ("plugin_profiles", "profile_id IN (\(profiles))"), ("plugin_evidence", "evidence_id IN (\(evidence))"),
        ("plugin_profile_evidence", "profile_id IN (\(profiles))"),
        ("plugin_configuration_evidence", "profile_id IN (\(profiles))"),
    ]
    static func bindings(_ sql: String, projectID: String) -> [SQLiteValue] {
        sql.filter { $0 == "?" }.map { _ in .text(projectID) }
    }

    static func capture(projectID: String, query: (String, [SQLiteValue]) throws -> [[SQLiteValue]]) throws -> ProjectArchive {
        var result: [String: [[String: SQLiteValue]]] = [:]
        for (table, filter) in globals + owned {
            let columns = try query("PRAGMA table_info(\(table))", []).map { row -> String in
                guard case .text(let name) = row[1] else { throw DatabaseError.integrityCheckFailed("Invalid archive schema") }
                return name
            }
            let sql = "SELECT * FROM \(table) WHERE \(filter) ORDER BY rowid"
            result[table] = try query(sql, bindings(sql, projectID: projectID)).map { row in
                Dictionary(uniqueKeysWithValues: zip(columns, row))
            }
        }
        guard result["projects"]?.count == 1 else { throw DatabaseError.scopeMismatch }
        return ProjectArchive(tables: result)
    }

    public func json() throws -> String {
        let object = tables.mapValues { rows in rows.map { row in row.mapValues { value -> Any in
            switch value { case .int(let n): return n; case .double(let n): return n; case .text(let s): return s; case .null: return NSNull() }
        } } }
        return try CanonicalJSON.serialize(object)
    }

    func copied(projectID: String, name: String) throws -> ProjectArchive {
        var result = self
        var mapping: [String: String] = [:]
        for (table, _) in Self.owned {
            for row in tables[table] ?? [] {
                if case .text(let id) = row["id"] { mapping[id] = table == "projects" ? projectID : UUID().uuidString }
            }
        }
        let protectedKeys: Set<String> = ["name", "label", "text", "path", "locatorToken", "sha256", "sourceHash", "fingerprint", "profileHash", "environmentHash"]
        func remap(_ value: Any, key: String = "") -> Any {
            if protectedKeys.contains(key) { return value }
            if let string = value as? String {
                if ["paramsJson", "tracksJson", "intentJson", "graphJson"].contains(key),
                   let nested = try? JSONSerialization.jsonObject(with: Data(string.utf8)),
                   let encoded = try? CanonicalJSON.serialize(remap(nested)) { return encoded }
                return mapping[string] ?? string
            }
            if let array = value as? [Any] { return array.map { remap($0) } }
            if let object = value as? [String: Any] {
                return Dictionary(uniqueKeysWithValues: object.map { (mapping[$0.key] ?? $0.key, remap($0.value, key: $0.key)) })
            }
            return value
        }
        // Snapshot hashes are recomputed for the new project; historical rows are untouched.
        for row in tables["snapshots"] ?? [] {
            guard case .text(let oldHash) = row["hash"], case .text(let document) = row["document"] else { throw DatabaseError.integrityCheckFailed("Invalid snapshot") }
            let value = try JSONSerialization.jsonObject(with: Data(document.utf8))
            var mapped = remap(value)
            if var object=mapped as? [String:Any],object["snapshotHash"] != nil { object.removeValue(forKey:"snapshotHash");mapped=object }
            mapping[oldHash] = try CanonicalJSON.sha256Hex(of: mapped)
        }
        for (table, _) in Self.owned {
            result.tables[table] = try (tables[table] ?? []).map { original in
                var row = original
                for (column, value) in original {
                    if column == "document", case .text(let document) = value {
                        let object = try JSONSerialization.jsonObject(with: Data(document.utf8))
                        row[column] = .text(try CanonicalJSON.serialize(remap(object)))
                    } else if case .text(let text) = value, let replacement = mapping[text] {
                        row[column] = .text(replacement)
                    }
                }
                if table == "projects" {
                    row["name"] = .text(name); row["revision"] = .int(0)
                    if case .text(let document) = row["document"], var object = try JSONSerialization.jsonObject(with: Data(document.utf8)) as? [String: Any] {
                        object["id"] = projectID; object["name"] = name; object["revision"] = 0
                        object.removeValue(forKey: "consentGrants")
                        row["document"] = .text(try CanonicalJSON.serialize(object))
                    }
                }
                if table == "jobs", case .text(let state) = row["state"], ["queued","preflight","waitingForConsent","waitingForModel","running","pausing","cancelling","pause_requested","cancel_requested"].contains(state) {
                    row["state"] = .text("paused")
                    if case .text(let raw)=row["document"],var document=try JSONSerialization.jsonObject(with:Data(raw.utf8)) as? [String:Any] {
                        document["recoveryHold"]=true;document["resumeRequested"]=false;document.removeValue(forKey:"ownerPID")
                        row["document"] = .text(try CanonicalJSON.serialize(document))
                    }
                }
                if table == "snapshots", case .text(let hash) = row["hash"], case .text(let document) = row["document"] {
                    var object=try JSONSerialization.jsonObject(with:Data(document.utf8))
                    if var value=object as? [String:Any],value["snapshotHash"] != nil {
                        guard value["snapshotHash"] as? String==hash else { throw DatabaseError.integrityCheckFailed("Copied snapshot self hash mismatch") }
                        value.removeValue(forKey:"snapshotHash");object=value
                    }
                    guard try CanonicalJSON.sha256Hex(of:object)==hash else { throw DatabaseError.integrityCheckFailed("Snapshot dependency cannot be copied safely") }
                }
                return row
            }
        }
        return result
    }
}

extension DatabaseStore {
    public func projectArchive(projectID: String) throws -> ProjectArchive {
        try inTransaction { try ProjectArchive.capture(projectID: projectID) { try query($0, params: $1) } }
    }

    private func removeOwnedProjectRows(projectID: String, includeProject: Bool) throws {
        let active = try query("SELECT 1 FROM jobs WHERE snapshot_hash IN (\(ProjectArchive.snapshots)) AND state IN ('queued','preflight','waitingForConsent','waitingForModel','running','pausing','cancelling','pause_requested','cancel_requested') LIMIT 1", params: [.text(projectID)])
        guard active.isEmpty else { throw DatabaseError.invalidMutation("project.activeJob") }
        for (table, filter) in ProjectArchive.owned.reversed() where includeProject || table != "projects" {
            let sql = "DELETE FROM \(table) WHERE \(filter)"
            try execute(sql, params: ProjectArchive.bindings(sql, projectID: projectID))
        }
    }

    public func deleteProject(projectID: String, expectedRevision: Int) throws {
        try inTransaction {
            let rows = try query("SELECT revision FROM projects WHERE id=?", params: [.text(projectID)])
            guard case .int(let revision) = rows.first?.first else { throw DatabaseError.scopeMismatch }
            guard revision == expectedRevision else { throw DatabaseError.casConflict(entity: "project:\(projectID)", expected: expectedRevision) }
            try execute("PRAGMA defer_foreign_keys=ON")
            try removeOwnedProjectRows(projectID: projectID, includeProject: true)
            guard try query("PRAGMA foreign_key_check").isEmpty else { throw DatabaseError.integrityCheckFailed("Delete left invalid references") }
        }
    }

    public func installProjectArchive(_ archive: ProjectArchive, projectID: String, replacing: Bool, expectedRevision: Int? = nil) throws -> Int {
        try inTransaction {
            guard let project = archive.tables["projects"]?.first, archive.tables["projects"]?.count == 1, project["id"] == .text(projectID) else { throw DatabaseError.scopeMismatch }
            let existing = try query("SELECT revision FROM projects WHERE id=?", params: [.text(projectID)])
            let next: Int
            if let value = existing.first?.first, case .int(let revision) = value {
                guard replacing else { throw DatabaseError.invalidMutation("project.alreadyExists") }
                if let expectedRevision, revision != expectedRevision { throw DatabaseError.casConflict(entity: "project:\(projectID)", expected: expectedRevision) }
                next = Int(revision) + 1
            } else { next = replacing ? 1 : 0 }
            try execute("PRAGMA defer_foreign_keys=ON")
            if !existing.isEmpty { try removeOwnedProjectRows(projectID: projectID, includeProject: false) }
            for (table, _) in ProjectArchive.globals + ProjectArchive.owned {
                let schema = try query("PRAGMA table_info(\(table))")
                let columns = schema.compactMap { row -> String? in if case .text(let s) = row[1] { return s }; return nil }
                let primary = schema.filter { if case .int(let p) = $0[5] { return p > 0 }; return false }.compactMap { row -> String? in if case .text(let s) = row[1] { return s }; return nil }
                let isGlobal = ProjectArchive.globals.contains { $0.0 == table }
                for sourceRow in archive.tables[table] ?? [] {
                    guard Set(sourceRow.keys) == Set(columns) else { throw DatabaseError.integrityCheckFailed("Archive columns mismatch") }
                    var row = sourceRow
                    // Strip legacy transport credentials on copy. Restore preserves immutable history.
                    if !replacing, (table == "jobs" || table == "render_versions"),
                       case .text(let raw) = row["document"], raw.contains("launchToken") {
                        let field = table == "jobs" ? "result" : "renderResult"
                        if var doc = try JSONValue.decode(Data(raw.utf8)).object,
                           var result = doc[field]?.object, result.removeValue(forKey: "launchToken") != nil {
                            doc[field] = .object(result)
                            row["document"] = .text(try CanonicalJSON.serialize(JSONValue.object(doc).foundation))
                        }
                    }
                    if isGlobal {
                        let predicate = primary.map { "\($0)=?" }.joined(separator: " AND ")
                        let found = try query("SELECT * FROM \(table) WHERE \(predicate)", params: primary.map { row[$0]! })
                        if let old = found.first {
                            let identity = table == "artifacts" ? ["sha256", "relative_path"] : table == "plugin_profiles" ? ["profile_hash", "fingerprint", "environment_hash"] : table == "model_versions" ? ["sha256"] : []
                            for key in identity { guard let index = columns.firstIndex(of: key), old[index] == row[key] else { throw DatabaseError.integrityCheckFailed("Archive immutable pin mismatch") } }
                            continue
                        }
                        if table == "artifacts" { row["state"] = .text("missing") }
                        if table == "plugin_installations" { row["availability"] = .text("missing"); row["support"] = .text("unverified") }
                        if table == "model_versions" { row["state"] = .text("notInstalled") }
                    }
                    if table == "projects" {
                        row["revision"] = .int(Int64(next))
                        if case .text(let document) = row["document"], var object = try JSONSerialization.jsonObject(with: Data(document.utf8)) as? [String: Any] {
                            object["revision"] = next; object["renderStale"] = true
                            row["document"] = .text(try CanonicalJSON.serialize(object))
                        }
                        if !existing.isEmpty {
                            let fields = columns.filter { $0 != "id" }
                            try execute("UPDATE projects SET \(fields.map { "\($0)=?" }.joined(separator: ",")) WHERE id=?", params: fields.map { row[$0]! } + [.text(projectID)])
                            continue
                        }
                    }
                    let marks = Array(repeating: "?", count: columns.count).joined(separator: ",")
                    try execute("INSERT INTO \(table)(\(columns.joined(separator: ","))) VALUES(\(marks))", params: columns.map { row[$0]! })
                }
            }
            guard try query("PRAGMA foreign_key_check").isEmpty else { throw DatabaseError.integrityCheckFailed("Archive foreign keys invalid") }
            return next
        }
    }
}
