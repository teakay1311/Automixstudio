import Foundation
import Darwin

struct ManagedStorageFile: Codable, Sendable, Equatable {
    let path: String
    let sha256: String
    let bytes: Int64
}

struct OwnedStorageFile: Codable, Sendable {
    let path: String
    let device: UInt64
    let inode: UInt64
    let bytes: Int64
    let sha256: String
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

    static func stage(_ files: [ManagedStorageFile], from source: URL, to destination: URL, operationID: String) throws -> [OwnedStorageFile] {
        guard source.path != destination.path, !destination.path.hasPrefix(source.path + "/"), !source.path.hasPrefix(destination.path + "/") else { throw DatabaseError.invalidMutation("storage.nestedDestination") }
        let stage = destination.appendingPathComponent(".automix-storage-\(operationID)")
        var owned:[OwnedStorageFile]=[]
        for item in files {
            try Task.checkCancellation()
            let target=try scoped(destination,item.path)
            if FileManager.default.fileExists(atPath:target.path) {
                guard try CanonicalJSON.sha256Hex(fileAt:target)==item.sha256,
                      (try target.resourceValues(forKeys:[.fileSizeKey])).fileSize.map(Int64.init)==item.bytes else { throw DatabaseError.invalidMutation("storage.destinationConflict") }
            } else {
                let staged=try scoped(stage,item.path)
                try FileManager.default.createDirectory(at:staged.deletingLastPathComponent(),withIntermediateDirectories:true)
                try FileManager.default.copyItem(at:scoped(source,item.path),to:staged)
                guard try CanonicalJSON.sha256Hex(fileAt:staged)==item.sha256 else { throw DatabaseError.integrityCheckFailed("storage.copyHashMismatch") }
                let attrs=try FileManager.default.attributesOfItem(atPath:staged.path)
                guard let device=attrs[.systemNumber] as? NSNumber,let inode=attrs[.systemFileNumber] as? NSNumber else { throw DatabaseError.invalidMutation("storage.invalidFile") }
                owned.append(OwnedStorageFile(path:item.path,device:device.uint64Value,inode:inode.uint64Value,bytes:item.bytes,sha256:item.sha256))
                let fd=Darwin.open(staged.path,O_RDONLY|O_NOFOLLOW)
                guard fd>=0 else { throw DatabaseError.invalidMutation("storage.invalidFile") }
                let synced=fsync(fd);close(fd)
                guard synced==0 else { throw DatabaseError.invalidMutation("storage.copySyncFailed") }
            }
        }
        guard try manifest(source)==files else { throw DatabaseError.invalidMutation("storage.sourceChanged") }
        return owned
    }

    static func publish(_ files:[OwnedStorageFile], destination:URL,operationID:String) throws {
        let stage=destination.appendingPathComponent(".automix-storage-\(operationID)")
        for item in files {
            try Task.checkCancellation()
            let staged=try scoped(stage,item.path),target=try scoped(destination,item.path)
            try FileManager.default.createDirectory(at:target.deletingLastPathComponent(),withIntermediateDirectories:true)
            guard renamex_np(staged.path,target.path,UInt32(RENAME_EXCL))==0 else { throw DatabaseError.invalidMutation("storage.destinationConflict") }
            guard try CanonicalJSON.sha256Hex(fileAt:target)==item.sha256 else { throw DatabaseError.integrityCheckFailed("storage.copyHashMismatch") }
            var directory=target.deletingLastPathComponent()
            while directory.path.hasPrefix(destination.path) {
                let fd=Darwin.open(directory.path,O_RDONLY|O_NOFOLLOW)
                guard fd>=0 else { throw DatabaseError.invalidMutation("storage.copySyncFailed") }
                let synced=fsync(fd);close(fd)
                guard synced==0 else { throw DatabaseError.invalidMutation("storage.copySyncFailed") }
                if directory.path==destination.path { break }
                directory.deleteLastPathComponent()
            }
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
            let value: JSONValue = .object(["version": .integer(2), "operationId": .string(operationID), "requestHash": .string(try request.semanticHash()),
                "source": .string(source.path), "destination": .string(destination.path), "kind": .string(canonical), "phase": .string("copying"),
                "settingsBefore": current.document, "revisionBefore": .integer(Int64(current.revision))])
            try execute("INSERT INTO settings(key,document) VALUES('storage.move.pending',?) ON CONFLICT(key) DO UPDATE SET document=excluded.document", params: [.text(try CanonicalJSON.serialize(value.foundation))])
            return source
        }
    }
}

extension DatabaseStore {
    public func recoverStorageMove() throws { try reconcileStorageMove() }

