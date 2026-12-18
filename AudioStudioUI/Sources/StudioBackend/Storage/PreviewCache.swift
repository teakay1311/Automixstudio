import Foundation
import Darwin

private struct OwnedPreviewFile: Codable, Sendable {
    let name: String
    let device: UInt64
    let inode: UInt64
    let bytes: Int64
}

extension DatabaseStore {
    static func acquirePreviewLease(directory: URL, exclusive: Bool = false) throws -> PluginHostLease {
        let file = directory.appendingPathComponent(".active.lock")
        guard directory.standardizedFileURL.path == directory.resolvingSymlinksInPath().path else { throw DatabaseError.invalidMutation("preview.unsafeDirectory") }
        let fd = Darwin.open(file.path, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw DatabaseError.invalidMutation("preview.lockUnavailable") }
        guard flock(fd, (exclusive ? LOCK_EX : LOCK_SH) | LOCK_NB) == 0 else { close(fd); throw DatabaseError.invalidMutation("preview.busy") }
        return PluginHostLease(fileDescriptor: fd)
    }

    func registerManagedPreview(directory: URL, projectID: String, snapshotHash: String, files: [String: String]) throws {
        let root = artifactsRootURL().appendingPathComponent("previews")
        guard directory.deletingLastPathComponent().resolvingSymlinksInPath().path == root.resolvingSymlinksInPath().path,
              UUID(uuidString: directory.lastPathComponent) != nil, snapshotHash.count == 64,
              !files.isEmpty, files.allSatisfy({ URL(fileURLWithPath: $0.key).lastPathComponent == $0.key && $0.value.count == 64 }) else {
            throw DatabaseError.invalidMutation("preview.invalidManifest")
        }
        let manifest: JSONValue = .object(["version": .integer(1), "relativePath": .string("previews/" + directory.lastPathComponent),
            "projectId": .string(projectID), "snapshotHash": .string(snapshotHash), "phase": .string("ready"),
            "createdAt": .number(Date().timeIntervalSince1970), "files": .object(files.mapValues(JSONValue.string))])
        try execute("INSERT INTO settings(key,document) VALUES(?,?) ON CONFLICT(key) DO UPDATE SET document=excluded.document",
                    params: [.text("preview.manifest.v1." + directory.lastPathComponent), .text(try CanonicalJSON.serialize(manifest.foundation))])
    }

