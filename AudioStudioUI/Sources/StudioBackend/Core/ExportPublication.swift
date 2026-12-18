import Darwin
import Foundation

/// A private same-volume stage plus a recovery journal. Only this live owner
/// may roll back an external destination; startup never trusts a path in a journal for deletion.
struct ExportPublication: Sendable {
    let id: String
    let destination: URL
    let directory: URL
    let stage: URL
    let journal: URL
    let projectID: String
    let versionID: String
    private let directoryIdentity: [UInt64]
    private var fileIdentity: [UInt64]?
    private var hash: String?
    private var published = false

    init(destination: URL, database: URL, projectID: String, versionID: String, id: String = UUID().uuidString) throws {
        self.id = id
        guard !id.isEmpty, id.utf8.count <= 128, id.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 95 }) else { throw DatabaseError.invalidMutation("export.invalidId") }
        self.destination = destination.standardizedFileURL
        self.projectID = projectID; self.versionID = versionID
        directory = destination.deletingLastPathComponent().appendingPathComponent(".automix-export-\(id)", isDirectory: true)
        stage = directory.appendingPathComponent("encoded")
        journal = database.deletingLastPathComponent().appendingPathComponent("export-journals/\(id).json")
        guard mkdir(directory.path, 0o700) == 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        do {
            directoryIdentity = try Self.identity(directory, type: .typeDirectory)
            try FileManager.default.createDirectory(at: journal.deletingLastPathComponent(), withIntermediateDirectories: true)
            try writeJournal(phase: "encoding")
        } catch {
            // This directory was exclusively created by mkdir in this initializer.
            try? FileManager.default.removeItem(at: directory)
            throw error
        }
    }

    private static func identity(_ url: URL, type: FileAttributeType) throws -> [UInt64] {
        let values = try FileManager.default.attributesOfItem(atPath: url.path)
        guard values[.type] as? FileAttributeType == type,
              let device = values[.systemNumber] as? NSNumber, let inode = values[.systemFileNumber] as? NSNumber else {
            throw DatabaseError.integrityCheckFailed("export.fileIdentityChanged")
        }
        return [device.uint64Value, inode.uint64Value]
    }

    private func owns(_ url: URL) -> Bool {
        guard let fileIdentity, let hash else { return false }
        return (try? Self.identity(url, type: .typeRegular)) == fileIdentity && (try? CanonicalJSON.sha256Hex(fileAt: url)) == hash
    }

    private func writeJournal(phase: String) throws {
        let value: JSONValue = .object(["id": .string(id), "projectId": .string(projectID), "versionId": .string(versionID),
            "destination": .string(destination.path), "stage": .string(stage.path), "phase": .string(phase),
            "sha256": hash.map(JSONValue.string) ?? .null])
        try Data(try CanonicalJSON.serialize(value.foundation).utf8).write(to: journal, options: .atomic)
        let file = try FileHandle(forWritingTo: journal)
        defer { try? file.close() }
        try file.synchronize()
        let parent = open(journal.deletingLastPathComponent().path, O_RDONLY)
        guard parent >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        defer { close(parent) }
        guard fsync(parent) == 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
    }

    mutating func prepare(_ result: JSONValue, format: String, rate: Int, channels: Int) throws -> JSONValue {
        guard var object = result.object, result["verified"] == .bool(true), result["path"] == .string(stage.path),
              result["format"]?.string?.uppercased() == format.uppercased(), result["sampleRate"]?.integer == Int64(rate),
              result["channels"]?.integer == Int64(channels), let frames = result["frames"]?.integer, frames > 0,
              let expected = result["sha256"]?.string, let bytes = result["bytes"]?.integer,
              let peak = result["postEncodeTPDBTP"]?.number, peak.isFinite,
              (try FileManager.default.attributesOfItem(atPath: stage.path)[.size] as? NSNumber)?.int64Value == bytes,
              try CanonicalJSON.sha256Hex(fileAt: stage) == expected,
              try Self.identity(directory, type: .typeDirectory) == directoryIdentity else {
            throw DatabaseError.integrityCheckFailed("export.invalidEncodedResult")
        }
        hash = expected; fileIdentity = try Self.identity(stage, type: .typeRegular)
        object["path"] = .string(destination.path); object["exportId"] = .string(id)
        try writeJournal(phase: "prepared")
        return .object(object)
    }

    mutating func publish() throws {
        guard owns(stage), try Self.identity(directory, type: .typeDirectory) == directoryIdentity else {
            throw DatabaseError.integrityCheckFailed("export.stagedFileChanged")
        }
        guard renamex_np(stage.path, destination.path, UInt32(RENAME_EXCL)) == 0 else {
            if errno == EEXIST { throw DatabaseError.invalidMutation("export.collisionNeedsVerifiedPolicy") }
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        published = true
        let fd = open(destination.deletingLastPathComponent().path, O_RDONLY)
        guard fd >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        defer { close(fd) }
        guard fsync(fd) == 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        try writeJournal(phase: "published")
    }

    /// Keep any file that changed or became a linked source during the encode.
    func discard(protectedPaths: [String]) throws {
        let paths = protectedPaths.map { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path }
        let sourceUsesDirectory = paths.contains { $0.hasPrefix(directory.resolvingSymlinksInPath().path + "/") }
        var preservedDestination = false
        if published {
            if paths.contains(destination.resolvingSymlinksInPath().path) || !owns(destination) { preservedDestination = FileManager.default.fileExists(atPath: destination.path) }
            else { try FileManager.default.removeItem(at: destination) }
        }
        if !sourceUsesDirectory, (try? Self.identity(directory, type: .typeDirectory)) == directoryIdentity { try FileManager.default.removeItem(at: directory) }
        if !sourceUsesDirectory && !preservedDestination { try FileManager.default.removeItem(at: journal) }
    }

    func didCommit(protectedPaths: [String]) {
        // Once the DB pointer commits, cleanup failure must not turn success into failure.
        try? writeJournal(phase: "committed")
        if !protectedPaths.contains(where: { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path.hasPrefix(directory.resolvingSymlinksInPath().path + "/") }),
           (try? Self.identity(directory, type: .typeDirectory)) == directoryIdentity { try? FileManager.default.removeItem(at: directory) }
        if !FileManager.default.fileExists(atPath: directory.path) { try? FileManager.default.removeItem(at: journal) }
    }
}

