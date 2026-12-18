import Foundation

private struct PendingCacheFile: Codable {
    let relativePath: String
    let identity: [UInt64]
    let bytes: Int64
    let modified: Double
}

extension DatabaseStore {
    /// Single source of truth for the managed artifacts root directory (supports `storage.move` for cache/artifacts).
    public func artifactsRootURL() -> URL {
        managedStorageRoot("cache")
    }

    /// Evicts recreatable cache entries that exceed `maxAgeDays` or total `maxBytes` (LRU by rowid/access),
    /// protecting `refcount > 0`, plugin pins, evidence logs, version artifacts, and source files (`BUG-15`).
    func evictManagedCache(maxBytes: Int64, maxAgeDays: Int) throws -> CacheCleanupReport {
        let storageLease = try acquireStorageLease()
        defer { storageLease.closeOnce() }
        let root = artifactsRootURL()
        let cutoff = Date().addingTimeInterval(-Double(max(0, maxAgeDays)) * 86_400.0)
        var removedCount = 0
        var freedBytes: Int64 = 0
        var toDelete: [(id: String, url: URL, bytes: Int64)] = []
        try inTransaction {
            let rows = try query("""
                SELECT a.id, a.relative_path, a.bytes FROM artifacts a
                LEFT JOIN cache_entries c ON c.artifact_id = a.id
                WHERE a.state='ready' AND a.kind IN ('cache','decode','features','temp','preview')
                AND NOT EXISTS(SELECT 1 FROM cache_entries live WHERE live.artifact_id=a.id AND live.refcount>0)
                AND NOT EXISTS(SELECT 1 FROM plugin_saved_pins p WHERE p.state_artifact_id=a.id)
                AND NOT EXISTS(SELECT 1 FROM plugin_effect_pins p WHERE p.state_artifact_id=a.id)
                AND NOT EXISTS(SELECT 1 FROM plugin_snapshot_pins p WHERE p.state_artifact_id=a.id)
                AND NOT EXISTS(SELECT 1 FROM plugin_evidence e WHERE e.log_artifact_id=a.id)
                AND NOT EXISTS(SELECT 1 FROM version_artifacts v WHERE v.artifact_id=a.id)
                GROUP BY a.id
                ORDER BY a.rowid ASC
                """)
            var totalBytes: Int64 = 0
            var entries: [(id: String, url: URL, bytes: Int64, modified: Date)] = []
            for row in rows {
                guard row.count == 3, case .text(let id) = row[0], case .text(let rel) = row[1], case .int(let sz) = row[2],
                      !rel.hasPrefix("/"), !rel.split(separator: "/").contains("..") else { continue }
                let url = root.appendingPathComponent(rel).standardizedFileURL
                guard url.path.hasPrefix(root.path + "/"), url.resolvingSymlinksInPath() == url else { continue }
                let mod = (try? FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date) ?? Date.distantPast
                totalBytes += max(0, sz)
                entries.append((id, url, max(0, sz), mod))
            }
            var remainingBytes = totalBytes
            for entry in entries {
                let expired = maxAgeDays >= 0 && entry.modified < cutoff
                let overBudget = remainingBytes > maxBytes
                if expired || overBudget {
                    try execute("DELETE FROM cache_entries WHERE artifact_id=?", params: [.text(entry.id)])
                    try execute("DELETE FROM artifacts WHERE id=?", params: [.text(entry.id)])
                    removedCount += 1
                    remainingBytes = max(0, remainingBytes - entry.bytes)
                    toDelete.append((entry.id, entry.url, entry.bytes))
                }
            }
        }
        for item in toDelete {
            if (try? FileManager.default.removeItem(at: item.url)) != nil {
                freedBytes += item.bytes
            }
        }
        let retained = try query("SELECT COALESCE(SUM(bytes),0) FROM artifacts WHERE kind IN ('cache','decode','features','temp','preview')")
        let retainedBytes: Int64 = { if case .int(let n) = retained.first?.first { return max(0, n) }; return 0 }()
        let previews = try evictManagedPreviews(maxBytes: max(0, maxBytes - retainedBytes), maxAgeDays: maxAgeDays)
        removedCount += previews.removedEntries
        freedBytes += previews.freedBytes
        return CacheCleanupReport(removedEntries: removedCount, freedBytes: freedBytes)
    }

