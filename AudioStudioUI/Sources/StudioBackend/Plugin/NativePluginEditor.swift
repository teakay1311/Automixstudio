import Foundation
import CryptoKit
import Darwin

private final class NativeEditorPublication: @unchecked Sendable {
    private let lock = NSLock()
    private var file: URL?
    func record(_ url: URL) { lock.withLock { file = url } }
    var createdFile: URL? { lock.withLock { file } }
}

final class PluginHostLease: @unchecked Sendable, Equatable {
    static func == (lhs: PluginHostLease, rhs: PluginHostLease) -> Bool { lhs === rhs }
    private let lock = NSLock()
    private var handle: FileHandle?
    private var storageLease: PluginHostLease?

    init(fileDescriptor: Int32, storageLease: PluginHostLease? = nil) {
        self.handle = FileHandle(fileDescriptor: fileDescriptor, closeOnDealloc: true)
        self.storageLease = storageLease
    }

    func closeOnce() {
        let taken: (FileHandle?, PluginHostLease?) = lock.withLock {
            let current = handle
            let storage = storageLease
            handle = nil
            storageLease = nil
            return (current, storage)
        }
        try? taken.0?.close()
        taken.1?.closeOnce()
    }

    func close() throws {
        closeOnce()
    }

    deinit {
        closeOnce()
    }
}

struct NativeEditorInputs: Sendable {
    let projectID: String
    let effectID: String
    let revision: Int
    let effectHash: String
    let installationID: String
    let fingerprint: String
    let path: String
    let format: String
    let nativeID: String
    let sampleRate: Int
    let channels: Int
    let pin: JSONValue
    let state: Data?
    let lease: PluginHostLease
}

struct NativePluginEditorSession: Sendable {
    let inputs: NativeEditorInputs
    let worker: WorkerSupervisor
    let baselineState: Data
    let baselineParams: [String: Double]
}

enum PluginBundleFingerprint {
    struct Measurement: Sendable {
        let hash: String
        let identity: [String: [Int64]]
        func isCurrent(_ url: URL) throws -> Bool { try identity == PluginBundleFingerprint.identity(url) }
    }

    private static func identity(_ url: URL) throws -> [String: [Int64]] {
        var result: [String: [Int64]] = [:]
        func stamp(_ file: URL) throws -> [Int64] {
            var value = stat()
            guard lstat(file.path, &value) == 0 else { throw DatabaseError.invalidMutation("plugin.bundleUnreadable") }
            return [Int64(value.st_dev), Int64(bitPattern: UInt64(value.st_ino)), value.st_size,
                    Int64(value.st_mtimespec.tv_sec), Int64(value.st_mtimespec.tv_nsec),
                    Int64(value.st_ctimespec.tv_sec), Int64(value.st_ctimespec.tv_nsec)]
        }
        func walk(_ file: URL) throws {
            let values = try file.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            result[file.path] = try stamp(file) + stamp(file.resolvingSymlinksInPath())
            if values.isDirectory == true && values.isSymbolicLink != true {
                for child in try FileManager.default.contentsOfDirectory(at: file, includingPropertiesForKeys: nil) { try walk(child) }
            }
        }
        try walk(url)
        return result
    }

    static func measure(_ url: URL) throws -> Measurement {
        let before = try identity(url), hash = try hash(url)
        guard try identity(url) == before else { throw DatabaseError.invalidMutation("plugin.bundleChangedDuringHash") }
        return Measurement(hash: hash, identity: before)
    }