    func evictManagedPreviews(maxBytes: Int64, maxAgeDays: Int) throws -> CacheCleanupReport {
        let root = artifactsRootURL()
        let rows = try query("SELECT key,document FROM settings WHERE key LIKE 'preview.manifest.v1.%' ORDER BY json_extract(document,'$.createdAt'),key")
        var candidates: [(key: String, directory: URL, document: JSONValue, files: [OwnedPreviewFile], bytes: Int64)] = []
        for row in rows {
            guard case .text(let key) = row[0], case .text(let raw) = row[1], let document = try? JSONValue.decode(Data(raw.utf8)),
                  document["version"] == .integer(1), let relative = document["relativePath"]?.string,
                  let names = document["files"]?.object, ["ready", "deleting"].contains(document["phase"]?.string ?? "") else { continue }
            let directory = root.appendingPathComponent(relative).standardizedFileURL
            guard relative == "previews/" + directory.lastPathComponent, UUID(uuidString: directory.lastPathComponent) != nil,
                  directory.path == directory.resolvingSymlinksInPath().path else { continue }
            if !FileManager.default.fileExists(atPath: directory.path) {
                try execute("DELETE FROM settings WHERE key=?", params: [.text(key)])
                continue
            }
            let children = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            guard children.allSatisfy({ names[$0.lastPathComponent] != nil || $0.lastPathComponent == ".active.lock" }) else { continue }
            var files: [OwnedPreviewFile] = []
            var valid = true
            for file in children {
                guard let attrs = try? FileManager.default.attributesOfItem(atPath: file.path), attrs[.type] as? FileAttributeType == .typeRegular,
                      file.standardizedFileURL.path == file.resolvingSymlinksInPath().path,
                      let device = attrs[.systemNumber] as? NSNumber, let inode = attrs[.systemFileNumber] as? NSNumber,
                      let bytes = attrs[.size] as? NSNumber else { valid = false; break }
                if let expected = names[file.lastPathComponent]?.string, (try? CanonicalJSON.sha256Hex(fileAt: file)) != expected { valid = false; break }
                files.append(OwnedPreviewFile(name: file.lastPathComponent, device: device.uint64Value, inode: inode.uint64Value, bytes: bytes.int64Value))
            }
            if valid { candidates.append((key, directory, document, files, files.reduce(0) { $0 + $1.bytes })) }
        }
        var remainingBytes = candidates.reduce(Int64(0)) { $0 + $1.bytes }, freed: Int64 = 0, removed = 0
        let cutoff = Date().addingTimeInterval(-Double(max(0, maxAgeDays)) * 86400).timeIntervalSince1970
        for entry in candidates {
            let expired = maxAgeDays >= 0 && (entry.document["createdAt"]?.number ?? .greatestFiniteMagnitude) <= cutoff
            guard expired || remainingBytes > maxBytes else { continue }
            guard let lease = try? Self.acquirePreviewLease(directory: entry.directory, exclusive: true) else { continue }
            defer { lease.closeOnce() }
            // Commit the unlink intent first; a later SQLite failure can safely resume it.
            try execute("UPDATE settings SET document=json_set(document,'$.phase','deleting','$.ownedFiles',json(?)) WHERE key=?",
                        params: [.text(try CanonicalJSON.serializeEncodable(entry.files)), .text(entry.key)])
            let deleted = try inTransaction {
                guard try query("SELECT id FROM artifacts WHERE relative_path=? OR relative_path LIKE ?", params: [.text(entry.document["relativePath"]!.string!), .text(entry.document["relativePath"]!.string! + "/%")]).isEmpty else { return false }
                let sources = try query("SELECT locator_token,document FROM assets")
                for row in sources {
                    guard case .text(let token) = row[0], case .text(let raw) = row[1],
                          let document = try? JSONValue.decode(Data(raw.utf8)),
                          let path = document["path"]?.string ?? (token.hasPrefix("/") ? token : nil) else { return false }
                    let source = URL(fileURLWithPath: path).resolvingSymlinksInPath()
                    if source.path == entry.directory.path || source.path.hasPrefix(entry.directory.path + "/") { return false }
                    if let attrs = try? FileManager.default.attributesOfItem(atPath: source.path),
                       let device = attrs[.systemNumber] as? NSNumber, let inode = attrs[.systemFileNumber] as? NSNumber,
                       entry.files.contains(where: { $0.device == device.uint64Value && $0.inode == inode.uint64Value }) { return false }
                }
                let current = try FileManager.default.contentsOfDirectory(at: entry.directory, includingPropertiesForKeys: nil)
                guard Set(current.map(\.lastPathComponent)) == Set(entry.files.map(\.name)) else { return false }
                for owned in entry.files {
                    let file = entry.directory.appendingPathComponent(owned.name)
                    let attrs = try FileManager.default.attributesOfItem(atPath: file.path)
                    guard attrs[.type] as? FileAttributeType == .typeRegular,
                          (attrs[.systemNumber] as? NSNumber)?.uint64Value == owned.device,
                          (attrs[.systemFileNumber] as? NSNumber)?.uint64Value == owned.inode,
                          (attrs[.size] as? NSNumber)?.int64Value == owned.bytes else { return false }
                }
                // Unlink only the verified leaves. A newly created foreign child must
                // make rmdir fail, never be recursively removed with this folder.
                for owned in entry.files.sorted(by: { $0.name != ".active.lock" && $1.name == ".active.lock" }) {
                    guard unlink(entry.directory.appendingPathComponent(owned.name).path) == 0 else { throw NSError(domain:NSPOSIXErrorDomain,code:Int(errno)) }
                }
                guard rmdir(entry.directory.path) == 0 else { throw NSError(domain:NSPOSIXErrorDomain,code:Int(errno)) }
                try execute("DELETE FROM settings WHERE key=?", params: [.text(entry.key)])
                return true
            }
            if deleted { removed += 1; freed += entry.bytes; remainingBytes -= entry.bytes }
        }
        return CacheCleanupReport(removedEntries: removed, freedBytes: freed)
    }
}