    func stageStorageMove(destination:URL,operationID:String) throws {
        try FileManager.default.createDirectory(at:destination,withIntermediateDirectories:true)
        let stage=destination.appendingPathComponent(".automix-storage-\(operationID)")
        try FileManager.default.createDirectory(at:stage,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        let attrs=try FileManager.default.attributesOfItem(atPath:stage.path)
        guard let device=attrs[.systemNumber] as? NSNumber,let inode=attrs[.systemFileNumber] as? NSNumber else { throw DatabaseError.invalidMutation("storage.invalidFile") }
        try execute("UPDATE settings SET document=json_set(document,'$.stageDevice',?,'$.stageInode',?) WHERE key='storage.move.pending' AND json_extract(document,'$.operationId')=?",params:[.int(device.int64Value),.int(inode.int64Value),.text(operationID)])
    }

    func recordStorageOwnership(_ files:[OwnedStorageFile],operationID:String) throws {
        try execute("UPDATE settings SET document=json_set(document,'$.owned',json(?),'$.phase','publishing') WHERE key='storage.move.pending' AND json_extract(document,'$.operationId')=?",params:[.text(try CanonicalJSON.serializeEncodable(files)),.text(operationID)])
        guard changesCount()==1 else { throw DatabaseError.invalidMutation("storage.operationChanged") }
    }

    func reconcileStorageMove(leaseHeld:Bool=false) throws {
        let lease = leaseHeld ? nil : try acquireStorageLease(exclusive:true)
        defer { lease?.closeOnce() }
        guard case .text(let raw)=try query("SELECT document FROM settings WHERE key='storage.move.pending'").first?.first else { return }
        let doc=try JSONValue.decode(Data(raw.utf8))
        guard let operation=doc["operationId"]?.string,UUID(uuidString:operation) != nil,
              let path=doc["destination"]?.string,path.hasPrefix("/"),let kind=doc["kind"]?.string else { throw DatabaseError.invalidMutation("storage.invalidRecovery") }
        let destination=URL(fileURLWithPath:path).standardizedFileURL
        guard destination==destination.resolvingSymlinksInPath() else { throw DatabaseError.invalidMutation("storage.unsafeEntry") }
        let committed=doc["phase"] == .string("committed") || managedStorageRoot(kind).path==destination.path
        var retained:[String]=[]
        if !committed,let array=doc["owned"] {
            let owned=try JSONDecoder().decode([OwnedStorageFile].self,from:JSONEncoder().encode(array))
            for item in owned {
                let file=destination.appendingPathComponent(item.path).standardizedFileURL
                guard !item.path.hasPrefix("/"),!item.path.split(separator:"/").contains(".."),file.path.hasPrefix(destination.path+"/"),file==file.resolvingSymlinksInPath() else { throw DatabaseError.invalidMutation("storage.unsafeEntry") }
                guard FileManager.default.fileExists(atPath:file.path) else { continue }
                let attrs=try FileManager.default.attributesOfItem(atPath:file.path)
                if (attrs[.systemNumber] as? NSNumber)?.uint64Value==item.device,
                   (attrs[.systemFileNumber] as? NSNumber)?.uint64Value==item.inode,
                   (attrs[.size] as? NSNumber)?.int64Value==item.bytes,
                   try CanonicalJSON.sha256Hex(fileAt:file)==item.sha256 {
                    try FileManager.default.removeItem(at:file)
                } else { retained.append(item.path) }
            }
        }
        let stage=destination.appendingPathComponent(".automix-storage-\(operation)")
        if FileManager.default.fileExists(atPath:stage.path) {
            let attrs=try FileManager.default.attributesOfItem(atPath:stage.path)
            if let device=doc["stageDevice"]?.integer,let inode=doc["stageInode"]?.integer,
               (attrs[.systemNumber] as? NSNumber)?.int64Value==device,
               (attrs[.systemFileNumber] as? NSNumber)?.int64Value==inode,
               stage==stage.resolvingSymlinksInPath() { try FileManager.default.removeItem(at:stage) }
            else { retained.append(stage.lastPathComponent) }
        }
        if doc["version"]?.integer != 2 && !committed { retained.append("legacyOwnershipUnavailable") }
        try inTransaction {
            if !retained.isEmpty {
                let note:JSONValue = .object(["operationId":.string(operation),"preserved":.array(retained.map(JSONValue.string))])
                try execute("INSERT INTO settings(key,document) VALUES('storage.move.lastRecovery',?) ON CONFLICT(key) DO UPDATE SET document=excluded.document",params:[.text(try CanonicalJSON.serialize(note.foundation))])
            }
            try execute("DELETE FROM settings WHERE key='storage.move.pending' AND json_extract(document,'$.operationId')=?",params:[.text(operation)])
        }
    }
}