    /// Matches Python bundle_sha256: files in each directory first, then sorted subdirectories.
    static func hash(_ url: URL) throws -> String {
        var hash = SHA256()
        func addFile(_ file: URL) throws {
            let handle = try FileHandle(forReadingFrom: file)
            defer { try? handle.close() }
            while let bytes = try handle.read(upToCount: 1_048_576), !bytes.isEmpty { hash.update(data: bytes) }
        }
        func walk(_ folder: URL, prefix: String) throws {
            let entries = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isSymbolicLinkKey]).sorted { $0.lastPathComponent < $1.lastPathComponent }
            var directories: [URL] = []
            for file in entries {
                var isDirectory: ObjCBool = false
                guard FileManager.default.fileExists(atPath: file.path, isDirectory: &isDirectory) else { throw DatabaseError.invalidMutation("plugin.bundleUnreadable") }
                if isDirectory.boolValue { directories.append(file); continue }
                hash.update(data: Data((prefix + file.lastPathComponent).utf8))
                try addFile(file)
            }
            for folder in directories where (try folder.resourceValues(forKeys: [.isSymbolicLinkKey])).isSymbolicLink != true {
                try walk(folder, prefix: prefix + folder.lastPathComponent + "/")
            }
        }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) else { throw DatabaseError.invalidMutation("plugin.bundleUnreadable") }
        if isDirectory.boolValue { try walk(url, prefix: "") } else { try addFile(url) }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