struct ExportSourceProtection: Sendable {
    let paths: [String]
    let records: [[SQLiteValue]]
}

extension DatabaseStore {
    private func exportSourceRecords() throws -> [[SQLiteValue]] {
        try query("SELECT id,locator_token,document FROM assets ORDER BY id")
    }

    func exportProtection(security: SecurityBookmarkStore) async throws -> ExportSourceProtection {
        let records = try exportSourceRecords()
        var paths: [String] = []
        for row in records {
            guard case .text(let locator) = row[1], case .text(let raw) = row[2] else { throw DatabaseError.integrityCheckFailed("export.invalidAsset") }
            if let path = try JSONValue.decode(Data(raw.utf8))["path"]?.string { paths.append(path) }
            else if locator.hasPrefix("/") { paths.append(locator) }
            else if let url = await security.resolveURL(token: locator) { paths.append(url.path) }
            else { throw DatabaseError.invalidMutation("export.unresolvedSource") }
        }
        return ExportSourceProtection(paths: paths, records: records)
    }

    func publishExport(_ publication: ExportPublication, protection: ExportSourceProtection) -> (publication: ExportPublication, error: (any Error)?) {
        var current = publication
        do {
            try inTransaction {
                guard try exportSourceRecords() == protection.records else { throw DatabaseError.invalidMutation("export.sourceOwnershipChanged") }
                _ = try scopedVersion(versionID: publication.versionID, projectID: publication.projectID)
                guard !protection.paths.contains(where: { URL(fileURLWithPath:$0).resolvingSymlinksInPath() == publication.destination.resolvingSymlinksInPath() }) else {
                    throw DatabaseError.invalidMutation("export.sourceDestinationConflict")
                }
                try current.publish()
            }
            return (current, nil)
        } catch { return (current, error) }
    }

