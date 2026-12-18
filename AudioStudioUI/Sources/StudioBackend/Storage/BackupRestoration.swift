import Foundation

extension DatabaseStore {
    /// Restores the editable graph while retaining the live project's source and historical closure.
    func restoreBackupArchive(_ backup: ProjectArchive, request: IPCRequestEnvelope) throws -> IPCResponseEnvelope {
        guard let pid = request.projectId, let revision = request.expectedRevision else { throw DatabaseError.invalidMutation("backup.revisionRequired") }
        return try requestTransaction(request) { store in
            var restored = backup
            let existing = try store.query("SELECT revision FROM projects WHERE id=?", params: [.text(pid)])
            if existing.isEmpty {
                guard revision == 0 else { throw DatabaseError.casConflict(entity: "project:\(pid)", expected: revision) }
            } else {
                guard existing.first?.first == .int(Int64(revision)) else { throw DatabaseError.casConflict(entity: "project:\(pid)", expected: revision) }
                let live = try store.projectArchive(projectID: pid)
                let history = Set(["assets", "snapshots", "jobs", "job_events", "job_models", "checkpoints", "render_versions", "qc_reports", "version_artifacts", "exports", "plugin_snapshot_pins", "plugin_saved_pins"])
                let mutable = Set(["assets", "jobs", "checkpoints"] + ProjectArchive.globals.map(\.0))
                for (table, _) in ProjectArchive.globals + ProjectArchive.owned where history.contains(table) || ProjectArchive.globals.contains(where: { $0.0 == table }) {
                    let schema = try store.query("PRAGMA table_info(\(table))")
                    let primary = schema.filter { if case .int(let n) = $0[5] { return n > 0 }; return false }.compactMap { row -> String? in
                        if case .text(let name) = row[1] { return name }; return nil
                    }
                    guard !primary.isEmpty else { throw DatabaseError.integrityCheckFailed("backup.primaryKey") }
                    func key(_ row: [String: SQLiteValue]) throws -> String {
                        try CanonicalJSON.serializeEncodable(primary.map { row[$0] ?? .null })
                    }
                    var merged: [String: [String: SQLiteValue]] = [:]
                    for row in backup.tables[table] ?? [] { merged[try key(row)] = row }
                    for row in live.tables[table] ?? [] {
                        let id = try key(row)
                        if let old = merged[id], old != row {
                            guard mutable.contains(table) else { throw DatabaseError.integrityCheckFailed("backup.immutableConflict:\(table)") }
                            let identity = table == "assets" ? ["sha256"] : table == "artifacts" ? ["sha256", "relative_path"] : table == "plugin_profiles" ? ["profile_hash", "fingerprint", "environment_hash"] : table == "model_versions" ? ["sha256"] : []
                            guard identity.allSatisfy({ old[$0] == row[$0] }) else { throw DatabaseError.integrityCheckFailed("backup.immutablePinConflict:\(table)") }
                        }
                        merged[id] = row
                    }
                    restored.tables[table] = merged.keys.sorted().map { merged[$0]! }
                }
            }
            // A historical consent or a queued job must never silently authorize new work.
            if var root = restored.tables["projects"]?.first, case .text(let raw) = root["document"],
               var document = try JSONValue.decode(Data(raw.utf8)).object {
                document.removeValue(forKey: "consentGrants")
                if var intent = document["intent"]?.object { intent["permissions"] = .array([]); document["intent"] = .object(intent) }
                root["document"] = .text(try CanonicalJSON.serialize(JSONValue.object(document).foundation))
                restored.tables["projects"] = [root]
            }
            restored.tables["jobs"] = try (restored.tables["jobs"] ?? []).map { original in
                var row = original
                if case .text(let state) = row["state"], ["queued", "preflight", "waitingForConsent", "waitingForModel", "running", "pausing", "cancelling", "pause_requested", "cancel_requested"].contains(state) {
                    row["state"] = .text("paused")
                    if case .text(let raw) = row["document"], var document = try JSONValue.decode(Data(raw.utf8)).object {
                        document["recoveryHold"] = .bool(true); document["resumeRequested"] = .bool(false); document.removeValue(forKey: "ownerPID")
                        row["document"] = .text(try CanonicalJSON.serialize(JSONValue.object(document).foundation))
                    }
                }
                return row
            }
            let next = try store.installProjectArchive(restored, projectID: pid, replacing: true, expectedRevision: revision)
            let archive = try store.projectArchive(projectID: pid)
            try RoutingGraph.validate(archive: archive)
            return ["projectId": pid, "revision": String(next), "graphJson": try archive.json()]
        }
    }
}
