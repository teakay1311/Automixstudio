import Foundation

struct DraftRowChange: Sendable {
    let table: String
    let id: String
    let before: [String: SQLiteValue]?
    let after: [String: SQLiteValue]?
}

struct DraftHistoryEntry: Sendable {
    let command: String
    let changes: [DraftRowChange]
}

extension DatabaseStore {
    static let editableTables = ProjectArchive.owned.filter { ["projects", "tracks", "buses", "effects", "plugin_project_extensions", "plugin_effect_pins", "routing_edges", "automation"].contains($0.0) }
    static let operationalProjectKeys: Set<String> = ["revision", "updatedAt", "renderStale", "currentVersionId", "activeVersionId", "consentGrants"]

    private static func primaryKeyColumn(for table: String) -> String {
        switch table {
        case "plugin_effect_pins": return "effect_id"
        case "plugin_project_extensions": return "project_id"
        default: return "id"
        }
    }

    func isUndoable(_ command: String) -> Bool {
        command.hasPrefix("track.") || command.hasPrefix("effect.") || [
            "routing.edit", "automation.edit", "intent.apply", "preset.apply", "project.rename", "version.restore",
            "plugin.addEffect", "plugin.removeEffect", "plugin.replaceEffect", "plugin.reorderEffect",
            "plugin.setEffectMode", "plugin.setParams", "plugin.setLocks", "plugin.relink", "plugin.setProjectPolicy", "plugin.editorClose",
        ].contains(command)
    }

    func captureDraft(projectID: String) throws -> [String: [String: [String: SQLiteValue]]] {
        var result: [String: [String: [String: SQLiteValue]]] = [:]
        for (table, predicate) in Self.editableTables {
            let columns = try query("PRAGMA table_info(\(table))").map { row -> String in
                guard case .text(let name) = row[1] else { throw DatabaseError.integrityCheckFailed("history.schema") }; return name
            }
            var records: [String: [String: SQLiteValue]] = [:]
            let pk = Self.primaryKeyColumn(for: table)
            for values in try query("SELECT * FROM \(table) WHERE \(predicate) ORDER BY rowid", params: ProjectArchive.bindings(predicate, projectID: projectID)) {
                var row = Dictionary(uniqueKeysWithValues: zip(columns, values))
                guard case .text(let id) = row[pk] else { throw DatabaseError.integrityCheckFailed("history.id") }
                if table == "projects" { row.removeValue(forKey: "revision"); row.removeValue(forKey: "updated_at") }
                if case .text(let raw) = row["document"], var doc = try JSONValue.decode(Data(raw.utf8)).object {
                    if table == "projects" {
                        for key in Self.operationalProjectKeys { doc.removeValue(forKey:key) }
                        if var intent=doc["intent"]?.object { intent["permissions"] = .array([]);doc["intent"] = .object(intent) }
                    }
                    row["document"] = .text(try CanonicalJSON.serialize(JSONValue.object(doc).foundation))
                }
                records[id] = row
            }
            result[table] = records
        }
        return result
    }

    func recordDraftHistory(command: String, projectID: String,
                            before: [String: [String: [String: SQLiteValue]]], after: [String: [String: [String: SQLiteValue]]]) {
        var changes: [DraftRowChange] = []
        for (table, _) in Self.editableTables {
            for id in Set((before[table] ?? [:]).keys).union((after[table] ?? [:]).keys).sorted() {
                let previous = before[table]?[id], next = after[table]?[id]
                if previous != next { changes.append(DraftRowChange(table: table, id: id, before: previous, after: next)) }
            }
        }
        guard !changes.isEmpty else { return }
        draftUndo[projectID, default: []].append(DraftHistoryEntry(command: command, changes: changes))
        // Undo is session metadata; keep its memory bounded without storing audio/artifacts.
        if draftUndo[projectID]!.count > 100 { draftUndo[projectID]!.removeFirst() }
        draftRedo[projectID] = []
    }

    public func draftHistory(projectID: String) -> (undo: [String], redo: [String]) {
        ((draftUndo[projectID] ?? []).map(\.command), (draftRedo[projectID] ?? []).map(\.command))
    }