    func finishExportFiles(_ publication: ExportPublication, protection: ExportSourceProtection, committed: Bool) throws {
        // Revalidate under the write lock: an asset import on another connection
        // cannot commit a new source reference between this check and the unlink.
        try inTransaction {
            guard try exportSourceRecords() == protection.records else { throw DatabaseError.invalidMutation("export.sourceOwnershipChanged") }
            if committed { publication.didCommit(protectedPaths:protection.paths) }
            else { try publication.discard(protectedPaths:protection.paths) }
        }
    }

    func commitExport(_ request: IPCRequestEnvelope, id: String, versionID: String, document: String, response: [String: String]) throws -> IPCResponseEnvelope {
        guard let projectID = request.projectId else { throw DatabaseError.scopeMismatch }
        return try requestTransaction(request) { store in
            _ = try store.scopedVersion(versionID: versionID, projectID: projectID)
            try store.execute(
                "INSERT INTO exports(id,version_id,document) VALUES(?,?,?) ON CONFLICT(id) DO UPDATE SET document=excluded.document",
                params: [.text(id), .text(versionID), .text(document)]
            )
            return response
        }
    }
}


extension DatabaseStore {
    func exportOperationLease(_ request: IPCRequestEnvelope) throws -> PluginHostLease {
        guard let key = request.idempotencyKey else { throw DatabaseError.invalidMutation("export.idempotencyRequired") }
        let identity = try CanonicalJSON.sha256Hex(of: [request.sessionId, key])
        let folder = dbURL.deletingLastPathComponent().appendingPathComponent("export-leases")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let fd = open(folder.appendingPathComponent(identity).path, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw DatabaseError.invalidMutation("export.leaseUnavailable") }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { close(fd); throw DatabaseError.invalidMutation("export.alreadyRunning") }
        return PluginHostLease(fileDescriptor: fd)
    }

    func exportDocument(_ id: String, projectID: String? = nil) throws -> JSONValue {
        guard case .text(let raw) = try query("SELECT e.document FROM exports e JOIN render_versions v ON v.id=e.version_id WHERE e.id=? AND (? IS NULL OR v.project_id=?)", params: [.text(id), projectID.map(SQLiteValue.text) ?? .null, projectID.map(SQLiteValue.text) ?? .null]).first?.first else { throw DatabaseError.scopeMismatch }
        return try JSONValue.decode(Data(raw.utf8))
    }

    func admitExport(_ request: IPCRequestEnvelope, id: String, versionID: String, spec: JSONValue) throws -> IPCResponseEnvelope? {
        try inTransaction {
            guard let projectID = request.projectId, let key = request.idempotencyKey else { throw DatabaseError.scopeMismatch }
            let hash = try request.semanticHash()
            if let cached = try lookupDedupResponse(sessionID: request.sessionId, idempotencyKey: key, requestHash: hash) {
                let response = try JSONDecoder().decode(IPCResponseEnvelope.self, from: Data(cached.utf8))
                return IPCResponseEnvelope(requestId: request.requestId, ok: response.ok, result: response.result, error: response.error)
            }
            _ = try scopedVersion(versionID: versionID, projectID: projectID)
            // A previous process owns the key even if it died before a terminal response.
            let previous = try query("SELECT id,document FROM exports WHERE json_extract(document,'$._operation.session')=? AND json_extract(document,'$._operation.key')=?", params: [.text(request.sessionId), .text(key)])
            if let row = previous.first, case .text(let previousID) = row[0], case .text(let raw) = row[1] {
                let previous = try JSONValue.decode(Data(raw.utf8))
                guard previous["_operation"]?["hash"]?.string == hash else { throw DatabaseError.invalidMutation("export.idempotencyConflict") }
                return try finishExportAttempt(request, id: previousID, error: "export.interrupted")
            }
            guard try query("SELECT id FROM exports WHERE id=?", params: [.text(id)]).isEmpty else { throw DatabaseError.invalidMutation("export.idConflict") }
            var document: [String: JSONValue] = ["exportId": .string(id), "projectId": .string(projectID), "versionId": .string(versionID), "spec": spec,
                "state": .string("queued"), "_operation": .object(["session": .string(request.sessionId), "key": .string(key), "hash": .string(hash)])]
            if let parent = request.nativeExportParentID { document["parentExportId"] = .string(parent) }
            if let token = request.jsonPayload?["confirmationToken"] { document["confirmationToken"] = token }
            try execute("INSERT INTO exports(id,version_id,document) VALUES(?,?,?)", params: [.text(id), .text(versionID), .text(try CanonicalJSON.serialize(JSONValue.object(document).foundation))])
            return nil
        }
    }