    /// Cache metadata and the pending-unlink manifest commit together. File removal
    /// follows the commit, so an interrupted cleanup is safe to retry.
    func clearManagedCache() throws -> CacheCleanupReport {
        let storageLease = try acquireStorageLease()
        defer { storageLease.closeOnce() }
        let root = artifactsRootURL()
        let key = "cache.cleanup.pending"
        func scoped(_ relative: String) -> URL? {
            guard !relative.hasPrefix("/"), !relative.split(separator:"/").contains("..") else { return nil }
            let url = root.appendingPathComponent(relative).standardizedFileURL
            guard url.path.hasPrefix(root.path + "/"), url.resolvingSymlinksInPath() == url else { return nil }
            return url
        }
        func file(_ relative: String) throws -> PendingCacheFile? {
            guard let url = scoped(relative) else { return nil }
            do {
                let values = try FileManager.default.attributesOfItem(atPath:url.path)
                guard values[.type] as? FileAttributeType == .typeRegular,
                      let device = values[.systemNumber] as? NSNumber, let inode = values[.systemFileNumber] as? NSNumber,
                      let bytes = values[.size] as? NSNumber, let modified = values[.modificationDate] as? Date else { throw DatabaseError.invalidMutation("cache.invalidFile") }
                return PendingCacheFile(relativePath:relative,identity:[device.uint64Value,inode.uint64Value],bytes:bytes.int64Value,modified:modified.timeIntervalSince1970)
            } catch let error as CocoaError where error.code == .fileReadNoSuchFile { return nil }
        }
        func sourcePaths() throws -> Set<String> {
            Set(try query("SELECT locator_token,document FROM assets").map { row in
                guard case .text(let token) = row[0], case .text(let raw) = row[1] else { throw DatabaseError.integrityCheckFailed("cache.invalidSource") }
                let document = try JSONValue.decode(Data(raw.utf8))
                guard let path = document["path"]?.string ?? (token.hasPrefix("/") ? token : nil) else { throw DatabaseError.invalidMutation("cache.sourcePermissionRequired") }
                return URL(fileURLWithPath:path).resolvingSymlinksInPath().path
            })
        }
        func save(_ pending: [PendingCacheFile]) throws {
            if pending.isEmpty { try execute("DELETE FROM settings WHERE key=?",params:[.text(key)]) }
            else { try execute("INSERT INTO settings(key,document) VALUES(?,?) ON CONFLICT(key) DO UPDATE SET document=excluded.document",params:[.text(key),.text(String(decoding:try JSONEncoder().encode(pending),as:UTF8.self))]) }
        }
        var pending: [PendingCacheFile] = []
        if case .text(let raw) = try query("SELECT document FROM settings WHERE key=?",params:[.text(key)]).first?.first {
            pending = try JSONDecoder().decode([PendingCacheFile].self,from:Data(raw.utf8))
        }
        let removed = try inTransaction {
            let sources = try sourcePaths()
            let rows = try query("""
                SELECT a.id,a.relative_path,COUNT(c.key) FROM artifacts a JOIN cache_entries c ON c.artifact_id=a.id
                WHERE a.state='ready' AND a.kind IN ('cache','decode','features','temp')
                AND NOT EXISTS(SELECT 1 FROM cache_entries live WHERE live.artifact_id=a.id AND live.refcount>0)
                AND NOT EXISTS(SELECT 1 FROM plugin_saved_pins p WHERE p.state_artifact_id=a.id)
                AND NOT EXISTS(SELECT 1 FROM plugin_effect_pins p WHERE p.state_artifact_id=a.id)
                AND NOT EXISTS(SELECT 1 FROM plugin_snapshot_pins p WHERE p.state_artifact_id=a.id)
                AND NOT EXISTS(SELECT 1 FROM plugin_evidence e WHERE e.log_artifact_id=a.id)
                AND NOT EXISTS(SELECT 1 FROM version_artifacts v WHERE v.artifact_id=a.id) GROUP BY a.id
                """)
            var count = 0
            for row in rows {
                guard case .text(let id) = row[0], case .text(let relative) = row[1], let url = scoped(relative), !sources.contains(url.path) else { continue }
                let owned = try file(relative)
                try execute("DELETE FROM cache_entries WHERE artifact_id=?",params:[.text(id)])
                count += changesCount()
                try execute("DELETE FROM artifacts WHERE id=?",params:[.text(id)])
                // A newly selected artifact supersedes an older pending generation at this path.
                pending.removeAll { $0.relativePath == relative }
                if let owned { pending.append(owned) }
            }
            try save(pending)
            return count
        }
        let sources = try sourcePaths()
        var remaining: [PendingCacheFile] = [], freed: Int64 = 0
        var failure: Error?
        for owned in pending {
            guard let url = scoped(owned.relativePath) else { remaining.append(owned); failure = DatabaseError.invalidMutation("cache.invalidPendingPath"); continue }
            // A recreated artifact or a newly linked source takes ownership back.
            if sources.contains(url.path) { continue }
            if !(try query("SELECT id FROM artifacts WHERE relative_path=?",params:[.text(owned.relativePath)])).isEmpty { continue }
            do {
                guard let current = try file(owned.relativePath) else { continue }
                guard current.identity == owned.identity, current.bytes == owned.bytes, current.modified == owned.modified else { throw DatabaseError.invalidMutation("cache.pendingFileChanged") }
                try FileManager.default.removeItem(at:url)
                freed += owned.bytes
            } catch { remaining.append(owned); failure = error }
        }
        try save(remaining)
        if let failure { throw failure }
        let previews = try evictManagedPreviews(maxBytes: 0, maxAgeDays: 0)
        return CacheCleanupReport(removedEntries:removed + previews.removedEntries,freedBytes:freed + previews.freedBytes)
    }
}

