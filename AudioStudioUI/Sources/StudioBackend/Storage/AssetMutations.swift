import Foundation

extension DatabaseStore {
    public func assetRemovalConfirmationHash(projectID: String, trackID: String, expectedRevision: Int) throws -> String {
        let track = try query("SELECT t.document,t.asset_id,t.bus_id,a.sha256 FROM tracks t JOIN assets a ON a.id=t.asset_id WHERE t.id=? AND t.project_id=? AND a.project_id=?", params: [.text(trackID), .text(projectID), .text(projectID)])
        guard !track.isEmpty else { throw DatabaseError.scopeMismatch }
        let effects = try query("SELECT id,document FROM effects WHERE target_track_id=? AND project_id=? ORDER BY id", params: [.text(trackID), .text(projectID)])
        return try CanonicalJSON.sha256Hex(of: ["projectId": projectID, "trackId": trackID, "revision": expectedRevision,
            "track": CanonicalJSON.serializeEncodable(track), "effects": CanonicalJSON.serializeEncodable(effects)])
    }

    func mutateAsset(_ request: IPCRequestEnvelope, confirmedHash: String? = nil) throws -> IPCResponseEnvelope {
        guard let pid = request.projectId, let revision = request.expectedRevision else { throw DatabaseError.invalidMutation("asset.projectAndRevisionRequired") }
        return try requestTransaction(request) { store in
            if request.command == "asset.duplicate" {
                guard let assetID = request.payload["assetId"] else { throw DatabaseError.invalidMutation("asset.idRequired") }
                let rows = try store.query("SELECT sha256,locator_token,document FROM assets WHERE id=? AND project_id=?", params: [.text(assetID), .text(pid)])
                guard let row = rows.first else { throw DatabaseError.scopeMismatch }
                let id = UUID().uuidString
                let next = try store.mutateProject(projectID: pid, expectedRevision: revision, statements: [
                    ("INSERT INTO assets(id,project_id,sha256,locator_token,document) VALUES(?,?,?,?,?)", [.text(id), .text(pid)] + row)])
                return ["assetId": id, "revision": String(next)]
            }
            guard request.command == "asset.remove", let trackID = request.payload["trackId"] else { throw DatabaseError.invalidMutation("asset.trackRequired") }
            guard confirmedHash == (try store.assetRemovalConfirmationHash(projectID: pid, trackID: trackID, expectedRevision: revision)) else { throw DatabaseError.invalidMutation("asset.confirmationStale") }
            let filter = "SELECT id FROM effects WHERE project_id=? AND target_track_id=?"
            let bindings: [SQLiteValue] = [.text(pid), .text(trackID)]
            var statements: [(String, [SQLiteValue])] = [
                ("DELETE FROM automation WHERE effect_id IN (\(filter))", bindings),
                ("DELETE FROM plugin_effect_pins WHERE effect_id IN (\(filter))", bindings),
                ("DELETE FROM effects WHERE project_id=? AND target_track_id=?", bindings)]
            for row in try store.query("SELECT id,document FROM routing_edges WHERE project_id=?", params: [.text(pid)]) {
                guard case .text(let id) = row[0], case .text(let raw) = row[1] else { throw DatabaseError.integrityCheckFailed("asset.routing") }
                let edge = try JSONValue.decode(Data(raw.utf8))
                if [edge["sourceId"], edge["src"], edge["destId"], edge["dst"]].contains(.string(trackID)) {
                    statements.append(("DELETE FROM routing_edges WHERE id=? AND project_id=?", [.text(id), .text(pid)]))
                }
            }
            statements.append(("DELETE FROM tracks WHERE id=? AND project_id=?", [.text(trackID), .text(pid)]))
            let next = try store.mutateProject(projectID: pid, expectedRevision: revision, statements: statements)
            guard try store.query("PRAGMA foreign_key_check").isEmpty else { throw DatabaseError.integrityCheckFailed("asset.references") }
            let archive = try store.projectArchive(projectID: pid)
            try RoutingGraph.validate(archive: archive)
            for row in archive.tables["effects"] ?? [] {
                guard case .text(let raw)=row["document"] else { continue }
                let document=try JSONValue.decode(Data(raw.utf8))
                let type=document["type"]?.string ?? document["effectType"]?.string ?? document["effectId"]?.string ?? ""
                if ["offset_phase","parallel_compression"].contains(type),document["mode"] != .string("off"),
                   try NativeEffectState.read(document,repoRoot:store.repoRoot)["params"]?[type+".source"] == .string(trackID) {
                    throw DatabaseError.invalidMutation("effect.sourceInUse")
                }
            }
            // Sources/assets and immutable snapshot/version pins remain available for history/relink.
            return ["removed": trackID, "revision": String(next), "graphJson": try archive.json()]
        }
    }
}