    public func moveDraftHistory(projectID: String, expectedRevision: Int, redo: Bool) throws -> IPCResponseEnvelope {
        guard let entry = (redo ? draftRedo[projectID] : draftUndo[projectID])?.last else { throw DatabaseError.invalidMutation(redo ? "history.nothingToRedo" : "history.nothingToUndo") }
        let result = try inTransaction {
            try execute("PRAGMA defer_foreign_keys=ON")
            let changes = redo ? entry.changes : Array(entry.changes.reversed())
            var statements: [(String, [SQLiteValue])] = []
            for change in changes {
                let expected = redo ? change.before : change.after
                let desired = redo ? change.after : change.before
                let predicate = Self.editableTables.first { $0.0 == change.table }!.1
                let columns = try query("PRAGMA table_info(\(change.table))").map { row -> String in
                    guard case .text(let name) = row[1] else { throw DatabaseError.integrityCheckFailed("history.schema") }; return name
                }
                let pk = Self.primaryKeyColumn(for: change.table)
                let values = try query("SELECT * FROM \(change.table) WHERE \(pk)=? AND \(predicate)", params: [.text(change.id)] + ProjectArchive.bindings(predicate, projectID: projectID))
                let current = values.first.map { Dictionary(uniqueKeysWithValues: zip(columns, $0)) }
                guard (expected == nil) == (current == nil) else { throw DatabaseError.invalidMutation("history.changedSinceEdit") }
                if let expected, let desired, var current {
                    var changedColumns: [String] = []
                    for column in Set(expected.keys).union(desired.keys).sorted() where expected[column] != desired[column] {
                        if column == "document", case .text(let expectedJSON) = expected[column], case .text(let desiredJSON) = desired[column], case .text(let currentJSON) = current[column] {
                            guard let old = try JSONValue.decode(Data(expectedJSON.utf8)).object,
                                  let new = try JSONValue.decode(Data(desiredJSON.utf8)).object,
                                  var live = try JSONValue.decode(Data(currentJSON.utf8)).object else { throw DatabaseError.invalidMutation("history.invalidDocument") }
                            if change.table == "effects" {
                                for lock in ["locked", "locks", "paramLocks"] {
                                    guard live[lock] == old[lock] else { throw DatabaseError.invalidMutation("history.lockChanged") }
                                }
                                let livePin = live["pluginPin"]?.object
                                let oldPin = old["pluginPin"]?.object
                                if livePin?["locked"] != oldPin?["locked"] || livePin?["nativeParamLocks"] != oldPin?["nativeParamLocks"] {
                                    throw DatabaseError.invalidMutation("history.lockChanged")
                                }
                            } else if change.table == "plugin_effect_pins" {
                                if live["locked"] != old["locked"] || live["nativeParamLocks"] != old["nativeParamLocks"] {
                                    throw DatabaseError.invalidMutation("history.lockChanged")
                                }
                            }
                            for key in Set(old.keys).union(new.keys) where old[key] != new[key] {
                                guard live[key] == old[key] else { throw DatabaseError.invalidMutation("history.changedSinceEdit") }
                                live[key] = new[key]
                            }
                            current[column] = .text(try CanonicalJSON.serialize(JSONValue.object(live).foundation))
                        } else {
                            guard current[column] == expected[column], let value = desired[column] else { throw DatabaseError.invalidMutation("history.changedSinceEdit") }
                            current[column] = value
                        }
                        changedColumns.append(column)
                    }
                    if !changedColumns.isEmpty {
                        statements.append(("UPDATE \(change.table) SET \(changedColumns.map { "\($0)=?" }.joined(separator: ",")) WHERE \(pk)=?", changedColumns.map { current[$0]! } + [.text(change.id)]))
                    }
                } else if let expected, let current {
                    let matches = expected.allSatisfy { col, expVal in
                        if col == "document", case .text(let expStr) = expVal, case .text(let curStr) = current[col] {
                            if expStr == curStr { return true }
                            if let curObj = try? JSONValue.decode(Data(curStr.utf8)),
                               let canon = try? CanonicalJSON.serialize(curObj.foundation) {
                                return canon == expStr
                            }
                        }
                        return current[col] == expVal
                    }
                    guard matches else { throw DatabaseError.invalidMutation("history.changedSinceEdit") }
                    statements.append(("DELETE FROM \(change.table) WHERE \(pk)=?", [.text(change.id)]))
                } else if let desired {
                    let keys = desired.keys.sorted()
                    statements.append(("INSERT INTO \(change.table)(\(keys.joined(separator: ","))) VALUES(\(keys.map { _ in "?" }.joined(separator: ",")))", keys.map { desired[$0]! }))
                }
            }
            let next = try mutateProject(projectID: projectID, expectedRevision: expectedRevision, statements: statements)
            let archive=try projectArchive(projectID:projectID)
            try RoutingGraph.validate(archive:archive)
            guard try query("PRAGMA foreign_key_check").isEmpty else { throw DatabaseError.integrityCheckFailed("history.references") }
            return IPCResponseEnvelope.success(requestId: UUID().uuidString, result: ["revision": String(next), "command": entry.command, "graphJson": try archive.json()])
        }
        if redo {
            draftRedo[projectID]!.removeLast(); draftUndo[projectID, default: []].append(entry)
        } else {
            draftUndo[projectID]!.removeLast(); draftRedo[projectID, default: []].append(entry)
        }
        return result
    }
}
