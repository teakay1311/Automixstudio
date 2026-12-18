import Foundation

extension DatabaseStore {
    /// Confirmation identifies the immutable recipe and the draft revision being replaced.
    public func versionRestoreConfirmationHash(versionID: String, projectID: String, expectedRevision: Int) throws -> String {
        let record = try scopedVersion(versionID: versionID, projectID: projectID)
        return try CanonicalJSON.sha256Hex(of: ["projectId": projectID, "versionId": versionID,
            "revision": expectedRevision, "snapshotHash": record.hash, "document": record.document])
    }

    public func scopedVersion(versionID: String, projectID: String) throws -> (hash: String, document: String) {
        let rows = try query("SELECT project_id,snapshot_hash,document FROM render_versions WHERE id=?", params: [.text(versionID)])
        guard let row = rows.first, case .text(let owner) = row[0], case .text(let hash) = row[1], case .text(let document) = row[2] else {
            throw DatabaseError.invalidMutation("version.notFound")
        }
        guard owner == projectID else { throw DatabaseError.scopeMismatch }
        return (hash, document)
    }

    public func restoreVersion(_ request: IPCRequestEnvelope, confirmedHash: String) throws -> IPCResponseEnvelope {
        guard let pid = request.projectId, let revision = request.expectedRevision, let versionID = request.payload["versionId"] else {
            throw DatabaseError.invalidMutation("version.projectAndRevisionRequired")
        }
        return try requestTransaction(request) { store in
            guard confirmedHash == (try store.versionRestoreConfirmationHash(versionID: versionID, projectID: pid, expectedRevision: revision)) else {
                throw DatabaseError.invalidMutation("version.confirmationStale")
            }
            let record = try store.scopedVersion(versionID: versionID, projectID: pid)
            let version = try JSONValue.decode(Data(record.document.utf8))["version"]
            guard version?["id"] == .string(versionID), version?["projectId"] == .string(pid), version?["snapshotHash"] == .string(record.hash) else {
                throw DatabaseError.integrityCheckFailed("version.identityMismatch")
            }
            let rows = try store.query("SELECT project_id,document FROM snapshots WHERE hash=?", params: [.text(record.hash)])
            guard let row = rows.first, row[0] == .text(pid), case .text(let raw) = row[1],
                  var snapshot = try JSONValue.decode(Data(raw.utf8)).object else { throw DatabaseError.integrityCheckFailed("version.snapshotMissing") }
            // Minimal historical snapshots cannot safely reconstruct a complete graph.
            let schemaVersion = snapshot["schemaVersion"]?.integer ?? 0
            guard (schemaVersion == 1 || schemaVersion == 2), snapshot["project"]?["id"] == .string(pid), snapshot["snapshotHash"] == .string(record.hash) else {
                throw DatabaseError.invalidMutation("version.completeSnapshotRequired")
            }
            let schema = try JSONValue.decode(Data(contentsOf: store.repoRoot.appendingPathComponent("contracts/domain.schema.json")))
            let schemaRef = schemaVersion == 2 ? "#/$defs/snapshotV2" : "#/$defs/snapshotV1"
            try JSONSchemaValidator(root: schema).validate(.object(snapshot), schema: .object(["$ref": .string(schemaRef)]))
            snapshot.removeValue(forKey: "snapshotHash")
            guard try CanonicalJSON.sha256Hex(of: JSONValue.object(snapshot).foundation) == record.hash else {
                throw DatabaseError.integrityCheckFailed("version.snapshotHashMismatch")
            }
            let archive = try store.projectArchive(projectID: pid)
            guard archive.tables["projects"]?.first?["revision"] == .int(Int64(revision)) else { throw DatabaseError.casConflict(entity: "project:\(pid)", expected: revision) }
            // Verify all pinned model versions and external plugin dependencies are still present & valid on disk/DB.
            let snapshotModelPins = snapshot["modelPins"]?.array ?? []
            for mpin in snapshotModelPins {
                guard let mid = mpin["modelId"]?.string,
                      let mver = mpin["version"]?.string,
                      let msha = mpin["sha256"]?.string else {
                    throw DatabaseError.invalidMutation("version.pinnedDependencyRestoreRequired")
                }
                let mrows = try store.query(
                    "SELECT 1 FROM model_versions WHERE model_id=? AND version=? AND sha256=? AND lower(state) IN ('verified','ready') LIMIT 1",
                    params: [.text(mid), .text(mver), .text(msha)]
                )
                guard !mrows.isEmpty else {
                    throw DatabaseError.invalidMutation("version.pinnedDependencyRestoreRequired")
                }
            }
            for eff in snapshot["effects"]?.array ?? [] where eff["type"]?.string == "external_plugin" {
                guard let pin = eff["pluginPin"],
                      let iid = pin["installationId"]?.string else {
                    throw DatabaseError.invalidMutation("version.pinnedDependencyRestoreRequired")
                }
                let expectedFP = pin["fingerprint"]?.string
                let irows = try store.query(
                    "SELECT fingerprint, support FROM plugin_installations WHERE installation_id=? AND availability='present' AND quarantined=0 LIMIT 1",
                    params: [.text(iid)]
                )
                guard let irow = irows.first, irow.count == 2,
                      case .text(let currentFP) = irow[0],
                      case .text(let currentSupport) = irow[1] else {
                    throw DatabaseError.invalidMutation("version.pinnedDependencyRestoreRequired")
                }
                if let expectedFP, !expectedFP.isEmpty, currentFP != expectedFP {
                    throw DatabaseError.invalidMutation("version.pinnedDependencyRestoreRequired")
                }
                if eff["mode"]?.string == "auto" {
                    guard currentSupport == "auto" else {
                        throw DatabaseError.invalidMutation("version.pinnedDependencyRestoreRequired")
                    }
                    let activeRows = try store.query(
                        "SELECT 1 FROM plugin_active_profiles WHERE installation_id=? LIMIT 1",
                        params: [.text(iid)]
                    )
                    guard !activeRows.isEmpty else {
                        throw DatabaseError.invalidMutation("version.pinnedDependencyRestoreRequired")
                    }
                }
                if let profId = pin["profileId"]?.string {
                    let prows = try store.query(
                        "SELECT 1 FROM plugin_profiles WHERE profile_id=? AND installation_id=? LIMIT 1",
                        params: [.text(profId), .text(iid)]
                    )
                    guard !prows.isEmpty else {
                        throw DatabaseError.invalidMutation("version.pinnedDependencyRestoreRequired")
                    }
                }
                if let artId = pin["stateArtifactId"]?.string {
                    let arows = try store.query(
                        "SELECT 1 FROM artifacts WHERE id=? AND state='ready' LIMIT 1",
                        params: [.text(artId)]
                    )
                    guard !arows.isEmpty else {
                        throw DatabaseError.invalidMutation("version.pinnedDependencyRestoreRequired")
                    }
                }
            }
            // Resolve current owned assets, never paths supplied by a historical recipe.
            // The original canonical hash was validated above. Only filter the
            // file checks, never rewrite a historical snapshot or its assets.
            let frozenAssets = snapshot["assets"]!.array!
            let available = Set(frozenAssets.compactMap { $0["id"]?.string })
            guard available.count == frozenAssets.count,
                  frozenAssets.allSatisfy({ $0["projectId"] == .string(pid) }) else { throw DatabaseError.scopeMismatch }
            let required = try ProjectSnapshot.requiredAssetIDs(in: snapshot.mapValues(\.foundation), available: available)
            for asset in frozenAssets where required.contains(asset["id"]?.string ?? "") {
                guard let aid = asset["id"]?.string, let expected = asset["sha256"]?.string,
                      let current = archive.tables["assets"]?.first(where: { $0["id"] == .text(aid) }), current["sha256"] == .text(expected),
                      case .text(let document) = current["document"] else { throw DatabaseError.invalidMutation("version.sourceChangedOrMissing") }
                let doc = try JSONValue.decode(Data(document.utf8))
                let path: String?
                if let stored = doc["path"]?.string { path = stored }
                else if case .text(let token) = current["locator_token"], token.hasPrefix("/") { path = token }
                else { path = nil }
                guard let path, FileManager.default.fileExists(atPath: path),
                      try CanonicalJSON.sha256Hex(fileAt: URL(fileURLWithPath: path)) == expected else { throw DatabaseError.invalidMutation("version.sourceChangedOrMissing") }
            }
            let tracks = snapshot["tracks"]!.array!, buses = snapshot["buses"]!.array!, effects = snapshot["effects"]!.array!
            let trackIDs = Set(tracks.compactMap { $0["id"]?.string }), busIDs = Set(buses.compactMap { $0["id"]?.string })
            guard trackIDs.count == tracks.count, busIDs.count == buses.count, trackIDs.isDisjoint(with: busIDs) else { throw DatabaseError.invalidMutation("version.duplicateTarget") }
            var statements: [(String, [SQLiteValue])] = []
            // Deferred FK checks allow a single atomic graph replacement, including bus parents.
            try store.execute("PRAGMA defer_foreign_keys=ON")
            // V1 never serialized plugin policy. Preserve the live row exactly,
            // including the absence of a row; V2 only replaces its policy.
            for (table, predicate) in Self.editableTables.reversed() where table != "projects" && table != "plugin_project_extensions" {
                statements.append(("DELETE FROM \(table) WHERE \(predicate)", ProjectArchive.bindings(predicate, projectID: pid)))
            }
            func json(_ value: JSONValue) throws -> SQLiteValue { .text(try CanonicalJSON.serialize(value.foundation)) }
            for bus in buses {
                guard bus["projectId"] == .string(pid), let id = bus["id"]?.string else { throw DatabaseError.scopeMismatch }
                statements.append(("INSERT INTO buses(id,project_id,parent_id,document) VALUES(?,?,?,?)", [.text(id), .text(pid), bus["parentBusId"]?.string.map(SQLiteValue.text) ?? .null, try json(bus)]))
            }
            for track in tracks {
                let id = track["id"]!.string!, aid = track["assetId"]!.string!, bus = track["groupBusId"]!.string!
                guard busIDs.contains(bus) else { throw DatabaseError.scopeMismatch }
                var doc: [String: JSONValue] = [:]
                if let old = archive.tables["tracks"]?.first(where: { $0["id"] == .text(id) && $0["asset_id"] == .text(aid) }), case .text(let raw) = old["document"] {
                    doc = try JSONValue.decode(Data(raw.utf8)).object ?? [:]
                }
                doc.merge(track.object!) { _, new in new }
                doc["muted"] = track["renderMute"]; doc["busId"] = .string(bus); doc.removeValue(forKey: "offsetMs")
                guard let asset = archive.tables["assets"]?.first(where: { $0["id"] == .text(aid) }), case .text(let raw) = asset["document"] else { throw DatabaseError.scopeMismatch }
                let assetDoc = try JSONValue.decode(Data(raw.utf8))
                if let path = assetDoc["path"] { doc["path"] = path }
                else if case .text(let token) = asset["locator_token"], token.hasPrefix("/") { doc["path"] = .string(token) }
                else { doc.removeValue(forKey: "path") }
                statements.append(("INSERT INTO tracks(id,project_id,asset_id,bus_id,document) VALUES(?,?,?,?,?)", [.text(id), .text(pid), .text(aid), .text(bus), try json(.object(doc))]))
            }
            for effect in effects {
                let id = effect["id"]!.string!, target = effect["targetId"]!.string!
                guard trackIDs.contains(target) || busIDs.contains(target) else { throw DatabaseError.scopeMismatch }
                if effect["type"]?.string == "external_plugin" {
                    var doc = try ExternalPluginEffectState.read(effect)
                    doc["id"] = .string(id); doc["targetId"] = .string(target)
                    statements.append(("INSERT INTO effects(id,project_id,target_track_id,target_bus_id,document) VALUES(?,?,?,?,?)", [.text(id), .text(pid), trackIDs.contains(target) ? .text(target) : .null, busIDs.contains(target) ? .text(target) : .null, try json(.object(doc))]))
                    if let pin = doc["pluginPin"], let iid = pin["installationId"]?.string {
                        let profId = pin["profileId"]?.string.map(SQLiteValue.text) ?? .null
                        let stateArtId = pin["stateArtifactId"]?.string.map(SQLiteValue.text) ?? .null
                        statements.append(("INSERT INTO plugin_effect_pins(effect_id,installation_id,profile_id,state_artifact_id,document) VALUES(?,?,?,?,?)", [.text(id), .text(iid), profId, stateArtId, try json(pin)]))
                    }
                } else {
                    var doc = try NativeEffectState.read(effect, repoRoot: store.repoRoot)
                    doc["id"] = .string(id); doc["targetId"] = .string(target)
                    statements.append(("INSERT INTO effects(id,project_id,target_track_id,target_bus_id,document) VALUES(?,?,?,?,?)", [.text(id), .text(pid), trackIDs.contains(target) ? .text(target) : .null, busIDs.contains(target) ? .text(target) : .null, try json(.object(doc))]))
                }
            }
            for edge in snapshot["edges"]!.array! {
                statements.append(("INSERT INTO routing_edges(id,project_id,document) VALUES(?,?,?)", [.text(edge["id"]!.string!), .text(pid), try json(edge)]))
            }
            for lane in snapshot["automation"]!.array! {
                statements.append(("INSERT INTO automation(id,effect_id,document) VALUES(?,?,?)", [.text(lane["id"]!.string!), .text(lane["effectId"]!.string!), try json(lane)]))
            }
            var intent = snapshot["intent"]!.object!; intent["permissions"] = .array([])
            try ProjectIntent.validate(.object(intent), repoRoot: store.repoRoot)
            if schemaVersion == 2 {
                guard let restoredPolicy = snapshot["pluginPolicy"]?.string,
                      ["inherit", "auto", "hybrid", "manual"].contains(restoredPolicy) else {
                    throw DatabaseError.invalidMutation("version.invalidPluginPolicy")
                }
                statements.append(("INSERT INTO plugin_project_extensions(project_id, policy, document) VALUES(?, ?, '{}') ON CONFLICT(project_id) DO UPDATE SET policy=excluded.policy", [.text(pid), .text(restoredPolicy)]))
            }
            statements.append(("UPDATE projects SET sample_rate=?,document=json_set(json_remove(document,'$.consentGrants'),'$.sampleRate',?,'$.intent',json(?),'$.intentGoals',json(?)) WHERE id=?", [.int(snapshot["project"]!["sampleRate"]!.integer!), .int(snapshot["project"]!["sampleRate"]!.integer!), try json(.object(intent)), try json(intent["goals"]!), .text(pid)]))
            let next = try store.mutateProject(projectID: pid, expectedRevision: revision, statements: statements)
            guard try store.query("PRAGMA foreign_key_check").isEmpty else { throw DatabaseError.integrityCheckFailed("version.references") }
            let restored = try store.projectArchive(projectID: pid)
            let dbPolicy: String = {
                if let prow = restored.tables["plugin_project_extensions"]?.first,
                   case .text(let pol) = prow["policy"] {
                    return pol
                }
                return "inherit"
            }()
            let restoredPluginCtx: SnapshotPluginContext? = schemaVersion == 2 ? SnapshotPluginContext(
                pluginPolicy: dbPolicy,
                effectivePluginAutoEnabled: snapshot["effectivePluginAutoEnabled"]?.bool ?? false,
                pluginSettingsRevision: Int(snapshot["pluginSettingsRevision"]?.integer ?? 0),
                activeProfileIDs: try store.snapshotPluginContextAndModels(projectID: pid).pluginContext.activeProfileIDs
            ) : nil
            let artifactsRoot = store.artifactsRootURL()
            // Reuse the render preflight's ownership, automation, parameter and DAG checks.
            let rebuilt = try ProjectSnapshot.build(
                archive: restored,
                intentJSON: nil,
                pluginContext: restoredPluginCtx,
                verifiedModelPins: snapshotModelPins,
                artifactsRoot: artifactsRoot,
                repoRoot: store.repoRoot
            )
            let recipe = try JSONValue.decode(Data(rebuilt.json.utf8))
            for key in ["tracks", "buses", "effects", "edges", "automation"] {
                guard recipe[key] == snapshot[key] else { throw DatabaseError.integrityCheckFailed("version.recipeMismatch.\(key)") }
            }
            return ["versionId": versionID, "snapshotHash": record.hash, "revision": String(next), "renderStale": "true", "intentJson": try CanonicalJSON.serialize(JSONValue.object(intent).foundation), "graphJson": try restored.json()]
        }
    }
}