extension DatabaseStore {
    /// Keep this lock inode. FD lifetime spans the worker operation; a crash releases the lease.
    private func openPluginHostLease() throws -> PluginHostLease {
        let storage = try acquireStorageLease()
        let descriptor = Darwin.open(dbURL.appendingPathExtension("plugin-host.lock").path, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard descriptor >= 0 else { throw DatabaseError.invalidMutation("plugin.hostLockUnavailable") }
        guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else { close(descriptor); throw DatabaseError.invalidMutation("plugin.hostBusy") }
        return PluginHostLease(fileDescriptor: descriptor, storageLease: storage)
    }

    func pluginHostIsBusy() throws -> Bool {
        do { let lease = try openPluginHostLease(); lease.closeOnce(); return false }
        catch DatabaseError.invalidMutation("plugin.hostBusy") { return true }
    }

    func acquirePluginHostLease(excludingJob: String? = nil) throws -> PluginHostLease {
        try inTransaction {
            guard try query("SELECT 1 FROM jobs WHERE state IN ('preflight','running','pausing','cancelling') LIMIT 1").isEmpty,
                  try query("SELECT 1 FROM plugin_scan_jobs WHERE state IN ('running','pause_requested','cancel_requested') AND (? IS NULL OR job_id<>?) LIMIT 1", params: [excludingJob.map(SQLiteValue.text) ?? .null, excludingJob.map(SQLiteValue.text) ?? .null]).isEmpty else {
                throw DatabaseError.invalidMutation("plugin.hostBusy")
            }
            return try openPluginHostLease()
        }
    }

    func captureNativeEditor(_ request: IPCRequestEnvelope) async throws -> NativeEditorInputs {
        guard let projectID = request.projectId, let revision = request.expectedRevision, let effectID = request.payload["effectId"] else { throw DatabaseError.scopeMismatch }
        let lease = try acquirePluginHostLease()
        let locations = try query("SELECT i.locator_token FROM effects e JOIN plugin_effect_pins p ON p.effect_id=e.id JOIN plugin_installations i ON i.installation_id=p.installation_id WHERE e.id=? AND e.project_id=?", params: [.text(effectID), .text(projectID)])
        guard case .text(let measuredPath) = locations.first?.first else { throw DatabaseError.scopeMismatch }
        let measured = try await Task.detached(priority: .utility) { try PluginBundleFingerprint.measure(URL(fileURLWithPath: measuredPath)) }.value
        try Task.checkCancellation()
        return try inTransaction {
            let rows = try query("""
                SELECT p.revision,p.sample_rate,e.document,ep.installation_id,ep.state_artifact_id,
                       i.fingerprint,i.locator_token,c.format,i.availability,i.quarantined,i.policy,i.support,a.document,c.native_id
                FROM effects e JOIN projects p ON p.id=e.project_id JOIN plugin_effect_pins ep ON ep.effect_id=e.id
                JOIN plugin_installations i ON i.installation_id=ep.installation_id JOIN plugin_catalog c ON c.plugin_id=i.plugin_id
                LEFT JOIN tracks t ON t.id=e.target_track_id LEFT JOIN assets a ON a.id=t.asset_id
                WHERE e.id=? AND e.project_id=?
                """, params: [.text(effectID), .text(projectID)])
            guard let row = rows.first, row.count == 14, case .int(let actual) = row[0], case .int(let rate) = row[1], case .text(let raw) = row[2],
                  case .text(let installation) = row[3], case .text(let fingerprint) = row[5], case .text(let path) = row[6], case .text(let format) = row[7], case .text(let nativeID) = row[13] else { throw DatabaseError.scopeMismatch }
            guard actual == revision else { throw DatabaseError.casConflict(entity: "project:\(projectID)", expected: revision) }
            guard row[8] == .text("present"), row[9] == .int(0), row[10] != .text("disabled"), row[11] != .text("incompatible") else { throw DatabaseError.invalidMutation("plugin.unavailable") }
            let effect = try JSONValue.decode(Data(raw.utf8))
            let state = try ExternalPluginEffectState.read(effect)
            guard let pin = state["pluginPin"], pin["installationId"]?.string == installation, pin["fingerprint"]?.string == fingerprint, pin["format"]?.string == format else { throw DatabaseError.invalidMutation("plugin.pinMismatch") }
            guard path == measuredPath, measured.hash == fingerprint, try measured.isCurrent(URL(fileURLWithPath: path)) else { throw DatabaseError.invalidMutation("plugin.fingerprintMismatch") }
            var stateData: Data?
            if let artifactID = pin["stateArtifactId"]?.string {
                guard row[4] == .text(artifactID), let expected = pin["stateHash"]?.string else { throw DatabaseError.invalidMutation("plugin.statePinMismatch") }
                let artifacts = try query("SELECT relative_path,sha256,kind,state FROM artifacts WHERE id=?", params: [.text(artifactID)])
                guard let artifact = artifacts.first, case .text(let relative) = artifact[0], artifact[1] == .text(expected), artifact[2] == .text("plugin_state"), artifact[3] == .text("ready"),
                      !relative.hasPrefix("/"), !relative.split(separator: "/").contains("..") else { throw DatabaseError.invalidMutation("plugin.statePinMismatch") }
                let root = artifactsRootURL(), file = root.appendingPathComponent(relative)
                guard file.resolvingSymlinksInPath().path == file.path, file.path.hasPrefix(root.path + "/") else { throw DatabaseError.invalidMutation("plugin.statePathInvalid") }
                let handle = try FileHandle(forReadingFrom: file)
                defer { try? handle.close() }
                let data = try handle.read(upToCount: 16_777_217) ?? Data()
                guard data.count <= 16_777_216, CanonicalJSON.sha256Hex(data: data) == expected else { throw DatabaseError.invalidMutation("plugin.stateHashMismatch") }
                stateData = data
            } else if row[4] != .null { throw DatabaseError.invalidMutation("plugin.statePinMismatch") }
            var channels = 2
            if case .text(let asset) = row[12], let value = try JSONValue.decode(Data(asset.utf8))["channels"]?.integer, [1, 2].contains(value) { channels = Int(value) }
            return NativeEditorInputs(projectID: projectID, effectID: effectID, revision: revision, effectHash: CanonicalJSON.sha256Hex(data: Data(raw.utf8)),
                installationID: installation, fingerprint: fingerprint, path: path, format: format, nativeID: nativeID, sampleRate: Int(rate), channels: channels,
                pin: pin, state: stateData, lease: lease)
        }
    }

    func commitNativeEditor(_ request: IPCRequestEnvelope, inputs: NativeEditorInputs, state: Data, parameters: [String: Double]) async throws -> IPCResponseEnvelope {
        let publication = NativeEditorPublication()
        let hash = CanonicalJSON.sha256Hex(data: state), relative = "plugin-states/\(CanonicalJSON.sha256Hex(data: state)).bin"
        guard request.projectId == inputs.projectID, request.expectedRevision == inputs.revision else { throw DatabaseError.casConflict(entity: "project:\(inputs.projectID)", expected: inputs.revision) }
        let file = artifactsRootURL().appendingPathComponent(relative)
        do {
            let measured = try await Task.detached(priority: .utility) {
                let measured = try PluginBundleFingerprint.measure(URL(fileURLWithPath: inputs.path))
                guard measured.hash == inputs.fingerprint else { throw DatabaseError.invalidMutation("plugin.fingerprintMismatch") }
                try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                guard file.resolvingSymlinksInPath().path == file.path else { throw DatabaseError.invalidMutation("plugin.statePathInvalid") }
                if FileManager.default.fileExists(atPath: file.path) {
                    guard try CanonicalJSON.sha256Hex(fileAt: file) == hash else { throw DatabaseError.invalidMutation("plugin.stateHashMismatch") }
                } else { try state.write(to: file, options: .withoutOverwriting); publication.record(file) }
                return (measured, try PluginBundleFingerprint.measure(file))
            }.value
            try Task.checkCancellation()
            return try requestTransaction(request) { store in
                guard request.projectId == inputs.projectID, request.expectedRevision == inputs.revision else { throw DatabaseError.casConflict(entity: "project:\(inputs.projectID)", expected: inputs.revision) }
                let rows = try store.query("SELECT document FROM effects WHERE id=? AND project_id=?", params: [.text(inputs.effectID), .text(inputs.projectID)])
                guard case .text(let raw) = rows.first?.first, CanonicalJSON.sha256Hex(data: Data(raw.utf8)) == inputs.effectHash else { throw DatabaseError.invalidMutation("plugin.editorContextChanged") }
                let installation = try store.query("SELECT fingerprint,locator_token,availability,quarantined,policy,support FROM plugin_installations WHERE installation_id=?", params: [.text(inputs.installationID)])
                guard let installed = installation.first, installed.count == 6,
                      Array(installed.prefix(4)) == [.text(inputs.fingerprint), .text(inputs.path), .text("present"), .int(0)],
                      try measured.0.isCurrent(URL(fileURLWithPath: inputs.path)) else { throw DatabaseError.invalidMutation("plugin.fingerprintMismatch") }
                guard installed[4] != .text("disabled"), installed[5] != .text("incompatible") else { throw DatabaseError.invalidMutation("plugin.unavailable") }
                guard store.artifactsRootURL().appendingPathComponent(relative).path == file.path,
                      measured.1.hash == hash, try measured.1.isCurrent(file) else { throw DatabaseError.invalidMutation("plugin.stateHashMismatch") }
                let existing = try store.query("SELECT id,sha256,kind,state FROM artifacts WHERE relative_path=?", params: [.text(relative)])
                let artifactID: String
                if let row = existing.first, case .text(let id) = row[0] {
                    guard row[1] == .text(hash), row[2] == .text("plugin_state"), row[3] == .text("ready") else { throw DatabaseError.invalidMutation("plugin.stateArtifactConflict") }
                    artifactID = id
                } else {
                    artifactID = "plugin-state-" + hash
                    try store.execute("INSERT INTO artifacts VALUES(?,?,?,'plugin_state',?,'ready')", params: [.text(artifactID), .text(hash), .text(relative), .int(Int64(state.count))])
                }
                let values = try CanonicalJSON.serialize(parameters)
                let next = try store.mutateProject(projectID: inputs.projectID, expectedRevision: inputs.revision, statements: [
                    ("UPDATE effects SET document=json_set(document,'$.pluginPin.stateArtifactId',?,'$.pluginPin.stateHash',?,'$.pluginPin.nativeParams',json(?)) WHERE id=? AND project_id=?", [.text(artifactID), .text(hash), .text(values), .text(inputs.effectID), .text(inputs.projectID)]),
                    ("UPDATE plugin_effect_pins SET state_artifact_id=?,document=json_set(document,'$.stateArtifactId',?,'$.stateHash',?,'$.nativeParams',json(?)) WHERE effect_id=?", [.text(artifactID), .text(artifactID), .text(hash), .text(values), .text(inputs.effectID)])
                ])
                return ["effectId": inputs.effectID, "revision": String(next), "stateArtifactId": artifactID, "stateHash": hash, "applied": "true", "renderStale": "true"]
            }
        } catch {
            if let file = publication.createdFile {
                try? inTransaction {
                    if try query("SELECT 1 FROM artifacts WHERE relative_path=?", params: [.text(relative)]).isEmpty,
                       (try? CanonicalJSON.sha256Hex(fileAt: file)) == hash { try? FileManager.default.removeItem(at: file) }
                }
            }
            throw error
        }
    }
}

extension PluginCoordinator {
    func nativeEditorSessionIsAlive(id: String, projectID: String?) async -> Bool {
        guard let session = editorSessions[id], projectID == session.inputs.projectID else { return false }
        guard await session.worker.isRunning else {
            editorSessions.removeValue(forKey: id); try? session.inputs.lease.close(); return false
        }
        return editorSessions[id] != nil
    }