    func advanceExport(_ id: String, to state: String) throws {
        try inTransaction {
            let from = try exportDocument(id)["state"]?.string ?? "queued"
            guard from != "cancelled" else { throw DatabaseError.invalidMutation("export.cancelled") }
            try StateMachineEngine().validateV5Transition(axis: "export", from: from, to: state)
            try execute("UPDATE exports SET document=json_set(document,'$.state',?) WHERE id=?", params: [.text(state), .text(id)])
        }
    }

    func cancelExportAttempt(_ request: IPCRequestEnvelope, id: String) throws -> IPCResponseEnvelope {
        try requestTransaction(request) { store in
            let document = try store.exportDocument(id, projectID: request.projectId)
            let state = document["state"]?.string ?? "queued"
            if ["queued", "rendering", "encoding", "verifying"].contains(state) {
                try store.advanceExport(id, to: "cancelled")
                return ["exportId": id, "state": "cancelled", "cancelled": "true"]
            }
            return ["exportId": id, "state": state, "cancelled": state == "cancelled" ? "true" : "false"]
        }
    }

    func finishExportAttempt(_ request: IPCRequestEnvelope, id: String, error: String) throws -> IPCResponseEnvelope {
        try inTransaction {
            let document = try exportDocument(id, projectID: request.projectId)
            let state = document["state"]?.string ?? "queued"
            if !["cancelled", "failed", "completed", "partial"].contains(state) { try advanceExport(id, to: "failed") }
            let cancelled = state == "cancelled"
            try execute("UPDATE exports SET document=json_set(document,'$.error',?) WHERE id=?", params: [.text(cancelled ? "export.cancelled" : error), .text(id)])
            let response = IPCResponseEnvelope.failure(requestId: request.requestId, code: cancelled ? "EXPORT_CANCELLED" : "EXPORT_FAILED", messageKey: cancelled ? "export.cancelled" : error)
            if let key = request.idempotencyKey {
                try storeDedupResponse(sessionID: request.sessionId, idempotencyKey: key, requestHash: request.semanticHash(), responseJSON: String(decoding: JSONEncoder().encode(response), as: UTF8.self))
            }
            return response
        }
    }

