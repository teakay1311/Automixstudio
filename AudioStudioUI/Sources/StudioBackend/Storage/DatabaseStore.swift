import Foundation
import SQLite3
import Darwin
import StudioFixtures

public enum DatabaseError: Error, LocalizedError {
    case openFailed(String)
    case sqlError(String)
    case casConflict(entity: String, expected: Int)
    case integrityCheckFailed(String)
    case scopeMismatch
    case invalidMutation(String)

    public var errorDescription: String? {
        switch self {
        case .openFailed(let msg): "SQLite open failed: \(msg)"
        case .sqlError(let msg): "SQLite error: \(msg)"
        case .casConflict(let entity, let expected): "CAS revision conflict on \(entity) (expected \(expected))"
        case .integrityCheckFailed(let msg): "Integrity check failed: \(msg)"
        case .scopeMismatch: "Entity does not belong to the selected project"
        case .invalidMutation(let message): message
        }
    }
}

public enum SQLiteValue: Sendable, Codable, Equatable {
    case null
    case int(Int64)
    case double(Double)
    case text(String)

    public init(from decoder: Decoder) throws {
        let value = try decoder.singleValueContainer()
        if value.decodeNil() { self = .null }
        else if let integer = try? value.decode(Int64.self) { self = .int(integer) }
        else if let number = try? value.decode(Double.self) { self = .double(number) }
        else { self = .text(try value.decode(String.self)) }
    }

    public func encode(to encoder: Encoder) throws {
        var value = encoder.singleValueContainer()
        switch self {
        case .null: try value.encodeNil()
        case .int(let integer): try value.encode(integer)
        case .double(let number): try value.encode(number)
        case .text(let text): try value.encode(text)
        }
    }
}