    private func editorCall(_ worker: WorkerSupervisor, _ body: [String: JSONValue]) async throws -> JSONValue {
        let result = try JSONValue.decode(await worker.sendAndReceiveData(jsonData: JSONEncoder().encode(JSONValue.object(body)), timeoutSeconds: 15))
        guard result["ok"] == .bool(true) else { throw DatabaseError.invalidMutation("plugin.editorWorker." + (result["error"]?.string ?? "failed")) }
        return result
    }

    private func editorState(_ worker: WorkerSupervisor) async throws -> Data {
        let result = try await editorCall(worker, ["op": .string("getState")])
        guard let value = result["stateBase64"]?.string, let data = Data(base64Encoded: value), data.count <= 16_777_216 else { throw DatabaseError.invalidMutation("plugin.invalidEditorState") }
        return data
    }

    private func editorParameters(_ worker: WorkerSupervisor) async throws -> [String: Double] {
        let result = try await editorCall(worker, ["op": .string("readParams")])
        guard let descriptors = result["parameters"]?.array else { throw DatabaseError.invalidMutation("plugin.invalidNativeParam") }
        var values: [String: Double] = [:]
        for descriptor in descriptors {
            guard let id = descriptor["nativeParamId"]?.string, !id.isEmpty, let value = descriptor["normalized"]?.number, value.isFinite, (0...1).contains(value) else { throw DatabaseError.invalidMutation("plugin.invalidNativeParam") }
            if descriptor["readOnly"] == .bool(true) || descriptor["meter"] == .bool(true) || descriptor["hidden"] == .bool(true) { continue }
            guard values.updateValue(value, forKey: id) == nil else { throw DatabaseError.invalidMutation("plugin.duplicateNativeParam") }
        }
        return values
    }