    /// No suspension between the cancellation check, exclusive renames and terminal DB commit.
    func publishExportAttempt(_ request: IPCRequestEnvelope, id: String, publications: [ExportPublication], protection: ExportSourceProtection, metadata: JSONValue) -> (publications: [ExportPublication], response: IPCResponseEnvelope?, error: (any Error)?) {
        var owned = publications
        do {
            let response = try inTransaction {
                guard try exportSourceRecords() == protection.records else { throw DatabaseError.invalidMutation("export.sourceOwnershipChanged") }
                guard try exportDocument(id, projectID: request.projectId)["state"] == .string("verifying") else { throw DatabaseError.invalidMutation("export.cancelled") }
                _ = try scopedVersion(versionID: publications[0].versionID, projectID: publications[0].projectID)
                try advanceExport(id, to: "publishing")
                for index in owned.indices {
                    guard !protection.paths.contains(where: { URL(fileURLWithPath:$0).resolvingSymlinksInPath() == owned[index].destination.resolvingSymlinksInPath() }) else { throw DatabaseError.invalidMutation("export.sourceDestinationConflict") }
                    try owned[index].publish()
                }
                let result = metadata.object!.filter { !["files", "spec"].contains($0.key) }.mapValues(\.legacyString)
                let response = IPCResponseEnvelope.success(requestId: request.requestId, result: result)
                try execute("UPDATE exports SET document=json_patch(document,?) WHERE id=?", params: [.text(try CanonicalJSON.serialize(metadata.foundation)), .text(id)])
                if let key = request.idempotencyKey {
                    try storeDedupResponse(sessionID: request.sessionId, idempotencyKey: key, requestHash: request.semanticHash(), responseJSON: String(decoding: JSONEncoder().encode(response), as: UTF8.self))
                }
                return response
            }
            return (owned, response, nil)
        } catch { return (owned, nil, error) }
    }
}

extension ProcessingExportCoordinator {
    func exportVerifiedVersion(_ request: IPCRequestEnvelope, router: IPCCommandRouter) async throws -> IPCResponseEnvelope {
        let storageLease = try await db.acquireStorageLease()
        defer { storageLease.closeOnce() }
        let operationLease = try await db.exportOperationLease(request)
        defer { operationLease.closeOnce() }
        guard let projectID = request.projectId, let versionID = request.payload["versionId"],
              let spec = request.jsonPayload?["spec"], spec["versionId"] == .string(versionID),
              let types = spec["outputTypes"]?.array?.compactMap(\.string), !types.isEmpty,
              let token = spec["destinationToken"]?.string, let name = spec["filename"]?.string,
              !name.isEmpty, ![".", ".."].contains(name), !name.contains("/"), !name.contains("\\"), !name.contains("\0"),
              let format = spec["format"]?.string, let rate = spec["rate"]?.integer, let channels = spec["channels"]?.integer else {
            throw DatabaseError.invalidMutation("export.invalidDestinationOrSpec")
        }
        let id = request.payload["exportId"] ?? UUID().uuidString
        if let cached = try await db.admitExport(request, id: id, versionID: versionID, spec: spec) { return cached }
        let exportBridge = bridge.independentWorkerSession()
        activeExportBridges[id] = exportBridge
        defer { activeExportBridges.removeValue(forKey: id) }
        var publications: [ExportPublication] = []
        do {
            try await db.advanceExport(id, to: "rendering")
            let expanded = try await verifiedExportSources(versionID: versionID, projectID: projectID, outputTypes: types, reviewToken: request.payload["confirmationToken"], reviewStore: router.securityStore)
            let sources = try await db.exportProtection(security: router.securityStore).paths
            let base = URL(fileURLWithPath: name)
            var prepared: [JSONValue] = []
            try await db.advanceExport(id, to: "encoding")
            for item in expanded {
                // Check cancellation before every sibling encode, including after an await.
                guard try await db.exportDocument(id)["state"] == .string("encoding") else { throw DatabaseError.invalidMutation("export.cancelled") }
                let suffix = item.artifactType.hasPrefix("stem_") ? String(item.artifactType.dropFirst(5)) : item.artifactType
                let childName = expanded.count == 1 ? name : "\(base.deletingPathExtension().lastPathComponent)_\(suffix).\(base.pathExtension.isEmpty ? format : base.pathExtension)"
                guard let destination = await router.securityStore.resolveExportDestination(token: token, filename: childName) else { throw DatabaseError.invalidMutation(expanded.count == 1 ? "export.invalidDestinationOrSpec" : "export.directoryTokenRequiredForMultiStem") }
                guard !FileManager.default.fileExists(atPath: destination.path) else { throw DatabaseError.invalidMutation("export.collisionNeedsVerifiedPolicy") }
                guard !sources.contains(where: { URL(fileURLWithPath:$0).resolvingSymlinksInPath() == destination.resolvingSymlinksInPath() }) else { throw DatabaseError.invalidMutation("export.sourceDestinationConflict") }
                var publication = try ExportPublication(destination: destination, database: db.dbURL, projectID: projectID, versionID: versionID, id: expanded.count == 1 ? id : UUID().uuidString)
                let index = publications.count
                publications.append(publication)
                let payload: [String: JSONValue] = ["op": .string("export.run"), "inputPath": .string(item.path), "expectedInputHash": .string(item.sha256), "destPath": .string(publication.stage.path),
                    "format": .string(format.uppercased()), "sampleRate": .integer(rate), "bitDepth": spec["bitDepth"] ?? .integer(24), "channels": .integer(channels),
                    "bitrateKbps": spec["bitrateKbps"] ?? .integer(format == "aac" ? 256 : 320), "tpMaxDB": .integer(-1), "sourcePaths": .array(sources.map(JSONValue.string))]
                let encoded = try JSONValue.decode(await exportBridge.callWorkerData(jsonData: JSONEncoder().encode(JSONValue.object(payload)), timeoutSeconds: 60))
                guard encoded["ok"] == .bool(true), let result = encoded["export"] else { throw DatabaseError.invalidMutation(encoded["error"]?.string ?? "export.failed") }
                var file = try publication.prepare(result, format: format, rate: Int(rate), channels: Int(channels)).object ?? [:]
                file["artifactType"] = .string(item.artifactType)
                prepared.append(.object(file)); publications[index] = publication
            }
            await exportBridge.stopWorker()
            try await db.advanceExport(id, to: "verifying")
            _ = try await verifiedExportSources(versionID: versionID, projectID: projectID, outputTypes: types, reviewToken: request.payload["confirmationToken"], reviewStore: router.securityStore)
            let protection = try await db.exportProtection(security: router.securityStore)
            var metadata = prepared[0].object ?? [:]
            metadata["exportId"] = .string(id); metadata["state"] = .string("completed")
            metadata["projectId"] = .string(projectID); metadata["versionId"] = .string(versionID)
            metadata["spec"] = spec; metadata["files"] = .array(prepared); metadata["exportedCount"] = .integer(Int64(prepared.count))
            let publication = await db.publishExportAttempt(request, id: id, publications: publications, protection: protection, metadata: .object(metadata))
            publications = publication.publications
            if let error = publication.error { throw error }
            guard let response = publication.response else { throw DatabaseError.invalidMutation("export.failed") }
            for item in publications { try? await db.finishExportFiles(item, protection: protection, committed: true) }
            return response
        } catch {
            await exportBridge.stopWorker()
            if let protection = try? await db.exportProtection(security: router.securityStore) {
                for item in publications { try? await db.finishExportFiles(item, protection: protection, committed: false) }
            }
            return try await db.finishExportAttempt(request, id: id, error: String(describing: error).contains("export.") ? error.localizedDescription : "export.failed")
        }
    }
}

