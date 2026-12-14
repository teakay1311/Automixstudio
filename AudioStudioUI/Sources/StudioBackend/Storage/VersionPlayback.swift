import Foundation

extension DatabaseStore {
    public func verifiedVersionAudioOutputs(versionID: String, projectID: String) throws -> (original: String?, processed: String?, preferredOutput: String) {
        let record = try scopedVersion(versionID: versionID, projectID: projectID)
        let version = try JSONValue.decode(Data(record.document.utf8))["version"]
        let task = version?["task"]?.string
        let kinds = version?["outputs"]?.array?.compactMap { $0["type"]?.string } ?? []
        if task == "separate_only" {
            let stemKinds = kinds.filter { $0.hasPrefix("stem_") }
            guard !stemKinds.isEmpty, stemKinds.count == kinds.count else {
                throw DatabaseError.integrityCheckFailed("version.taskOutputMismatch")
            }
            var paths: [String: String] = [:]
            for kind in stemKinds {
                paths[kind] = try verifiedVersionArtifact(versionID: versionID, projectID: projectID, outputType: kind).path
            }
            let preferred = paths["stem_vocals"] != nil ? "stem_vocals" : stemKinds.sorted().first!
            let original = try separationOriginal(projectID: projectID, snapshotHash: record.hash)
            return (original, paths[preferred], preferred)
        }
        let required: Set<String>
        switch task {
        case "mix_master": required = ["mix", "master"]
        case "master_only": required = ["master"]
        case "mix_only": required = ["mix"]
        case "restore_only": required = ["restored_audio"]
        default: throw DatabaseError.invalidMutation("version.audioTaskNotAvailable")
        }
        guard kinds.count == required.count, Set(kinds) == required else { throw DatabaseError.integrityCheckFailed("version.taskOutputMismatch") }
        var paths: [String: String] = [:]
        for kind in required { paths[kind] = try verifiedVersionArtifact(versionID: versionID, projectID: projectID, outputType: kind).path }
        return (paths["mix"] ?? paths["restored_audio"], paths["master"], paths["master"] != nil ? "master" : paths["mix"] != nil ? "mix" : "restored_audio")
    }

    /// The separator renders the frozen, dry routing graph. A raw file can stand
    /// for its original source only on an unambiguous, neutral single-track path.
    /// Missing A must not prevent playback/export of independently verified stems.
    private func separationOriginal(projectID: String, snapshotHash: String) throws -> String? {
        let row = try query("SELECT document FROM snapshots WHERE hash=? AND project_id=?",
                            params: [.text(snapshotHash), .text(projectID)]).first
        guard case .text(let raw) = row?.first,
              var frozen = try? JSONValue.decode(Data(raw.utf8)).object,
              frozen.removeValue(forKey: "snapshotHash") == .string(snapshotHash),
              (try? CanonicalJSON.sha256Hex(of: JSONValue.object(frozen).foundation)) == snapshotHash,
              frozen["schemaVersion"] == .integer(1) || frozen["schemaVersion"] == .integer(2),
              frozen["project"]?["id"] == .string(projectID),
              frozen["intent"]?["task"] == .string("separate_only"),
              let tracks = frozen["tracks"]?.array, tracks.count == 1, let track = tracks.first,
              let sourceID = track["assetId"]?.string, let trackID = track["id"]?.string,
              track["renderMute"] == .bool(false), track["offsetFrames"] == .integer(0),
              track["gainDb"]?.number == 0, track["pan"]?.number == 0,
              let buses = frozen["buses"]?.array, let edges = frozen["edges"]?.array,
              let assets = frozen["assets"]?.array?.filter({ $0["id"] == .string(sourceID) }),
              assets.count == 1, let asset = assets.first, asset["projectId"] == .string(projectID),
              let hash = asset["sha256"]?.string else { return nil }

        // An explicit unity audio edge can replace the same implicit connection.
        // Never label one track as a dry mix when a send/extra route contributes.
        var parents: [String: String] = [:]
        var nodeID = trackID
        var next = track["groupBusId"]?.string
        while let busID = next {
            let matches = buses.filter { $0["id"] == .string(busID) }
            guard parents[nodeID] == nil, matches.count == 1, let bus = matches.first,
                  bus["projectId"] == .string(projectID),
                  bus["gainDb"]?.number == 0, bus["pan"]?.number == 0 else { return nil }
            parents[nodeID] = busID
            nodeID = busID
            next = bus["parentBusId"]?.string
            if next == nil && (bus["parentBusId"] != .null || bus["type"] != .string("master")) { return nil }
        }
        guard !parents.isEmpty else { return nil }
        for edge in edges where edge["enabled"] != .bool(false) && edge["type"] != .string("detector") {
            guard let source = edge["sourceId"]?.string, let target = parents[source],
                  edge["destId"] == .string(target), edge["type"] == .string("audio"),
                  edge["gainDb"]?.number == 0, edge["prePost"] == .string("post") else { return nil }
        }

        let assetRow = try query("SELECT document,locator_token FROM assets WHERE id=? AND project_id=? AND sha256=?",
                                 params: [.text(sourceID), .text(projectID), .text(hash)]).first
        guard let assetRow, case .text(let document) = assetRow[0],
              let doc = try? JSONValue.decode(Data(document.utf8)) else { return nil }
        let path: String
        if let stored = doc["path"]?.string { path = stored }
        else if case .text(let legacy) = assetRow[1], legacy.hasPrefix("/") { path = legacy }
        else { return nil }
        guard path.hasPrefix("/"), (try? CanonicalJSON.sha256Hex(fileAt: URL(fileURLWithPath: path))) == hash else { return nil }
        return path
    }

    public func verifiedVersionArtifact(versionID: String, projectID: String, outputType: String) throws -> (path: String, sha256: String) {
        let record = try scopedVersion(versionID: versionID, projectID: projectID)
        let version = try JSONValue.decode(Data(record.document.utf8))["version"]
        guard version?["id"] == .string(versionID), version?["projectId"] == .string(projectID), version?["snapshotHash"] == .string(record.hash) else {
            throw DatabaseError.integrityCheckFailed("version.identityMismatch")
        }
        let rows = try query("SELECT a.id,a.relative_path,a.sha256,a.state FROM artifacts a JOIN version_artifacts v ON v.artifact_id=a.id WHERE v.version_id=? AND v.output_type=?", params: [.text(versionID), .text(outputType)])
        guard rows.count == 1, let row = rows.first, case .text(let id) = row[0], case .text(let relative) = row[1], case .text(let hash) = row[2], row[3] == .text("ready"),
              let descriptor = version?["outputs"]?.array?.first(where: { $0["type"] == .string(outputType) }), descriptor["artifactId"] == .string(id), descriptor["sha256"] == .string(hash) else {
            throw DatabaseError.invalidMutation("version.outputNotAvailable")
        }
        let root = artifactsRootURL()
        let path = root.appendingPathComponent(relative).resolvingSymlinksInPath()
        guard path.path.hasPrefix(root.path + "/"), try CanonicalJSON.sha256Hex(fileAt: path) == hash else {
            throw DatabaseError.integrityCheckFailed("version.artifactChangedOrMissing")
        }
        return (path.path, hash)
    }
}