    func openNativeEditor(_ request: IPCRequestEnvelope) async throws -> IPCResponseEnvelope {
        guard openingNativeEditor == nil else { throw DatabaseError.invalidMutation("plugin.editorBusy") }
        let generation = editorGeneration, worker = WorkerSupervisor()
        openingNativeEditor = (request.projectId ?? "", request.payload["effectId"] ?? "", generation, worker)
        defer { if openingNativeEditor?.generation == generation { openingNativeEditor = nil } }
        let inputs = try await db.captureNativeEditor(request)
        let id = "ed-" + UUID().uuidString
        do {
            guard editorGeneration == generation else { throw CancellationError() }
            guard let binary = locatePluginWorkerBinary() else { throw DatabaseError.invalidMutation("plugin.workerMissing") }
            try await worker.launch(executableURL: binary, arguments: [], onExit: { inputs.lease.closeOnce() })
            let hello = try await editorCall(worker, ["op": .string("hello")])
            guard hello["version"] == .string("6.1") else { throw DatabaseError.invalidMutation("plugin.workerVersionMismatch") }
            _ = try await editorCall(worker, ["op": .string("load"), "path": .string(inputs.path), "format": .string(inputs.format), "nativeId": .string(inputs.nativeID)])
            do {
                _ = try await editorCall(worker, ["op": .string("prepare"), "sampleRate": .integer(Int64(inputs.sampleRate)), "channels": .integer(Int64(inputs.channels)), "blockSize": .integer(512), "keyChannels": .integer(0)])
            } catch DatabaseError.invalidMutation("plugin.editorWorker.UNSUPPORTED_BUS_LAYOUT") where inputs.channels == 1 {
                _ = try await editorCall(worker, ["op": .string("prepare"), "sampleRate": .integer(Int64(inputs.sampleRate)), "channels": .integer(2), "blockSize": .integer(512), "keyChannels": .integer(0)])
            }
            if let state = inputs.state { _ = try await editorCall(worker, ["op": .string("setState"), "stateBase64": .string(state.base64EncodedString())]) }
            if let parameters = inputs.pin["nativeParams"]?.object, !parameters.isEmpty {
                let values = try parameters.keys.sorted().map { key -> JSONValue in
                    guard let value = parameters[key]?.number, value.isFinite, (0...1).contains(value) else { throw DatabaseError.invalidMutation("plugin.invalidNativeParam") }
                    return .object(["nativeParamId": .string(key), "normalized": .number(value)])
                }
                _ = try await editorCall(worker, ["op": .string("setParams"), "params": .array(values)])
            }
            let baselineParameters = try await editorParameters(worker), baselineState = try await editorState(worker)
            _ = try await editorCall(worker, ["op": .string("openEditor")])
            try Task.checkCancellation()
            guard editorGeneration == generation else { throw CancellationError() }
            editorSessions[id] = NativePluginEditorSession(inputs: inputs, worker: worker, baselineState: baselineState, baselineParams: baselineParameters)
            let response = try await db.requestTransaction(request) { _ in
                ["editorSessionId": id, "effectId": inputs.effectID, "nativeEditorOpened": "true"]
            }
            guard editorGeneration == generation, editorSessions[id] != nil, response.result?["editorSessionId"] == id else { throw DatabaseError.invalidMutation("plugin.editorSessionExpired") }
            return response
        } catch {
            editorSessions.removeValue(forKey: id)
            await worker.stop(); try? inputs.lease.close(); throw error
        }
    }