extension DatabaseStore {
    /// Reconcile bounded DB-owned attempts. Preserve all external files/journals for diagnosis;
    /// startup never re-encodes or unlinks a path supplied by a journal.
    func recoverInterruptedExports() throws {
        let rows = try query("""
            SELECT e.id,e.document FROM exports e
            WHERE json_extract(e.document,'$._operation.key') IS NOT NULL
              AND json_extract(e.document,'$.state') NOT IN ('completed','partial','failed')
              AND NOT (json_extract(e.document,'$.state')='cancelled' AND EXISTS (
                SELECT 1 FROM request_dedup d
                WHERE d.session_id=json_extract(e.document,'$._operation.session')
                  AND d.idempotency_key=json_extract(e.document,'$._operation.key')
                  AND d.request_hash=json_extract(e.document,'$._operation.hash')))
            ORDER BY e.rowid LIMIT 1000
            """)
        for row in rows {
            guard case .text(let id) = row[0], case .text(let raw) = row[1], let doc = try? JSONValue.decode(Data(raw.utf8)),
                  let session = doc["_operation"]?["session"]?.string, let key = doc["_operation"]?["key"]?.string, let hash = doc["_operation"]?["hash"]?.string else { continue }
            let request = IPCRequestEnvelope(sessionId: session, command: "export.start", idempotencyKey: key)
            guard let lease = try? exportOperationLease(request) else { continue }
            defer { lease.closeOnce() }
            try inTransaction {
                let current = try exportDocument(id)
                guard !["completed", "partial", "failed"].contains(current["state"]?.string ?? "") else { return }
                let cancelled = current["state"] == .string("cancelled")
                if !cancelled { try advanceExport(id, to: "failed") }
                let message = cancelled ? "export.cancelled" : "export.interrupted"
                let response = IPCResponseEnvelope.failure(requestId: UUID().uuidString, code: cancelled ? "EXPORT_CANCELLED" : "EXPORT_FAILED", messageKey: message)
                try execute("UPDATE exports SET document=json_set(document,'$.error',?) WHERE id=?", params:[.text(message),.text(id)])
                try storeDedupResponse(sessionID: session, idempotencyKey: key, requestHash: hash, responseJSON: String(decoding:JSONEncoder().encode(response),as:UTF8.self))
            }
        }
        var cursor: Int64 = 0
        while true {
            let pending = try query("""
                SELECT rowid,id FROM jobs WHERE rowid>? AND state IN ('completed','partial') AND (
                    json_extract(document,'$.outputExport.state')='queued' OR (
                        json_type(document,'$.outputExport') IS NULL AND json_extract(document,'$.publication')='committed'
                        AND json_extract(document,'$.outputRequirements.enabled')=1))
                ORDER BY rowid LIMIT 1000
                """, params:[.int(cursor)])
            guard !pending.isEmpty else { break }
            for row in pending {
                guard case .int(let rowID) = row[0], case .text(let jobID) = row[1] else { continue }
                cursor = rowID
                do { try recoverQueuedAutoExport(jobID: jobID) }
                catch DatabaseError.scopeMismatch { NSLog("Auto-export recovery scope mismatch: %@", jobID) }
                catch DatabaseError.invalidMutation(let reason) { NSLog("Auto-export recovery skipped %@: %@", jobID, reason) }
                catch DatabaseError.casConflict(let entity, _) { NSLog("Auto-export recovery conflict %@: %@", jobID, entity) }
            }
        }
    }