extension DatabaseStore {
    public func managedCacheBytes() throws -> Int64 {
        let root = artifactsRootURL()
        let rows = try query("SELECT relative_path FROM artifacts a WHERE kind IN ('cache','decode','features','temp','preview') AND NOT EXISTS(SELECT 1 FROM cache_entries c WHERE c.artifact_id=a.id AND c.refcount>0) AND NOT EXISTS(SELECT 1 FROM version_artifacts v WHERE v.artifact_id=a.id) AND NOT EXISTS(SELECT 1 FROM plugin_saved_pins p WHERE p.state_artifact_id=a.id) AND NOT EXISTS(SELECT 1 FROM plugin_effect_pins p WHERE p.state_artifact_id=a.id) AND NOT EXISTS(SELECT 1 FROM plugin_snapshot_pins p WHERE p.state_artifact_id=a.id) AND NOT EXISTS(SELECT 1 FROM plugin_evidence e WHERE e.log_artifact_id=a.id)")
        var paths = Set(rows.compactMap { row -> String? in if case .text(let p) = row[0] { return p }; return nil })
        for row in try query("SELECT document FROM settings WHERE key LIKE 'preview.manifest.v1.%'") {
            guard case .text(let raw) = row[0], let doc = try? JSONValue.decode(Data(raw.utf8)), doc["phase"] == .string("ready"), let relative = doc["relativePath"]?.string else { continue }
            for name in doc["files"]?.object?.keys ?? Dictionary<String, JSONValue>().keys { paths.insert(relative + "/" + name) }
        }
        return paths.reduce(Int64(0)) { total, path in
            let file = root.appendingPathComponent(path).standardizedFileURL
            guard !path.hasPrefix("/"), file.path.hasPrefix(root.path + "/"), file.path == file.resolvingSymlinksInPath().path,
                  let attributes = try? FileManager.default.attributesOfItem(atPath:file.path), attributes[.type] as? FileAttributeType == .typeRegular else { return total }
            return total + ((attributes[.size] as? NSNumber)?.int64Value ?? 0)
        }
    }
}