/// Thread-safe SQLite WAL store implementing V5 `database_v1.sql` + V6 `database_v2_plugin.sql`.
public actor DatabaseStore {
    public let dbURL: URL
    public let repoRoot: URL
    private nonisolated(unsafe) var db: OpaquePointer?
    var draftUndo:[String:[DraftHistoryEntry]] = [:]
    var draftRedo:[String:[DraftHistoryEntry]] = [:]

    public init(dbURL: URL, repoRoot: URL = RegistryLoader.locateRepoRoot()) throws {
        self.dbURL = dbURL
        self.repoRoot = repoRoot
        let dir = dbURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        // Serialize migration/version checks across connections and processes.
        // Keep the lock inode: deleting it would let another opener bypass us.
        let lockPath = dbURL.standardizedFileURL.resolvingSymlinksInPath().path + ".migration.lock"
        let migrationLock = Darwin.open(lockPath, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard migrationLock >= 0 else { throw DatabaseError.openFailed("migration lock: \(errno)") }
        defer { flock(migrationLock, LOCK_UN); close(migrationLock) }
        while flock(migrationLock, LOCK_EX) != 0 {
            if errno != EINTR { throw DatabaseError.openFailed("migration lock: \(errno)") }
        }

        var handle: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        if sqlite3_open_v2(dbURL.path, &handle, flags, nil) != SQLITE_OK {
            let msg = handle.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "unknown"
            sqlite3_close(handle)
            throw DatabaseError.openFailed(msg)
        }
        self.db = handle
        do {
            try Self.configurePragmas(handle)
            try Self.bootstrapAndMigrate(handle, dbURL: dbURL, repoRoot: repoRoot)
        } catch {
            sqlite3_close_v2(handle)
            self.db = nil
            throw error
        }
        // Recovery belongs to the coordinator holding the native scheduler lease.
        // Opening another SQLite connection must never stop an owned job.
    }

    deinit {
        if let db {
            sqlite3_close_v2(db)
        }
    }

    private static func configurePragmas(_ db: OpaquePointer?) throws {
        try execRaw(db, "PRAGMA busy_timeout = 5000;")
        try execRaw(db, "PRAGMA foreign_keys = ON;")
        try execRaw(db, "PRAGMA journal_mode = WAL;")
        try execRaw(db, "PRAGMA synchronous = FULL;")
    }

    private static func bootstrapAndMigrate(_ db: OpaquePointer?, dbURL: URL, repoRoot: URL) throws {
        let hasMigrations = try queryScalarInt(db, "SELECT COUNT(*) FROM sqlite_master WHERE type='table' AND name='schema_migrations';") > 0
        var version = 0
        if hasMigrations {
            version = Int(try queryScalarInt(db, "SELECT COALESCE(MAX(version), 0) FROM schema_migrations;"))
        }

        if version == 0 {
            let v1SQL = try String(contentsOf: repoRoot.appendingPathComponent("contracts/database_v1.sql"), encoding: .utf8)
            try execScript(db, v1SQL)
            version = 1
        }

        if version == 1 {
            // Backup DB before V1 -> V2 migration per 01_EXECUTION_RULES.md §7
            var backupURL = dbURL.deletingPathExtension().appendingPathExtension("v1.bak.sqlite")
            if (try? FileManager.default.attributesOfItem(atPath: backupURL.path)) != nil {
                backupURL = dbURL.deletingPathExtension().appendingPathExtension("v1.\(UUID().uuidString).bak.sqlite")
            }
            try backupHandle(db, to: backupURL)
            let v2SQL = try String(contentsOf: repoRoot.appendingPathComponent("contracts/database_v2_plugin.sql"), encoding: .utf8)
            try execScript(db, v2SQL)
            try checkIntegrity(db)
        }
    }

    private static func checkIntegrity(_ db: OpaquePointer?) throws {
        let fkRows = try queryRows(db, "PRAGMA foreign_key_check;")
        if !fkRows.isEmpty {
            throw DatabaseError.integrityCheckFailed("foreign_key_check returned \(fkRows.count) violations")
        }
        let integrity = try queryRows(db, "PRAGMA integrity_check;")
        if let first = integrity.first?.first, case .text(let s) = first, s != "ok" {
            throw DatabaseError.integrityCheckFailed(s)
        }
    }

    public func schemaVersion() throws -> Int {
        Int(try Self.queryScalarInt(db, "SELECT COALESCE(MAX(version), 0) FROM schema_migrations;"))
    }

    public func execute(_ sql: String, params: [SQLiteValue] = []) throws {
        try Self.execParameterized(db, sql, params: params)
    }

    public func query(_ sql: String, params: [SQLiteValue] = []) throws -> [[SQLiteValue]] {
        try Self.queryRows(db, sql, params: params)
    }

    public func changesCount() -> Int {
        Int(sqlite3_changes(db))
    }

    public func inTransaction<T>(_ body: () throws -> T) throws -> T {
        let nested = sqlite3_get_autocommit(db) == 0
        let savepoint = "tx_" + UUID().uuidString.replacingOccurrences(of: "-", with: "")
        try Self.execRaw(db, nested ? "SAVEPOINT \(savepoint)" : "BEGIN IMMEDIATE")
        do {
            let result = try body()
            try Self.execRaw(db, nested ? "RELEASE SAVEPOINT \(savepoint)" : "COMMIT")
            return result
        } catch {
            if nested {
                try? Self.execRaw(db, "ROLLBACK TO SAVEPOINT \(savepoint)")
                try? Self.execRaw(db, "RELEASE SAVEPOINT \(savepoint)")
            } else { try? Self.execRaw(db, "ROLLBACK") }
            throw error
        }
    }

    /// Atomically persists a database-only command and its replay response, also across connections.
    /// Worker/file operations must stay outside this non-suspending transaction.
    public func requestTransaction(
        _ request: IPCRequestEnvelope,
        _ body: @Sendable (isolated DatabaseStore) throws -> [String: String]
    ) throws -> IPCResponseEnvelope {
        let hash = try request.semanticHash()
        let rootRequest = sqlite3_get_autocommit(db) != 0
        let record = rootRequest && request.projectId != nil && isUndoable(request.command)
            && !(request.command == "plugin.editorClose" && request.jsonPayload?["apply"] != .bool(true))
        var executed=false
        var before:[String:[String:[String:SQLiteValue]]]?
        var after:[String:[String:[String:SQLiteValue]]]?
        let response = try inTransaction {
            if let key = request.idempotencyKey,
               let cached = try lookupDedupResponse(sessionID: request.sessionId, idempotencyKey: key, requestHash: hash) {
                let response = try JSONDecoder().decode(IPCResponseEnvelope.self, from: Data(cached.utf8))
                return IPCResponseEnvelope(requestId: request.requestId, ok: response.ok, result: response.result, error: response.error)
            }
            executed=true
            if record { before=try captureDraft(projectID:request.projectId!) }
            let response = IPCResponseEnvelope.success(requestId: request.requestId, result: try body(self))
            if record { after=try captureDraft(projectID:request.projectId!) }
            if let key = request.idempotencyKey {
                let json = String(decoding: try JSONEncoder().encode(response), as: UTF8.self)
                try storeDedupResponse(sessionID: request.sessionId, idempotencyKey: key, requestHash: hash, responseJSON: json)
            }
            return response
        }
        if let before,let after,let pid=request.projectId { recordDraftHistory(command:request.command,projectID:pid,before:before,after:after) }
        if rootRequest,executed,let pid=request.projectId {
            if ["asset.import","asset.remove","asset.duplicate","asset.relink","project.relink","analysis.run","version.restore"].contains(request.command) { draftRedo[pid]=[] }
            if ["project.delete", "project.restoreBackup"].contains(request.command) { draftUndo[pid]=[];draftRedo[pid]=[] }
        }
        return response
    }

    public func executeBatch(_ statements: [(String, [SQLiteValue])]) throws {
        try inTransaction {
            for (sql, params) in statements {
                try Self.execParameterized(db, sql, params: params)
            }
        }
    }

    /// The checks, mutation, revision and invalidation share one SQLite transaction.
    /// The body is synchronous: no worker or filesystem await can interleave a write.
    public func mutateProject(
        projectID: String,
        expectedRevision: Int,
        checks: [(String, [SQLiteValue])] = [],
        statements: [(String, [SQLiteValue])],
        invalidateRender: Bool = true
    ) throws -> Int {
        try inTransaction {
            let rows = try query("SELECT revision FROM projects WHERE id=?", params: [.text(projectID)])
            guard let value = rows.first?.first, case .int(let revision) = value else { throw DatabaseError.scopeMismatch }
            guard revision == expectedRevision else { throw DatabaseError.casConflict(entity: "project:\(projectID)", expected: expectedRevision) }
            for (sql, params) in checks {
                guard !(try query(sql, params: params)).isEmpty else { throw DatabaseError.scopeMismatch }
            }
            for (sql, params) in statements { try execute(sql, params: params) }
            let next = expectedRevision + 1
            let docSQL = invalidateRender
                ? "json_set(document, '$.revision', ?, '$.renderStale', json('true'))"
                : "json_set(document, '$.revision', ?)"
            try execute("UPDATE projects SET revision=?, updated_at=datetime('now'), document=\(docSQL) WHERE id=? AND revision=?", params: [.int(Int64(next)), .int(Int64(next)), .text(projectID), .int(Int64(expectedRevision))])
            guard changesCount() == 1 else { throw DatabaseError.casConflict(entity: "project:\(projectID)", expected: expectedRevision) }
            return next
        }
    }

    public func backupTo(url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? FileManager.default.removeItem(at: url)
        try Self.backupHandle(db, to: url)
    }

    public func updateProjectWithCAS(projectID: String, name: String, expectedRevision: Int, documentJSON: String) throws -> Int {
        let nextRev = expectedRevision + 1
        try Self.execParameterized(
            db,
            "UPDATE projects SET name=?, revision=?, updated_at=datetime('now'), document=json_set(?,'$.revision',?) WHERE id=? AND revision=?;",
            params: [.text(name), .int(Int64(nextRev)), .text(documentJSON), .int(Int64(nextRev)), .text(projectID), .int(Int64(expectedRevision))]
        )
        if sqlite3_changes(db) == 0 {
            throw DatabaseError.casConflict(entity: "project:\(projectID)", expected: expectedRevision)
        }
        return nextRev
    }

    public func lookupDedupResponse(sessionID: String, idempotencyKey: String, requestHash: String) throws -> String? {
        let rows = try query(
            "SELECT request_hash, response FROM request_dedup WHERE session_id=? AND idempotency_key=?;",
            params: [.text(sessionID), .text(idempotencyKey)]
        )
        guard let row = rows.first, case .text(let storedHash) = row[0], case .text(let resp) = row[1] else {
            return nil
        }
        if storedHash != requestHash {
            throw DatabaseError.casConflict(entity: "idempotency:\(idempotencyKey)", expected: 1)
        }
        return resp
    }

    public func storeDedupResponse(sessionID: String, idempotencyKey: String, requestHash: String, responseJSON: String) throws {
        if try lookupDedupResponse(sessionID: sessionID, idempotencyKey: idempotencyKey, requestHash: requestHash) != nil { return }
        try execute(
            "INSERT INTO request_dedup(session_id, idempotency_key, request_hash, response) VALUES(?,?,?,?);",
            params: [.text(sessionID), .text(idempotencyKey), .text(requestHash), .text(responseJSON)]
        )
    }

    // MARK: - Low-level SQLite Helpers

    private static func backupHandle(_ sourceDB: OpaquePointer?, to destURL: URL) throws {
        var destDB: OpaquePointer?
        if sqlite3_open_v2(destURL.path, &destDB, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil) != SQLITE_OK {
            let msg = destDB.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "backup open failed"
            sqlite3_close(destDB)
            throw DatabaseError.openFailed(msg)
        }
        defer { sqlite3_close(destDB) }
        guard let backup = sqlite3_backup_init(destDB, "main", sourceDB, "main") else {
            throw DatabaseError.sqlError(String(cString: sqlite3_errmsg(destDB)))
        }
        defer { sqlite3_backup_finish(backup) }
        let rc = sqlite3_backup_step(backup, -1)
        if rc != SQLITE_DONE {
            throw DatabaseError.sqlError("sqlite3_backup_step failed (\(rc))")
        }
    }

    private static func execRaw(_ db: OpaquePointer?, _ sql: String) throws {
        var errMsg: UnsafeMutablePointer<CChar>?
        let rc = sqlite3_exec(db, sql, nil, nil, &errMsg)
        if rc != SQLITE_OK {
            let msg = errMsg.map { String(cString: $0) } ?? "SQL error (\(rc))"
            sqlite3_free(errMsg)
            throw DatabaseError.sqlError(msg)
        }
    }

    private static func execScript(_ db: OpaquePointer?, _ script: String) throws {
        try execRaw(db, script)
    }

    private static func execParameterized(_ db: OpaquePointer?, _ sql: String, params: [SQLiteValue]) throws {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            throw DatabaseError.sqlError(String(cString: sqlite3_errmsg(db)))
        }
        defer { sqlite3_finalize(stmt) }
        try bind(stmt, params: params)
        let rc = sqlite3_step(stmt)
        if rc != SQLITE_DONE && rc != SQLITE_ROW {
            throw DatabaseError.sqlError(String(cString: sqlite3_errmsg(db)))
        }
    }

    private static func queryScalarInt(_ db: OpaquePointer?, _ sql: String, params: [SQLiteValue] = []) throws -> Int64 {
        let rows = try queryRows(db, sql, params: params)
        guard let first = rows.first?.first else { return 0 }
        if case .int(let v) = first { return v }
        return 0
    }

    static func queryRows(_ db: OpaquePointer?, _ sql: String, params: [SQLiteValue] = []) throws -> [[SQLiteValue]] {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            throw DatabaseError.sqlError(String(cString: sqlite3_errmsg(db)))
        }
        defer { sqlite3_finalize(stmt) }
        try bind(stmt, params: params)
        var rows: [[SQLiteValue]] = []
        let colCount = sqlite3_column_count(stmt)
        while true {
            let rc = sqlite3_step(stmt)
            if rc == SQLITE_DONE { break }
            guard rc == SQLITE_ROW else {
                throw DatabaseError.sqlError(String(cString: sqlite3_errmsg(db)))
            }
            var row: [SQLiteValue] = []
            row.reserveCapacity(Int(colCount))
            for col in 0..<colCount {
                switch sqlite3_column_type(stmt, col) {
                case SQLITE_NULL:
                    row.append(.null)
                case SQLITE_INTEGER:
                    row.append(.int(sqlite3_column_int64(stmt, col)))
                case SQLITE_FLOAT:
                    row.append(.double(sqlite3_column_double(stmt, col)))
                default:
                    let str = sqlite3_column_text(stmt, col).map { String(cString: $0) } ?? ""
                    row.append(.text(str))
                }
            }
            rows.append(row)
        }
        return rows
    }

    private static func bind(_ stmt: OpaquePointer?, params: [SQLiteValue]) throws {
        let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (idx, val) in params.enumerated() {
            let pos = Int32(idx + 1)
            let rc: Int32 = switch val {
            case .null: sqlite3_bind_null(stmt, pos)
            case .int(let i): sqlite3_bind_int64(stmt, pos, i)
            case .double(let d): sqlite3_bind_double(stmt, pos, d)
            case .text(let s): sqlite3_bind_text(stmt, pos, s, -1, SQLITE_TRANSIENT)
            }
            if rc != SQLITE_OK {
                throw DatabaseError.sqlError("sqlite3_bind failed at index \(pos)")
            }
        }
    }
}