    private func recoverQueuedAutoExport(jobID: String) throws {
        let key = "auto-export-" + jobID, exportID = "auto-" + jobID
        let lockRequest = IPCRequestEnvelope(command:"export.start",idempotencyKey:key)
        guard let lease = try? exportOperationLease(lockRequest) else { return }
        defer { lease.closeOnce() }
        try inTransaction {
            let job = try renderJob(jobID), output = job.document["outputExport"]
            guard ["completed","partial"].contains(job.state),
                  output?["state"] == .string("queued") || (output == nil && job.document["publication"] == .string("committed")) else { return }
            guard job.document["outputRequirements"]?["enabled"] == .bool(true),
                  let pid = job.document["spec"]?["projectId"]?.string,
                  let versionID = job.document["versionId"]?.string,
                  output == nil || (output?["exportId"] == .string(exportID) && output?["versionId"] == .string(versionID)),
                  var spec = job.document["outputRequirements"]?["spec"]?.object,
                  !(try query("SELECT v.id FROM render_versions v JOIN snapshots s ON s.hash=v.snapshot_hash WHERE v.id=? AND v.project_id=? AND v.snapshot_hash=? AND s.project_id=?",params:[.text(versionID),.text(pid),.text(job.snapshotHash),.text(pid)])).isEmpty else { throw DatabaseError.scopeMismatch }
            spec["versionId"] = .string(versionID)
            let request = IPCRequestEnvelope(command:"export.start",projectId:pid,idempotencyKey:key,
                jsonPayload:["exportId":.string(exportID),"versionId":.string(versionID),"spec":.object(spec)])
            let hash = try request.semanticHash()
            let cached = try lookupDedupResponse(sessionID:request.sessionId,idempotencyKey:key,requestHash:hash)
            let exists = !(try query("SELECT id FROM exports WHERE id=?",params:[.text(exportID)])).isEmpty
            if !exists {
                guard cached == nil else { throw DatabaseError.invalidMutation("export.idempotencyConflict") }
                guard try admitExport(request,id:exportID,versionID:versionID,spec:.object(spec)) == nil else {
                    throw DatabaseError.invalidMutation("export.idempotencyConflict")
                }
            }
            var document = try exportDocument(exportID,projectID:pid)
            guard document["versionId"] == .string(versionID), document["spec"] == .object(spec),
                  document["_operation"]?["session"] == .string(request.sessionId),
                  document["_operation"]?["key"] == .string(key), document["_operation"]?["hash"] == .string(hash) else {
                throw DatabaseError.invalidMutation("export.idempotencyConflict")
            }
            if !["completed","partial","cancelled","failed"].contains(document["state"]?.string ?? "") {
                guard cached == nil else { throw DatabaseError.invalidMutation("export.idempotencyConflict") }
                _ = try finishExportAttempt(request,id:exportID,error:"export.interrupted")
                document = try exportDocument(exportID,projectID:pid)
            }
            let operation: JSONValue = .object(["exportId":.string(exportID),"versionId":.string(versionID),
                "state":document["state"] ?? .string("failed"),"error":document["error"] ?? .null])
            try execute("UPDATE jobs SET document=json_set(document,'$.outputExport',json(?)) WHERE id=?",params:[.text(try CanonicalJSON.serialize(operation.foundation)),.text(jobID)])
        }
    }
}

