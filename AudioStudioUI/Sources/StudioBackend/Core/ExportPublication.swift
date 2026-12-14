import Darwin
import Foundation

/// A private same-volume stage plus a recovery journal. Only this live owner
/// may roll back an external destination; startup never trusts a path in a journal for deletion.
struct ExportPublication: Sendable {
    let id = UUID().uuidString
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

    init(destination: URL, database: URL, projectID: String, versionID: String) throws {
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

extension ProcessingExportCoordinator {
    func exportVerifiedVersion(_ request: IPCRequestEnvelope, router: IPCCommandRouter) async throws -> IPCResponseEnvelope {
        guard let projectID = request.projectId, let versionID = request.payload["versionId"],
              let spec = request.jsonPayload?["spec"], spec["versionId"] == .string(versionID),
              let types = spec["outputTypes"]?.array?.compactMap(\.string), !types.isEmpty,
              let token = spec["destinationToken"]?.string, let name = spec["filename"]?.string,
              !name.isEmpty, ![".", ".."].contains(name), !name.contains("/"), !name.contains("\\"), !name.contains("\0"),
              let format = spec["format"]?.string, let rate = spec["rate"]?.integer, let channels = spec["channels"]?.integer else {
            throw DatabaseError.invalidMutation("export.invalidDestinationOrSpec")
        }
        let expanded = try await verifiedExportSources(
            versionID: versionID,
            projectID: projectID,
            outputTypes: types,
            reviewToken: request.payload["confirmationToken"],
            reviewStore: router.securityStore
        )
        let sources = try await db.exportProtection(security: router.securityStore).paths

        // Single-file export path (preserves file-token and directory-token behavior identically)
        if expanded.count == 1 {
            guard let destination = await router.securityStore.resolveExportDestination(token: token, filename: name) else {
                throw DatabaseError.invalidMutation("export.invalidDestinationOrSpec")
            }
            let selected = expanded[0]
            guard !FileManager.default.fileExists(atPath: destination.path) else { throw DatabaseError.invalidMutation("export.collisionNeedsVerifiedPolicy") }
            guard !sources.contains(where: { URL(fileURLWithPath: $0).resolvingSymlinksInPath() == destination.resolvingSymlinksInPath() }) else {
                throw DatabaseError.invalidMutation("export.sourceDestinationConflict")
            }
            var publication = try ExportPublication(destination: destination, database: db.dbURL, projectID: projectID, versionID: versionID)
            let exportBridge = bridge.independentWorkerSession()
            activeExportBridges[publication.id] = exportBridge
            defer { activeExportBridges.removeValue(forKey: publication.id) }
            do {
                let payload: [String: JSONValue] = ["op": .string("export.run"), "inputPath": .string(selected.path), "expectedInputHash": .string(selected.sha256),
                    "destPath": .string(publication.stage.path), "format": .string(format.uppercased()), "sampleRate": .integer(rate),
                    "bitDepth": spec["bitDepth"] ?? .integer(24), "channels": .integer(channels),
                    "bitrateKbps": spec["bitrateKbps"] ?? .integer(format == "aac" ? 256 : 320), "tpMaxDB": .integer(-1),
                    "sourcePaths": .array(sources.map(JSONValue.string))]
                let encoded = try JSONValue.decode(await exportBridge.callWorkerData(jsonData: JSONEncoder().encode(JSONValue.object(payload)), timeoutSeconds: 60))
                await exportBridge.stopWorker()
                guard encoded["ok"] == .bool(true), let result = encoded["export"] else { throw DatabaseError.invalidMutation(encoded["error"]?.string ?? "export.failed") }
                var metaObj = try publication.prepare(result, format: format, rate: Int(rate), channels: Int(channels)).object ?? [:]
                metaObj["state"] = .string("completed")
                metaObj["projectId"] = .string(projectID)
                metaObj["versionId"] = .string(versionID)
                metaObj["spec"] = spec
                if let reviewTok = request.payload["confirmationToken"] {
                    metaObj["confirmationToken"] = .string(reviewTok)
                }
                let metadata: JSONValue = .object(metaObj)
                _ = try await verifiedExportSources(versionID: versionID, projectID: projectID, outputTypes: types, reviewToken: request.payload["confirmationToken"], reviewStore: router.securityStore)
                let protection = try await db.exportProtection(security: router.securityStore)
                let moved = await db.publishExport(publication, protection: protection)
                publication = moved.publication
                if let error = moved.error { throw error }
                let response = try await db.commitExport(request, id: publication.id, versionID: versionID,
                    document: CanonicalJSON.serialize(metadata.foundation), response: metaObj.filter { $0.key != "spec" }.mapValues(\.legacyString))
                if let protected = try? await db.exportProtection(security: router.securityStore) {
                    try? await db.finishExportFiles(publication, protection: protected, committed: response.result?["exportId"] == publication.id)
                }
                return response
            } catch {
                await exportBridge.stopWorker()
                if let protected = try? await db.exportProtection(security: router.securityStore) { try? await db.finishExportFiles(publication, protection: protected, committed: false) }
                throw error
            }
        }

        // Multi-stem atomic export path (strictly requires directory-token so every sibling filename resolves cleanly)
        let baseURL = URL(fileURLWithPath: name)
        let ext = baseURL.pathExtension.isEmpty ? format : baseURL.pathExtension
        let stemBase = baseURL.deletingPathExtension().lastPathComponent
        var targets: [(source: (outputType: String, artifactType: String, path: String, sha256: String), destination: URL)] = []
        for item in expanded {
            let suffix = item.artifactType.hasPrefix("stem_") ? String(item.artifactType.dropFirst("stem_".count)) : item.artifactType
            let childName = "\(stemBase)_\(suffix).\(ext)"
            guard let childDest = await router.securityStore.resolveExportDestination(token: token, filename: childName) else {
                throw DatabaseError.invalidMutation("export.directoryTokenRequiredForMultiStem")
            }
            guard !FileManager.default.fileExists(atPath: childDest.path) else {
                throw DatabaseError.invalidMutation("export.collisionNeedsVerifiedPolicy")
            }
            guard !sources.contains(where: { URL(fileURLWithPath: $0).resolvingSymlinksInPath() == childDest.resolvingSymlinksInPath() }) else {
                throw DatabaseError.invalidMutation("export.sourceDestinationConflict")
            }
            targets.append((item, childDest))
        }

        var publications: [ExportPublication] = []
        var preparedFiles: [JSONValue] = []
        do {
            for target in targets {
                var pub = try ExportPublication(destination: target.destination, database: db.dbURL, projectID: projectID, versionID: versionID)
                let pubIdx = publications.count
                publications.append(pub)
                let payload: [String: JSONValue] = ["op": .string("export.run"), "inputPath": .string(target.source.path), "expectedInputHash": .string(target.source.sha256),
                    "destPath": .string(pub.stage.path), "format": .string(format.uppercased()), "sampleRate": .integer(rate),
                    "bitDepth": spec["bitDepth"] ?? .integer(24), "channels": .integer(channels),
                    "bitrateKbps": spec["bitrateKbps"] ?? .integer(format == "aac" ? 256 : 320), "tpMaxDB": .integer(-1),
                    "sourcePaths": .array(sources.map(JSONValue.string))]
                let encoded = try JSONValue.decode(await bridge.callWorkerData(jsonData: JSONEncoder().encode(JSONValue.object(payload)), timeoutSeconds: 60))
                guard encoded["ok"] == .bool(true), let result = encoded["export"] else {
                    throw DatabaseError.invalidMutation(encoded["error"]?.string ?? "export.failed")
                }
                var fileMeta = try pub.prepare(result, format: format, rate: Int(rate), channels: Int(channels)).object ?? [:]
                fileMeta["artifactType"] = .string(target.source.artifactType)
                preparedFiles.append(.object(fileMeta))
                publications[pubIdx] = pub
            }
            _ = try await verifiedExportSources(versionID: versionID, projectID: projectID, outputTypes: types, reviewToken: request.payload["confirmationToken"], reviewStore: router.securityStore)
            let protection = try await db.exportProtection(security: router.securityStore)
            for idx in publications.indices {
                let moved = await db.publishExport(publications[idx], protection: protection)
                publications[idx] = moved.publication
                if let error = moved.error { throw error }
            }
            let primaryID = publications[0].id
            var metaObj = preparedFiles[0].object ?? [:]
            metaObj["exportId"] = .string(primaryID)
            metaObj["state"] = .string("completed")
            metaObj["projectId"] = .string(projectID)
            metaObj["versionId"] = .string(versionID)
            metaObj["spec"] = spec
            metaObj["files"] = .array(preparedFiles)
            metaObj["exportedCount"] = .integer(Int64(preparedFiles.count))
            if let reviewTok = request.payload["confirmationToken"] {
                metaObj["confirmationToken"] = .string(reviewTok)
            }
            let metadata: JSONValue = .object(metaObj)
            let responseDict = metaObj.filter { $0.key != "spec" && $0.key != "files" }.mapValues(\.legacyString)
            let response = try await db.commitExport(request, id: primaryID, versionID: versionID,
                document: CanonicalJSON.serialize(metadata.foundation), response: responseDict)
            let committed = response.result?["exportId"] == primaryID
            if let protected = try? await db.exportProtection(security: router.securityStore) {
                for pub in publications {
                    try? await db.finishExportFiles(pub, protection: protected, committed: committed)
                }
            }
            return response
        } catch {
            if let protected = try? await db.exportProtection(security: router.securityStore) {
                for pub in publications {
                    try? await db.finishExportFiles(pub, protection: protected, committed: false)
                }
            }
            throw error
        }
    }
}
