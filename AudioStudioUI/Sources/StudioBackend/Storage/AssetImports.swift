import Foundation

struct PreparedAssetImport: Sendable {
    let index: Int
    let token: String
    let path: String
    let sha256: String
    let assetID: String
    let trackID: String
    let document: String
}

extension DatabaseStore {
    func commitAssetImports(_ assets: [PreparedAssetImport], reports: [JSONValue], request: IPCRequestEnvelope) throws -> IPCResponseEnvelope {
        guard let pid = request.projectId, let revision = request.expectedRevision else { throw DatabaseError.invalidMutation("asset.projectAndRevisionRequired") }
        return try requestTransaction(request) { store in
            let project = try store.query("SELECT revision,type,sample_rate FROM projects WHERE id=?", params: [.text(pid)])
            guard let row = project.first else { throw DatabaseError.scopeMismatch }
            guard row[0] == .int(Int64(revision)) else { throw DatabaseError.casConflict(entity: "project:\(pid)", expected: revision) }
            let separate = request.payload["policy"] == "separate_projects"
            let skipDuplicates = request.payload["duplicatePolicy"] != "copy"
            var outcomes = reports, statements: [(String, [SQLiteValue])] = []
            var imported = 0
            for asset in assets {
                let owner = separate ? UUID().uuidString : pid
                if !separate, skipDuplicates {
                    let duplicate = try store.query("SELECT a.id,t.id FROM assets a JOIN tracks t ON t.asset_id=a.id AND t.project_id=a.project_id WHERE a.project_id=? AND a.sha256=? LIMIT 1", params: [.text(pid), .text(asset.sha256)])
                    if let row = duplicate.first, case .text(let assetID) = row[0], case .text(let trackID) = row[1] {
                        outcomes[asset.index] = .object(["fileToken": .string(asset.token), "status": .string("skipped"), "assetId": .string(assetID), "trackId": .string(trackID), "projectId": .string(pid)])
                        continue
                    }
                    if let earlier = assets.first(where: { $0.index < asset.index && $0.sha256 == asset.sha256 }) {
                        outcomes[asset.index] = .object(["fileToken": .string(asset.token), "status": .string("skipped"), "assetId": .string(earlier.assetID), "trackId": .string(earlier.trackID), "projectId": .string(pid)])
                        continue
                    }
                }
                let name = URL(fileURLWithPath: asset.path).deletingPathExtension().lastPathComponent
                if separate {
                    let document = try CanonicalJSON.serialize(["id": owner, "name": name, "revision": 0])
                    statements.append(("INSERT INTO projects(id,name,type,revision,sample_rate,updated_at,document) VALUES(?,?,?,0,?,datetime('now'),?)", [.text(owner), .text(name), row[1], row[2], .text(document)]))
                }
                let bus = "bus-master-\(owner)"
                let track = try CanonicalJSON.serialize(["name": name, "path": asset.path, "role": "other", "gainDb": 0, "pan": 0, "muted": 0, "offsetFrames": 0, "busId": bus])
                statements += [
                    ("INSERT OR IGNORE INTO buses(id,project_id,parent_id,document) VALUES(?,?,NULL,'{\"name\":\"Master\",\"kind\":\"master\"}')", [.text(bus), .text(owner)]),
                    ("INSERT INTO assets(id,project_id,sha256,locator_token,document) VALUES(?,?,?,?,?)", [.text(asset.assetID), .text(owner), .text(asset.sha256), .text(asset.token), .text(asset.document)]),
                    ("INSERT INTO tracks(id,project_id,asset_id,bus_id,document) VALUES(?,?,?,?,?)", [.text(asset.trackID), .text(owner), .text(asset.assetID), .text(bus), .text(track)])]
                outcomes[asset.index] = .object(["fileToken": .string(asset.token), "status": .string("imported"), "assetId": .string(asset.assetID), "trackId": .string(asset.trackID), "projectId": .string(owner)])
                imported += 1
            }
            let next: Int
            if imported == 0 { next = revision }
            else if separate { try store.executeBatch(statements); next = revision }
            else { next = try store.mutateProject(projectID: pid, expectedRevision: revision, statements: statements) }
            return ["revision": String(next), "importedCount": String(imported), "errorCount": String(outcomes.filter { $0["status"] == .string("failed") }.count),
                "filesJson": try CanonicalJSON.serialize(outcomes.map(\.foundation))]
        }
    }
}