    func closeNativeEditor(_ request: IPCRequestEnvelope) async throws -> IPCResponseEnvelope {
        guard let id = request.payload["editorSessionId"], let session = editorSessions[id], request.projectId == session.inputs.projectID else { throw DatabaseError.invalidMutation("plugin.editorSessionExpired") }
        guard editorOperations.insert(id).inserted else { throw DatabaseError.invalidMutation("plugin.editorBusy") }
        defer { editorOperations.remove(id) }
        let apply = request.jsonPayload?["apply"] == .bool(true)
        do {
            let response: IPCResponseEnvelope
            if apply {
                guard request.expectedRevision == session.inputs.revision else { throw DatabaseError.casConflict(entity: "project:\(session.inputs.projectID)", expected: session.inputs.revision) }
                let state = try await editorState(session.worker), parameters = try await editorParameters(session.worker)
                let changed = state != session.baselineState || parameters != session.baselineParams
                if changed, session.inputs.pin["locked"] == .bool(true) || !(session.inputs.pin["nativeParamLocks"]?.array ?? []).isEmpty { throw DatabaseError.invalidMutation("plugin.editorLockedStateChanged") }
                guard editorSessions[id] != nil else { throw DatabaseError.invalidMutation("plugin.editorSessionExpired") }
                response = try await db.commitNativeEditor(request, inputs: session.inputs, state: state, parameters: parameters)
            } else {
                response = try await db.requestTransaction(request) { _ in ["editorSessionId": id, "effectId": session.inputs.effectID, "applied": "false", "renderStale": "false"] }
            }
            editorSessions.removeValue(forKey: id)
            _ = try? await editorCall(session.worker, ["op": .string("closeEditor")])
            await session.worker.stop(); try? session.inputs.lease.close()
            return response
        } catch {
            if !(await session.worker.isRunning) {
                editorSessions.removeValue(forKey: id); try? session.inputs.lease.close()
                throw DatabaseError.invalidMutation("plugin.editorSessionExpired")
            }
            throw error
        }
    }

    public func cancelNativeEditors(projectID: String? = nil, effectID: String? = nil) async {
        let openingMatches = openingNativeEditor.map {
            (projectID == nil || $0.projectID == projectID) && (effectID == nil || $0.effectID == effectID)
        } ?? false
        let ids = editorSessions.keys.filter {
            guard let inputs = editorSessions[$0]?.inputs else { return false }
            return (projectID == nil || inputs.projectID == projectID) && (effectID == nil || inputs.effectID == effectID)
        }
        guard openingMatches || !ids.isEmpty else { return }
        editorGeneration = UUID()
        if let opening = openingNativeEditor, openingMatches {
            openingNativeEditor = nil
            await opening.worker.stop()
        }
        for id in ids {
            guard let session = editorSessions.removeValue(forKey: id) else { continue }
            await session.worker.stop(); try? session.inputs.lease.close()
        }
    }
}
