import Foundation
import SQLite3

public struct BackupRecord: Sendable, Equatable {
    public let backupURL: URL
    public let manifestSHA256: String
    public let createdAt: Date
}

/// Manages consistent SQLite backups (7 daily + 4 weekly) and non-destructive read-only verified restore (T12-02).
public actor BackupManager {
    private let db: DatabaseStore
    public let backupDirectory: URL

    public init(db: DatabaseStore, backupDirectory: URL) {
        self.db = db
        self.backupDirectory = backupDirectory
    }

    public func createBackup(label: String = "manual") async throws -> BackupRecord {
        guard !label.isEmpty, label.count <= 48, label.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }) else {
            throw DatabaseError.invalidMutation("backup.invalidLabel")
        }
        let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
        let fileURL = backupDirectory.appendingPathComponent("audiostudio-\(label)-\(stamp)-\(UUID().uuidString.prefix(8)).sqlite")
        try await db.backupTo(url: fileURL)
        let hash = try CanonicalJSON.sha256Hex(fileAt: fileURL)
        let manifestURL = fileURL.appendingPathExtension("sha256")
        try hash.write(to: manifestURL, atomically: true, encoding: .utf8)
        try pruneOldBackups(maxDaily: 7, maxWeekly: 4)
        return BackupRecord(backupURL: fileURL, manifestSHA256: hash, createdAt: Date())
    }

    public func verifyBackup(at backupURL: URL) throws -> Bool {
        let manifestURL = backupURL.appendingPathExtension("sha256")
        guard FileManager.default.fileExists(atPath: backupURL.path),
              FileManager.default.fileExists(atPath: manifestURL.path) else {
            return false
        }
        let expected = try String(contentsOf: manifestURL, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        let actual = try CanonicalJSON.sha256Hex(fileAt: backupURL)
        return expected == actual
    }

    /// Only identifiers inside the managed backup directory cross the IPC boundary.
    public func resolveBackup(id: String) throws -> URL {
        guard !id.isEmpty, id.count <= 128, URL(fileURLWithPath: id).lastPathComponent == id,
              id.hasSuffix(".sqlite"), !id.contains("\\"), !id.contains("\0") else {
            throw DatabaseError.invalidMutation("backup.invalidID")
        }
        let root = backupDirectory.standardizedFileURL.resolvingSymlinksInPath()
        let url = root.appendingPathComponent(id).resolvingSymlinksInPath()
        guard url.deletingLastPathComponent().path == root.path,
              url.appendingPathExtension("sha256").resolvingSymlinksInPath().deletingLastPathComponent().path == root.path else { throw DatabaseError.invalidMutation("backup.invalidID") }
        return url
    }

    public func restoreConfirmationHash(projectID: String, backupID: String, expectedRevision: Int) throws -> String {
        let url = try resolveBackup(id: backupID)
        guard try verifyBackup(at: url) else { throw DatabaseError.integrityCheckFailed("Backup hash mismatch or missing manifest") }
        return try CanonicalJSON.sha256Hex(of: ["projectId": projectID, "backupId": backupID,
            "revision": expectedRevision, "sha256": CanonicalJSON.sha256Hex(fileAt: url)])
    }

    /// Reads a verified immutable backup; CAS, history merge and replay commit together.
    func restoreProject(_ request: IPCRequestEnvelope, backupID: String, confirmedHash: String) async throws -> IPCResponseEnvelope {
        guard let projectID = request.projectId, let revision = request.expectedRevision else { throw DatabaseError.invalidMutation("backup.revisionRequired") }
        let backupURL = try resolveBackup(id: backupID)
        guard confirmedHash == (try restoreConfirmationHash(projectID: projectID, backupID: backupID, expectedRevision: revision)) else {
            throw DatabaseError.invalidMutation("backup.confirmationStale")
        }
        guard try verifyBackup(at: backupURL) else {
            throw DatabaseError.integrityCheckFailed("Backup hash mismatch or missing manifest")
        }

        var roDB: OpaquePointer?
        let uri = "file:\(backupURL.path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? backupURL.path)?immutable=1"
        let rc = sqlite3_open_v2(uri, &roDB, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, nil)
        guard rc == SQLITE_OK, let handle = roDB else {
            sqlite3_close(roDB)
            throw DatabaseError.openFailed("Cannot open backup read-only")
        }
        defer { sqlite3_close(handle) }

        let archive = try ProjectArchive.capture(projectID: projectID) { sql, params in
            try DatabaseStore.queryRows(handle, sql, params: params)
        }
        guard confirmedHash == (try restoreConfirmationHash(projectID: projectID, backupID: backupID, expectedRevision: revision)) else {
            throw DatabaseError.invalidMutation("backup.confirmationStale")
        }
        return try await db.restoreBackupArchive(archive, request: request)
    }

    private func pruneOldBackups(maxDaily: Int, maxWeekly: Int) throws {
        guard FileManager.default.fileExists(atPath: backupDirectory.path) else { return }
        let items = try FileManager.default.contentsOfDirectory(at: backupDirectory, includingPropertiesForKeys: [.creationDateKey])
            .filter { $0.pathExtension == "sqlite" }
            .sorted { a, b in
                let da = (try? a.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast
                let db = (try? b.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast
                return da > db
            }
        let keepTotal = maxDaily + maxWeekly
        if items.count > keepTotal {
            for old in items.dropFirst(keepTotal) {
                try? FileManager.default.removeItem(at: old)
                try? FileManager.default.removeItem(at: old.appendingPathExtension("sha256"))
            }
        }
    }
}
