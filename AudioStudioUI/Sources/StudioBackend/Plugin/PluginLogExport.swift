import Foundation

extension PluginCoordinator {
    func verifiedLog(diagnostic: String, installation: String? = nil) async throws -> (text: String, artifactID: String) {
        let owner = installation.map(SQLiteValue.text) ?? .null
        let rows = try await db.query("SELECT a.relative_path,a.sha256,a.bytes,a.id FROM plugin_evidence e JOIN artifacts a ON a.id=e.log_artifact_id WHERE e.evidence_id=? AND a.state='ready' AND (? IS NULL OR e.installation_id=?)", params: [.text(diagnostic), owner, owner])
        guard let row = rows.first, case .text(let relative) = row[0], case .text(let expected) = row[1], case .int(let bytes) = row[2], bytes >= 0, bytes <= 1_048_576 else { throw DatabaseError.invalidMutation("plugin.logNotAvailable") }
        let root = await db.artifactsRootURL()
        let source = root.appendingPathComponent(relative).resolvingSymlinksInPath()
        guard source.path.hasPrefix(root.path + "/") else { throw DatabaseError.invalidMutation("plugin.invalidLogArtifact") }
        let handle = try FileHandle(forReadingFrom: source)
        defer { try? handle.close() }
        let raw = try handle.read(upToCount: 1_048_577) ?? Data()
        guard raw.count <= 1_048_576, CanonicalJSON.sha256Hex(data: raw) == expected, let text = String(data: raw, encoding: .utf8) else { throw DatabaseError.integrityCheckFailed("plugin.logArtifactChanged") }
        guard case .text(let artifact) = row[3] else { throw DatabaseError.integrityCheckFailed("plugin.logArtifactMissing") }
        return (DiagnosticsExporter.redactPersonalPaths(text), artifact)
    }

    func exportLog(_ request: IPCRequestEnvelope, security: SecurityBookmarkStore) async throws -> IPCResponseEnvelope {
        let storageLease = try await db.acquireStorageLease()
        defer { storageLease.closeOnce() }
        guard let diagnostic = request.payload["diagnosticId"], let token = request.payload["destinationToken"],
              let destination = await security.pickedExportDestination(token: token), destination.isFileURL else { throw DatabaseError.invalidMutation("plugin.logDestinationPermissionRequired") }
        let log = try await verifiedLog(diagnostic: diagnostic)
        let data = Data(log.text.utf8)
        let hash = CanonicalJSON.sha256Hex(data: data), id = UUID().uuidString
        let root = await db.artifactsRootURL()
        let storedRelative = "logs/exports/\(id).log", managed = root.appendingPathComponent(storedRelative)
        guard managed.resolvingSymlinksInPath().path.hasPrefix(root.path + "/") else { throw DatabaseError.invalidMutation("plugin.invalidLogArtifact") }
        try FileManager.default.createDirectory(at: managed.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: managed, options: .withoutOverwriting)
        var exported = false
        do {
            // Exclusive creation cannot replace an existing source, artifact, symlink or user file.
            try data.write(to: destination, options: .withoutOverwriting); exported = true
            let response = try await db.requestTransaction(request) { store in
                try store.execute("INSERT INTO artifacts(id,sha256,relative_path,kind,bytes,state) VALUES(?,?,?,'log',?,'ready')", params: [.text(id), .text(hash), .text(storedRelative), .int(Int64(data.count))])
                return ["artifactId": id, "sha256": hash, "bytes": String(data.count)]
            }
            if response.result?["artifactId"] != id { try? FileManager.default.removeItem(at: managed) }
            return response
        } catch {
            try? FileManager.default.removeItem(at: managed)
            if exported { try? FileManager.default.removeItem(at: destination) }
            throw error
        }
    }
}
