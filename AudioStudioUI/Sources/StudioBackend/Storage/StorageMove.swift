import Foundation
import Darwin

struct ManagedStorageFile: Codable, Sendable, Equatable {
    let path: String
    let sha256: String
    let bytes: Int64
}

enum ManagedStorageTransfer {
    static func manifest(_ root: URL) throws -> [ManagedStorageFile] {
        guard FileManager.default.fileExists(atPath: root.path) else { return [] }
        var files: [ManagedStorageFile] = []
        func walk(_ directory: URL, prefix: String) throws {
            for url in try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]).sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                try Task.checkCancellation()
                let values = try url.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
                guard values.isSymbolicLink != true, url.standardizedFileURL == url.resolvingSymlinksInPath() else { throw DatabaseError.invalidMutation("storage.unsafeEntry") }
                let relative = prefix + url.lastPathComponent
                if values.isDirectory == true { try walk(url, prefix: relative + "/") }
                else {
                    guard values.isRegularFile == true else { throw DatabaseError.invalidMutation("storage.unsafeEntry") }
                    files.append(ManagedStorageFile(path: relative, sha256: try CanonicalJSON.sha256Hex(fileAt: url), bytes: Int64(values.fileSize ?? 0)))
                }
            }
        }
        try walk(root, prefix: "")
        return files
    }

    private static func scoped(_ root: URL, _ relative: String) throws -> URL {
        let url = root.appendingPathComponent(relative).standardizedFileURL
        guard !relative.hasPrefix("/"), !relative.split(separator: "/").contains(".."),
              url.path.hasPrefix(root.path + "/"), url == url.resolvingSymlinksInPath() else { throw DatabaseError.invalidMutation("storage.unsafeEntry") }
        return url
    }

    static func copy(_ files: [ManagedStorageFile], from source: URL, to destination: URL, operationID: String) throws {
        guard source != destination else { return }
        guard !destination.path.hasPrefix(source.path + "/"), !source.path.hasPrefix(destination.path + "/") else { throw DatabaseError.invalidMutation("storage.nestedDestination") }
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        let stage = destination.appendingPathComponent(".automix-storage-\(operationID)")
        try FileManager.default.createDirectory(at: stage, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: stage) }
        // Validate every collision before publishing any new entry. Existing user files are never replaced.
        for item in files {
            let target = try scoped(destination, item.path)
            if FileManager.default.fileExists(atPath: target.path) {
                guard try CanonicalJSON.sha256Hex(fileAt: target) == item.sha256,
                      (try target.resourceValues(forKeys: [.fileSizeKey])).fileSize.map(Int64.init) == item.bytes else {
                    throw DatabaseError.invalidMutation("storage.destinationConflict")
                }
            } else {
                let staged = try scoped(stage, item.path)
                try FileManager.default.createDirectory(at: staged.deletingLastPathComponent(), withIntermediateDirectories: true)
                try FileManager.default.copyItem(at: scoped(source, item.path), to: staged)
                guard try CanonicalJSON.sha256Hex(fileAt: staged) == item.sha256 else { throw DatabaseError.integrityCheckFailed("storage.copyHashMismatch") }
            }
        }
        guard try manifest(source) == files else { throw DatabaseError.invalidMutation("storage.sourceChanged") }
        for item in files {
            try Task.checkCancellation()
            let staged = try scoped(stage, item.path), target = try scoped(destination, item.path)
            if FileManager.default.fileExists(atPath: staged.path) {
                try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                try FileManager.default.moveItem(at: staged, to: target)
            }
            guard try CanonicalJSON.sha256Hex(fileAt: target) == item.sha256 else { throw DatabaseError.integrityCheckFailed("storage.copyHashMismatch") }
        }
    }
}

extension DatabaseStore {
    // The lock lives beside SQLite, not inside a directory that can move. A crash releases it.
    func acquireStorageLease(exclusive: Bool = false) throws -> PluginHostLease {
        let fd = Darwin.open(dbURL.appendingPathExtension("storage.lock").path, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw DatabaseError.invalidMutation("storage.lockUnavailable") }
        guard flock(fd, (exclusive ? LOCK_EX : LOCK_SH) | LOCK_NB) == 0 else {
            close(fd); throw DatabaseError.invalidMutation("storage.busy")
        }
        return PluginHostLease(fileDescriptor: fd)
    }

    func managedStorageRoot(_ kind: String) -> URL {
        if case .text(let raw) = (try? query("SELECT document FROM settings WHERE key=?", params: [.text("storage.resolved.\(kind)")]))?.first?.first,
           let value = try? JSONValue.decode(Data(raw.utf8)), let path = value["path"]?.string ?? value.string, path.hasPrefix("/") {
            return URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL.resolvingSymlinksInPath()
        }
        return dbURL.deletingLastPathComponent().appendingPathComponent(kind == "cache" ? "artifacts" : kind, isDirectory: true).standardizedFileURL.resolvingSymlinksInPath()
    }

    func prepareStorageMove(_ request: IPCRequestEnvelope, destination: URL, operationID: String) throws -> URL {
        try inTransaction {
            let current = try applicationSettings()
            if let expected = request.expectedRevision, expected != current.revision { throw DatabaseError.casConflict(entity: "settings", expected: expected) }
            guard try query("SELECT 1 FROM jobs WHERE state IN ('preflight','running','pausing','cancelling') UNION ALL SELECT 1 FROM plugin_scan_jobs WHERE state IN ('running','pause_requested','cancel_requested') LIMIT 1").isEmpty else { throw DatabaseError.invalidMutation("storage.busy") }
            let kind = request.payload["kind"] ?? ""
            let canonical = kind == "project" ? "projects" : kind == "model" ? "models" : kind == "export" ? "exports" : kind
            guard ["projects", "models", "exports", "cache"].contains(canonical) else { throw DatabaseError.invalidMutation("storage.invalidKind") }
            let source = managedStorageRoot(canonical)
            let value: JSONValue = .object(["version": .integer(1), "operationId": .string(operationID), "requestHash": .string(try request.semanticHash()),
                "source": .string(source.path), "destination": .string(destination.path), "kind": .string(canonical), "phase": .string("copying"),
                "settingsBefore": current.document, "revisionBefore": .integer(Int64(current.revision))])
            try execute("INSERT INTO settings(key,document) VALUES('storage.move.pending',?) ON CONFLICT(key) DO UPDATE SET document=excluded.document", params: [.text(try CanonicalJSON.serialize(value.foundation))])
            return source
        }
    }
}