extension DatabaseStore {
    func claimQueuedAutoExport(jobID: String, versionID: String) throws -> JSONValue? {
        try inTransaction {
            let job = try renderJob(jobID)
            guard ["completed","partial"].contains(job.state), job.document["versionId"] == .string(versionID),
                  job.document["outputRequirements"]?["enabled"] == .bool(true), job.document["outputExport"] == nil,
                  let spec = job.document["outputRequirements"]?["spec"]?.object else { return nil }
            let operation: JSONValue = .object(["state":.string("queued"),"exportId":.string("auto-" + jobID),"versionId":.string(versionID)])
            try execute("UPDATE jobs SET document=json_set(document,'$.outputExport',json(?)) WHERE id=?",params:[.text(try CanonicalJSON.serialize(operation.foundation)),.text(jobID)])
            return .object(spec)
        }
    }
    func recordQueuedAutoExport(jobID: String, response: IPCResponseEnvelope) throws {
        let state = response.ok ? "completed" : (response.error?.code == "EXPORT_CANCELLED" ? "cancelled" : "failed")
        try execute("UPDATE jobs SET document=json_set(document,'$.outputExport.state',?,'$.outputExport.error',?) WHERE id=?",params:[.text(state),(response.error?.messageKey).map(SQLiteValue.text) ?? .null,.text(jobID)])
    }
}

extension ProcessingExportCoordinator {
    func performQueuedAutoExport(job: RenderJobRecord, versionID: String) async {
        guard let router = exportRouter, let pid = job.document["spec"]?["projectId"]?.string else { return }
        do {
            guard var spec = try await db.claimQueuedAutoExport(jobID:job.id,versionID:versionID)?.object else { return }
            spec["versionId"] = .string(versionID)
            let request = IPCRequestEnvelope(command:"export.start",projectId:pid,idempotencyKey:"auto-export-" + job.id,jsonPayload:["exportId":.string("auto-" + job.id),"versionId":.string(versionID),"spec":.object(spec)])
            let response = await router.dispatch(request)
            try await db.recordQueuedAutoExport(jobID:job.id,response:response)
        } catch {
            try? await db.recordQueuedAutoExport(jobID:job.id,response:.failure(requestId:UUID().uuidString,code:"EXPORT_FAILED",messageKey:"export.failed"))
        }
    }
}
