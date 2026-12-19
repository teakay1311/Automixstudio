import Foundation
import StudioFixtures

public struct IPCRequestEnvelope: Sendable, Codable {
    public let requestId: String
    public let sessionId: String
    public let command: String
    public let projectId: String?
    public let expectedRevision: Int?
    public let idempotencyKey: String?
    public let payload: [String: String]
    public let jsonPayload: [String: JSONValue]?
    var nativeAutomationContext: NativeAutomationEditContext? = nil
    var nativeIntentEdit: NativeIntentEdit? = nil
    var nativeExportParentID: String? = nil
    var nativePlaybackToken: UUID? = nil // native only, never serialized or persisted
    package var nativeLoudnessMatching: Bool? = nil // native monitor preference, never a wire gain

    public init(
        requestId: String = UUID().uuidString,
        sessionId: String = "local-session",
        command: String,
        projectId: String? = nil,
        expectedRevision: Int? = nil,
        idempotencyKey: String? = nil,
        payload: [String: String] = [:]
    ) {
        self.requestId = requestId
        self.sessionId = sessionId
        self.command = command
        self.projectId = projectId
        self.expectedRevision = expectedRevision
        self.idempotencyKey = idempotencyKey
        self.payload = payload
        self.jsonPayload = nil
    }

    public init(requestId: String = UUID().uuidString, sessionId: String = "local-session", command: String,
                projectId: String? = nil, expectedRevision: Int? = nil, idempotencyKey: String? = nil,
                jsonPayload: [String: JSONValue]) {
        self.requestId = requestId; self.sessionId = sessionId; self.command = command
        self.projectId = projectId; self.expectedRevision = expectedRevision; self.idempotencyKey = idempotencyKey
        self.jsonPayload = jsonPayload
        self.payload = jsonPayload.mapValues(\.legacyString)
    }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case requestId, command = "method", projectId, expectedRevision = "revision", idempotencyKey, payload
    }
    private struct AnyKey: CodingKey {
        var stringValue: String
        var intValue: Int? { nil }
        init?(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { return nil }
    }
    public init(from decoder: Decoder) throws {
        let keys = try decoder.container(keyedBy: AnyKey.self)
        let allowed = Set(CodingKeys.allCases.map(\.rawValue))
        guard keys.allKeys.allSatisfy({ allowed.contains($0.stringValue) }) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Unknown IPC envelope property"))
        }
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(requestId: try values.decode(String.self, forKey: .requestId),
                  command: try values.decode(String.self, forKey: .command),
                  projectId: try values.decodeIfPresent(String.self, forKey: .projectId),
                  expectedRevision: try values.decodeIfPresent(Int.self, forKey: .expectedRevision),
                  idempotencyKey: try values.decodeIfPresent(String.self, forKey: .idempotencyKey),
                  jsonPayload: try values.decode([String: JSONValue].self, forKey: .payload))
    }
    public func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(requestId, forKey: .requestId); try values.encode(command, forKey: .command)
        try values.encodeIfPresent(projectId, forKey: .projectId); try values.encodeIfPresent(expectedRevision, forKey: .expectedRevision)
        try values.encodeIfPresent(idempotencyKey, forKey: .idempotencyKey)
        try values.encode(jsonPayload ?? payload.mapValues(JSONValue.string), forKey: .payload)
    }
    public func semanticHash() throws -> String {
        var value: [String: Any] = [
            "command": command,
            "projectId": projectId as Any? ?? NSNull(),
            "expectedRevision": expectedRevision as Any? ?? NSNull(),
            "payload": jsonPayload?.mapValues(\.foundation) ?? payload,
        ]
        if let parent = nativeExportParentID { value["nativeExportParentID"] = parent }
        if let context = nativeAutomationContext { value["nativeAutomationContext"] = context.semanticValue }
        if let edit = nativeIntentEdit { value["nativeIntentEdit"] = edit.semanticValue }
        return try CanonicalJSON.sha256Hex(of: value)
    }

    var wireValue: JSONValue {
        var result: [String: JSONValue] = ["requestId": .string(requestId), "method": .string(command), "payload": .object(jsonPayload ?? payload.mapValues(JSONValue.string))]
        if let projectId { result["projectId"] = .string(projectId) }
        if let expectedRevision { result["revision"] = .integer(Int64(expectedRevision)) }
        if let idempotencyKey { result["idempotencyKey"] = .string(idempotencyKey) }
        return .object(result)
    }
}

public struct NativeRoutingSaveResult: Sendable {
    public let completed: Int
    public let revision: Int
    public let error: IPCErrorPayload?
}

public struct IPCErrorPayload: Codable, Sendable, Equatable {
    public let code: String
    public let messageKey: String
    public let params: [String: String]
    public let retryable: Bool
    public let diagnosticId: String
}

public struct IPCResponseEnvelope: Codable, Sendable, Equatable {
    public let requestId: String
    public let ok: Bool
    public let result: [String: String]?
    public let error: IPCErrorPayload?

    // Native handles are deliberately excluded from wire responses and saved
    // receipts. A replay without a fresh, verified pair cannot start playback.
    struct PreviewPair: Sendable, Equatable {
        let project: String
        let revision: Int
        let snapshotHash: String
        let start: Int64
        let frames: Int64
        let rate: Int
        let baseline: URL
        let processed: URL
        let baselineHash: String
        let processedHash: String
        var lease: PluginHostLease? = nil
    }
    var previewPair: PreviewPair? = nil
    private enum CodingKeys: CodingKey { case requestId, ok, result, error }

    public static func success(requestId: String, result: [String: String] = [:]) -> IPCResponseEnvelope {
        IPCResponseEnvelope(requestId: requestId, ok: true, result: result, error: nil)
    }

    public static func failure(requestId: String, code: String, messageKey: String, retryable: Bool = false) -> IPCResponseEnvelope {
        IPCResponseEnvelope(
            requestId: requestId,
            ok: false,
            result: nil,
            error: IPCErrorPayload(code: code, messageKey: messageKey, params: [:], retryable: retryable, diagnosticId: UUID().uuidString)
        )
    }
}

/// Authoritative router covering all 144 commands in `contracts/ipc_commands.json`.
public actor IPCCommandRouter {
    public let knownCommands: Set<String>
    public let db: DatabaseStore
    public let cacheManager: CacheManager
    public let presetManager: PresetManager
    public let backupManager: BackupManager
    public let stateMachines: StateMachineEngine
    public let securityStore: SecurityBookmarkStore

    public typealias AsyncHandler = @Sendable (IPCRequestEnvelope) async throws -> IPCResponseEnvelope
    private let repoRoot: URL
    private let requestValidator: JSONSchemaValidator
    private let requestSchemas: [String: JSONValue]
    private let idempotencyRequiredCommands: Set<String>
    private var subsystemHandlers: [String: AsyncHandler] = [:]
    private var inFlight: [String: (hash: String, task: Task<IPCResponseEnvelope, Never>)] = [:]
    private var nativeEditorCoordinator: PluginCoordinator?

    public init(
        db: DatabaseStore,
        backupDirectory: URL,
        repoRoot: URL = RegistryLoader.locateRepoRoot()
    ) throws {
        self.repoRoot = repoRoot
        let ipcURL = repoRoot.appendingPathComponent("contracts/ipc_commands.json")
        let obj = try JSONSerialization.jsonObject(with: Data(contentsOf: ipcURL)) as? [String: Any]
        let cmds = (obj?["commands"] as? [String: Any]) ?? [:]
        self.knownCommands = Set(cmds.keys)
        self.idempotencyRequiredCommands = Set(cmds.compactMap { key, val in
            ((val as? [String: Any])?["idempotency"] as? String) == "required" ? key : nil
        })
        let requestRoot = try JSONValue.decode(Data(contentsOf: repoRoot.appendingPathComponent("contracts/ipc_request.schema.json")))
        self.requestValidator = JSONSchemaValidator(root: requestRoot)
        var shapes: [String: JSONValue] = [:]
        for schema in requestRoot["oneOf"]?.array ?? [] {
            if let method = schema["properties"]?["method"]?["const"]?.string { shapes[method] = schema }
        }
        guard Set(shapes.keys) == Set(cmds.keys) else { throw SchemaValidationError.invalidSchema("Command/request schema mismatch") }
        self.requestSchemas = shapes
        self.db = db
        self.cacheManager = CacheManager(db: db)
        self.presetManager = PresetManager(db: db)
        self.backupManager = BackupManager(db: db, backupDirectory: backupDirectory)
        self.stateMachines = try StateMachineEngine(repoRoot: repoRoot)
        self.securityStore = SecurityBookmarkStore()
    }

    public func registerHandler(for command: String, handler: @escaping AsyncHandler) {
        subsystemHandlers[command] = handler
    }

    public func registeredSubsystemCommands() -> Set<String> {
        Set(subsystemHandlers.keys)
    }

    func setNativeEditorCoordinator(_ coordinator: PluginCoordinator) {
        nativeEditorCoordinator = coordinator
    }

    private func requestHash(_ request: IPCRequestEnvelope) throws -> String { try request.semanticHash() }

    private func correlate(_ response: IPCResponseEnvelope, to requestId: String) -> IPCResponseEnvelope {
        IPCResponseEnvelope(requestId: requestId, ok: response.ok, result: response.result,
                            error: response.error, previewPair: response.previewPair)
    }

    public func dispatch(_ request: IPCRequestEnvelope) async -> IPCResponseEnvelope {
        guard knownCommands.contains(request.command) else {
            return .failure(requestId: request.requestId, code: "UNKNOWN_COMMAND", messageKey: "ipc.unknown_command")
        }
        if idempotencyRequiredCommands.contains(request.command) && request.idempotencyKey == nil {
            return .failure(requestId: request.requestId, code: "INVALID_ARGUMENT", messageKey: "ipc.idempotencyRequired")
        }
        do {
            guard let schema = requestSchemas[request.command] else { throw SchemaValidationError.invalidSchema("Missing command") }
            try requestValidator.validate(request.wireValue, schema: schema)
            if let payloadID = request.payload["projectId"], let envelopeID = request.projectId, payloadID != envelopeID {
                throw DatabaseError.scopeMismatch
            }
        } catch {
            return .failure(requestId: request.requestId, code: "INVALID_ARGUMENT", messageKey: "ipc.schemaMismatch")
        }
        // SQLite binds these identifiers as C strings. Reject embedded NUL before
        // either dispatch path can reserve a confirmation or look up a receipt.
        if request.command.hasPrefix("model."),
           request.payload["modelId"]?.utf8.contains(0) == true || request.payload["version"]?.utf8.contains(0) == true {
            return .failure(requestId: request.requestId, code: "INVALID_ARGUMENT", messageKey: "ipc.invalidPayload")
        }
        guard let key = request.idempotencyKey else { return await execute(request, hash: nil) }
        let hash: String
        do { hash = try requestHash(request) }
        catch { return .failure(requestId: request.requestId, code: "INVALID_ARGUMENT", messageKey: "ipc.invalidPayload") }
        // Length-prefixed components avoid collisions from caller-supplied separators.
        let scope = "\(request.sessionId.utf8.count):\(request.sessionId)\(key.utf8.count):\(key)"
        if let pending = inFlight[scope] {
            guard pending.hash == hash else {
                return .failure(requestId: request.requestId, code: "IDEMPOTENCY_CONFLICT", messageKey: "ipc.idempotency_conflict")
            }
            return correlate(await pending.task.value, to: request.requestId)
        }
        let task = Task { await self.execute(request, hash: hash) }
        inFlight[scope] = (hash, task)
        let result = await task.value
        inFlight.removeValue(forKey: scope)
        return result
    }

    /// In-process native editor entry point; the wire decoder cannot supply this context.
    public func dispatchAutomationFromNative(_ request: IPCRequestEnvelope, context: NativeAutomationEditContext) async -> IPCResponseEnvelope {
        guard request.command == "automation.edit", request.jsonPayload != nil,
              request.projectId == context.projectID, request.expectedRevision == context.expectedRevision else {
            return .failure(requestId: request.requestId, code: "INVALID_ARGUMENT", messageKey: "automation.contextMismatch")
        }
        var native = request
        native.nativeAutomationContext = context
        return await dispatch(native)
    }

    /// UI-only sequencing, not a new wire command or an all-or-nothing DB transaction.
    /// Preflight all shapes, keep each committed prefix, and stop before any later request on failure.
    public func saveRoutingDraft(_ draft: LiveRoutingSave, isCurrent: @MainActor @Sendable () async -> Bool = { true }) async -> NativeRoutingSaveResult {
        var revision = draft.revision
        var completed = 0
        func failed(_ key: String) -> NativeRoutingSaveResult {
            let response = IPCResponseEnvelope.failure(requestId: draft.id.uuidString, code: "INVALID_ARGUMENT", messageKey: key)
            return NativeRoutingSaveResult(completed: completed, revision: revision, error: response.error)
        }
        func request(_ operation: LiveRoutingOperation, index: Int, body: [String: JSONValue], revision: Int) -> IPCRequestEnvelope {
            IPCRequestEnvelope(command: operation.command, projectId: draft.projectID, expectedRevision: revision,
                idempotencyKey: "routing-\(draft.id.uuidString)-\(index)", jsonPayload: body)
        }
        var bodies: [[String: JSONValue]] = []
        do {
            for (index, operation) in draft.operations.enumerated() {
                guard ["track.setRouting", "routing.edit"].contains(operation.command), let schema = requestSchemas[operation.command] else {
                    return failed("routing.invalidDraft")
                }
                var body = operation.payload.mapValues(JSONValue.string)
                if operation.command == "routing.edit" {
                    guard let raw = operation.payload["edge"] else { return failed("routing.invalidDraft") }
                    let edge = try JSONValue.decode(Data(raw.utf8))
                    guard edge.object != nil else { return failed("routing.invalidDraft") }
                    body["edge"] = edge
                }
                try requestValidator.validate(request(operation, index: index, body: body, revision: revision).wireValue, schema: schema)
                bodies.append(body)
            }
        } catch { return failed("routing.invalidDraft") }
        for (index, operation) in draft.operations.enumerated() {
            guard !Task.isCancelled, await isCurrent() else { return failed("routing.contextChanged") }
            let response = await dispatch(request(operation, index: index, body: bodies[index], revision: revision))
            guard response.ok else { return NativeRoutingSaveResult(completed: completed, revision: revision, error: response.error) }
            completed += 1
            guard let next = response.result?["revision"].flatMap(Int.init), next > revision else { return failed("operation.failed") }
            revision = next
        }
        return NativeRoutingSaveResult(completed: completed, revision: revision, error: nil)
    }

    private func execute(_ request: IPCRequestEnvelope, hash: String?) async -> IPCResponseEnvelope {
        do {
            if let key = request.idempotencyKey, let hash,
               let cached = try await db.lookupDedupResponse(sessionID: request.sessionId, idempotencyKey: key, requestHash: hash) {
                let response = try JSONDecoder().decode(IPCResponseEnvelope.self, from: Data(cached.utf8))
                if request.command == "plugin.editorOpen", let coordinator = nativeEditorCoordinator {
                    guard let session = response.result?["editorSessionId"], await coordinator.nativeEditorSessionIsAlive(id: session, projectID: request.projectId) else {
                        return .failure(requestId: request.requestId, code: "EDITOR_SESSION_EXPIRED", messageKey: "plugin.editorSessionExpired")
                    }
                }
                return correlate(response, to: request.requestId)
            }
            let response = try await executeHandler(request)
            if response.ok, request.command == "project.delete", let projectID = request.projectId ?? request.payload["projectId"] {
                await nativeEditorCoordinator?.cancelNativeEditors(projectID: projectID)
            }
            if response.ok, ["plugin.removeEffect", "plugin.replaceEffect"].contains(request.command),
               let projectID = request.projectId, let effectID = request.payload["effectId"] {
                await nativeEditorCoordinator?.cancelNativeEditors(projectID: projectID, effectID: effectID)
            }
            if let key = request.idempotencyKey, let hash, response.ok {
                let data = try JSONEncoder().encode(response)
                try await db.storeDedupResponse(sessionID: request.sessionId, idempotencyKey: key, requestHash: hash, responseJSON: String(decoding: data, as: UTF8.self))
            }
            return response
        } catch DatabaseError.casConflict(let entity, _) where entity.hasPrefix("idempotency:") {
            return .failure(requestId: request.requestId, code: "IDEMPOTENCY_CONFLICT", messageKey: "ipc.idempotency_conflict")
        } catch RoutingValidationError.cycle {
            return .failure(requestId: request.requestId, code: "ROUTING_CYCLE", messageKey: "routing.cycleDetected")
        } catch DatabaseError.scopeMismatch {
            return .failure(requestId: request.requestId, code: "SCOPE_MISMATCH", messageKey: "project.invalidTarget")
        } catch DatabaseError.invalidMutation(let message) {
            if message == "model.inUse" { return .failure(requestId: request.requestId, code: "MODEL_IN_USE", messageKey: message) }
            return .failure(requestId: request.requestId, code: "INVALID_ARGUMENT", messageKey: message)
        } catch DatabaseError.casConflict {
            return .failure(requestId: request.requestId, code: "CAS_CONFLICT", messageKey: "project.staleRevision")
        } catch let error as DatabaseError {
            return .failure(requestId: request.requestId, code: "DB_ERROR", messageKey: error.localizedDescription)
        } catch {
            return .failure(requestId: request.requestId, code: "INTERNAL_ERROR", messageKey: error.localizedDescription)
        }
    }

    // MARK: - Subsystem 1 Core Commands (44/144)

    private func executeHandler(_ request: IPCRequestEnvelope) async throws -> IPCResponseEnvelope {
        // Cached replay is resolved before reserving/consuming a one-use grant.
        let confirmation = request.payload["confirmationToken"].flatMap { $0.hasPrefix("confirm_") ? $0 : nil }
        if let confirmation {
            guard await securityStore.reserveConfirmation(confirmation) else { throw DatabaseError.invalidMutation("confirmation.required") }
        }
        do {
            let response: IPCResponseEnvelope
            if let custom = subsystemHandlers[request.command] { response = try await custom(request) }
            else { response = try await handleCoreCommand(request) }
            if let confirmation { await securityStore.finishConfirmation(confirmation, committed: response.ok) }
            return response
        } catch {
            if let confirmation { await securityStore.finishConfirmation(confirmation, committed: false) }
            throw error
        }
    }

    private func handleCoreCommand(_ req: IPCRequestEnvelope) async throws -> IPCResponseEnvelope {
        switch req.command {
        case "project.create":
            let pid = req.projectId ?? UUID().uuidString
            let name = (req.payload["name"] ?? "Dự án mới").trimmingCharacters(in: .whitespacesAndNewlines)
            let pType = req.payload["type"] ?? "beat_vocal"
            let sr = Int64(req.payload["sampleRate"] ?? "48000") ?? 48000
            let doc = try CanonicalJSON.serialize(["id": pid, "name": name, "type": pType, "sampleRate": sr])
            guard !name.isEmpty, ["beat_vocal", "multitrack", "full_song"].contains(pType), [44100,48000,96000].contains(sr) else {
                throw DatabaseError.invalidMutation("project.invalidCreateArguments")
            }
            return try await db.requestTransaction(req) { store in
                let settings = try store.applicationSettings()
                let rate = req.payload["sampleRate"] == nil ? settings.document["audio"]?["defaultRate"]?.integer ?? sr : sr
                var root = try JSONValue.decode(Data(doc.utf8)).object!
                root["sampleRate"] = .integer(rate); root["settingsRevision"] = .integer(Int64(settings.revision)); root["intent"] = settings.document["defaults"]
                try store.execute("INSERT INTO projects(id,name,type,revision,sample_rate,updated_at,document) VALUES(?,?,?,0,?,datetime('now'),?)", params: [.text(pid), .text(name), .text(pType), .int(rate), .text(try CanonicalJSON.serialize(JSONValue.object(root).foundation))])
                return ["projectId": pid, "revision": "0", "name": name]
            }

        case "project.open", "project.inspect":
            guard let pid = req.projectId ?? req.jsonPayload?["projectId"]?.string else {
                return .failure(requestId: req.requestId, code: "MISSING_PROJECT_ID", messageKey: "project.missing_id")
            }
            let archive=try await db.projectArchive(projectID:pid)
            guard let root=archive.tables["projects"]?.first,case .text(let name)=root["name"],case .text(let pType)=root["type"],case .int(let rev)=root["revision"],case .int(let sr)=root["sample_rate"] else { throw DatabaseError.integrityCheckFailed("project.root") }
            return .success(requestId:req.requestId,result:["projectId":pid,"name":name,"type":pType,"revision":String(rev),"sampleRate":String(sr),"graphJson":try archive.json()])

        case "project.save", "project.rename":
            guard let pid = req.projectId, let rev = req.expectedRevision else {
                return .failure(requestId: req.requestId, code: "INVALID_ARGS", messageKey: "project.invalid_args")
            }
            return try await db.requestTransaction(req) { store in
                let existing = try store.query("SELECT name,document FROM projects WHERE id=?", params: [.text(pid)])
                guard let row = existing.first, case .text(let oldName) = row[0], case .text(let raw) = row[1],
                      var document = try JSONValue.decode(Data(raw.utf8)).object else { throw DatabaseError.scopeMismatch }
                let name = (req.payload["name"] ?? oldName).trimmingCharacters(in: .whitespacesAndNewlines)
                guard !name.isEmpty else { throw DatabaseError.invalidMutation("project.emptyName") }
                document["name"] = .string(name)
                let doc = try CanonicalJSON.serialize(JSONValue.object(document).foundation)
                let next = try store.updateProjectWithCAS(projectID: pid, name: name, expectedRevision: rev, documentJSON: doc)
                return ["projectId": pid, "revision": String(next), "name": name]
            }

        case "project.delete":
            guard let pid = req.projectId ?? req.jsonPayload?["projectId"]?.string else {
                return .failure(requestId: req.requestId, code: "MISSING_PROJECT_ID", messageKey: "project.missing_id")
            }
            guard let revision = req.expectedRevision else {
                return .failure(requestId: req.requestId, code: "INVALID_ARGUMENT", messageKey: "project.revisionRequired")
            }
            if let token = req.payload["confirmationToken"] {
                let allowed = await securityStore.isConfirmationAllowed(token: token, action: "project.delete", entityID: pid, contentHash: pid)
                guard allowed else {
                    return .failure(requestId: req.requestId, code: "CONFIRMATION_REQUIRED", messageKey: "confirmation.required")
                }
            } else {
                return .failure(requestId: req.requestId, code: "CONFIRMATION_REQUIRED", messageKey: "confirmation.required")
            }
            return try await db.requestTransaction(req) { store in
                try store.deleteProject(projectID: pid, expectedRevision: revision)
                return ["deleted": pid]
            }

        case "project.search":
            let q = (req.payload["query"] ?? "").lowercased()
            let rows = try await db.query("SELECT id, name FROM projects ORDER BY updated_at DESC;")
            let matched = rows.compactMap { row -> String? in
                guard case .text(let id) = row[0], case .text(let name) = row[1] else { return nil }
                if q.isEmpty || name.lowercased().contains(q) { return "\(id):\(name)" }
                return nil
            }
            let projects = rows.compactMap { row -> [String: String]? in
                guard case .text(let id) = row[0], case .text(let name) = row[1], q.isEmpty || name.lowercased().contains(q) else { return nil }
                return ["id": id, "name": name]
            }
            return .success(requestId: req.requestId, result: ["matches": matched.joined(separator: "|"), "projectsJson": try CanonicalJSON.serialize(projects)])

        case "project.backup":
            let rec = try await backupManager.createBackup(label: req.payload["label"] ?? "manual")
            return try await db.requestTransaction(req) { _ in
                ["backupId": rec.backupURL.lastPathComponent, "backupPath": rec.backupURL.path, "sha256": rec.manifestSHA256]
            }

        case "project.restoreBackup":
            guard let pid = req.projectId, let revision = req.expectedRevision,
                  let backupID = req.payload["backupId"], let token = req.payload["confirmationToken"] else {
                throw DatabaseError.invalidMutation("backup.confirmationRequired")
            }
            let hash = try await backupManager.restoreConfirmationHash(projectID: pid, backupID: backupID, expectedRevision: revision)
            guard await securityStore.isConfirmationAllowed(token: token, action: "project.restoreBackup", entityID: pid, contentHash: hash) else {
                throw DatabaseError.invalidMutation("backup.confirmationRequired")
            }
            return try await backupManager.restoreProject(req, backupID: backupID, confirmedHash: hash)

        case "project.saveCopy":
            guard let pid = req.projectId ?? req.jsonPayload?["projectId"]?.string else {
                return .failure(requestId: req.requestId, code: "MISSING_PROJECT_ID", messageKey: "project.missing_id")
            }
            return try await db.requestTransaction(req) { store in
                let archive = try store.projectArchive(projectID: pid)
            if let expected = req.expectedRevision, archive.tables["projects"]?.first?["revision"] != .int(Int64(expected)) {
                throw DatabaseError.casConflict(entity: "project:\(pid)", expected: expected)
            }
            let originalName: String
            if case .text(let name) = archive.tables["projects"]?.first?["name"] { originalName = name }
            else { throw DatabaseError.integrityCheckFailed("Project name missing") }
            let newId = UUID().uuidString
            let copyName = (req.payload["name"] ?? "\(originalName) (Copy)").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !copyName.isEmpty else { throw DatabaseError.invalidMutation("project.emptyName") }
            let copied = try archive.copied(projectID: newId, name: copyName)
            _ = try store.installProjectArchive(copied, projectID: newId, replacing: false)
            return ["projectId": newId, "name": copyName, "revision": "0"]
            }

        case "project.relink":
            if req.payload["assetId"] != nil, let relink = subsystemHandlers["asset.relink"] {
                return try await relink(req)
            }
            guard let pid = req.projectId ?? req.jsonPayload?["projectId"]?.string,
                  let destToken = req.jsonPayload?["destinationToken"]?.string ?? req.payload["destinationToken"],
                  let folderURL = await securityStore.resolveURL(token: destToken) else {
                throw DatabaseError.invalidMutation("project.directoryRelinkNotVerified")
            }
            let revision: Int
            if let exp = req.expectedRevision {
                revision = exp
            } else {
                let revRows = try await db.query("SELECT revision FROM projects WHERE id=?", params: [.text(pid)])
                if case .int(let v) = revRows.first?.first { revision = Int(v) } else { revision = 0 }
            }
            let rows = try await db.query("SELECT id, sha256, document FROM assets WHERE project_id=?", params: [.text(pid)])
            let dirFiles = (try? FileManager.default.contentsOfDirectory(at: folderURL, includingPropertiesForKeys: nil)) ?? []
            var byName: [String: URL] = [:]
            for f in dirFiles where FileManager.default.isReadableFile(atPath: f.path) {
                byName[f.lastPathComponent] = f
            }
            var statements: [(String, [SQLiteValue])] = []
            var relinkedCount = 0
            for row in rows {
                guard row.count == 3, case .text(let aid) = row[0], case .text(let expectedHash) = row[1], case .text(let rawDoc) = row[2],
                      var docObj = try JSONValue.decode(Data(rawDoc.utf8)).object else { continue }
                let oldPath = docObj["path"]?.string ?? ""
                if !oldPath.isEmpty && FileManager.default.isReadableFile(atPath: oldPath) { continue }
                let fname = URL(fileURLWithPath: oldPath).lastPathComponent
                guard let candidate = byName[fname],
                      let actualHash = try? CanonicalJSON.sha256Hex(fileAt: candidate),
                      actualHash == expectedHash else { continue }
                let token = await securityStore.registerURL(candidate)
                docObj["path"] = .string(candidate.path)
                docObj["status"] = .string("READY")
                let encoded = try CanonicalJSON.serialize(JSONValue.object(docObj).foundation)
                statements.append(("UPDATE assets SET locator_token=?, document=? WHERE id=? AND project_id=?", [.text(token), .text(encoded), .text(aid), .text(pid)]))
                statements.append(("UPDATE tracks SET document=json_set(document,'$.path',?) WHERE asset_id=? AND project_id=?", [.text(candidate.path), .text(aid), .text(pid)]))
                relinkedCount += 1
            }
            let finalStatements = statements
            let finalRelinked = relinkedCount
            return try await db.requestTransaction(req) { store in
                let next = finalStatements.isEmpty ? revision : try store.mutateProject(projectID: pid, expectedRevision: revision, statements: finalStatements)
                return ["projectId": pid, "relinkedCount": "\(finalRelinked)", "revision": "\(next)"]
            }

        case "preset.list", "preset.save", "preset.replace", "preset.apply", "preset.rename", "preset.delete":
            var confirmedHash:String?
            if ["preset.replace","preset.delete"].contains(req.command) {
                guard let id=req.payload["presetId"] ?? req.payload["id"],let token=req.payload["confirmationToken"] else { throw DatabaseError.invalidMutation("preset.confirmationRequired") }
                let hash=try await db.presetContentHash(id:id)
                guard await securityStore.isConfirmationAllowed(token:token,action:req.command,entityID:id,contentHash:hash) else { throw DatabaseError.invalidMutation("preset.confirmationRequired") }
                confirmedHash=hash
            }
            return try await db.performPresetCommand(req,confirmedPresetHash:confirmedHash)

        case "storage.clearCache":
            guard let token = req.payload["confirmationToken"],
                  await securityStore.isConfirmationAllowed(token: token, action: "storage.clearCache", entityID: "cache", contentHash: "clearCache") else {
                throw DatabaseError.invalidMutation("storage.confirmationRequired")
            }
            let report = try await cacheManager.clearRecreateableCache()
            return try await db.requestTransaction(req) { _ in
                ["removed": "\(report.removedEntries)", "freedBytes": "\(report.freedBytes)"]
            }

        case "settings.update":
            return try await db.mutateApplicationSettings(req)

        case "settings.reset":
            guard let revision = req.expectedRevision, let token = req.payload["confirmationToken"] else { throw DatabaseError.invalidMutation("settings.confirmationRequired") }
            let hash = try await db.settingsResetConfirmationHash(expectedRevision: revision)
            guard await securityStore.isConfirmationAllowed(token: token, action: "settings.reset", entityID: "application.settings", contentHash: hash) else { throw DatabaseError.invalidMutation("settings.confirmationRequired") }
            return try await db.mutateApplicationSettings(req, confirmedHash: hash)

        case "version.list":
            let rows: [[SQLiteValue]]
            if let pid = req.projectId {
                rows = try await db.query("SELECT id, snapshot_hash, document FROM render_versions WHERE project_id = ? ORDER BY rowid DESC;", params: [.text(pid)])
            } else {
                rows = try await db.query("SELECT id, snapshot_hash, document FROM render_versions ORDER BY rowid DESC;")
            }
            let items: [[String: String]] = rows.compactMap { r in
                guard r.count == 3, case .text(let vid) = r[0], case .text(let sh) = r[1], case .text(let doc) = r[2] else { return nil }
                return ["versionId": vid, "snapshotHash": sh, "document": doc]
            }
            let json = (try? String(data: JSONSerialization.data(withJSONObject: items), encoding: .utf8)) ?? "[]"
            return .success(requestId: req.requestId, result: ["count": "\(items.count)", "versionsJson": json])

        case "version.select", "version.restore":
            guard let vid = req.payload["versionId"], let pid = req.projectId else {
                return .failure(requestId: req.requestId, code: "INVALID_ARGS", messageKey: "version.missingId")
            }
            let record = try await db.scopedVersion(versionID: vid, projectID: pid)
            if req.command == "version.restore" {
                guard let revision = req.expectedRevision, let token = req.payload["confirmationToken"] else { throw DatabaseError.invalidMutation("version.confirmationRequired") }
                let hash = try await db.versionRestoreConfirmationHash(versionID: vid, projectID: pid, expectedRevision: revision)
                guard await securityStore.isConfirmationAllowed(token: token, action: "version.restore", entityID: vid, contentHash: hash) else { throw DatabaseError.invalidMutation("version.confirmationRequired") }
                return try await db.restoreVersion(req, confirmedHash: hash)
            }
            return .success(requestId: req.requestId, result: ["versionId": vid, "snapshotHash": record.hash, "document": record.document])

        case "notification.read":
            return try await db.requestTransaction(req) { store in
                if let nid = req.payload["notificationId"] {
                    try store.execute("UPDATE notifications SET read = 1 WHERE id = ?;", params: [.text(nid)])
                }
                return ["read": "true"]
            }

        case "notification.dismiss":
            return try await db.requestTransaction(req) { store in
                if let nid = req.payload["notificationId"] {
                    try store.execute("DELETE FROM notifications WHERE id = ?;", params: [.text(nid)])
                }
                return ["dismissed": "true"]
            }

        case "notification.readAll":
            return try await db.requestTransaction(req) { store in
                try store.execute("UPDATE notifications SET read = 1;")
                return ["readAll": "true"]
            }

        case "license.accept":
            let modelID = req.jsonPayload?["modelId"]?.string ?? req.payload["modelId"] ?? "app"
            let licenseHash = req.jsonPayload?["licenseHash"]?.string ?? req.payload["licenseHash"] ?? ""
            let version = req.jsonPayload?["version"]?.string ?? req.payload["version"] ?? "6.0"
            let key = modelID == "app" ? "license.accepted" : "license.accepted.\(modelID)"
            let doc = try CanonicalJSON.serialize([
                "accepted": true,
                "modelId": modelID,
                "licenseHash": licenseHash,
                "version": version,
                "acceptedAt": ISO8601DateFormatter().string(from: Date()),
            ])
            return try await db.requestTransaction(req) { store in
                try store.execute("INSERT OR REPLACE INTO settings(key, document) VALUES(?, ?);", params: [.text(key), .text(doc)])
                return ["accepted": "true", "modelId": modelID, "licenseHash": licenseHash]
            }

        case "runtime.check":
            let python = RuntimeLocator.python(repoRoot: repoRoot)
            let plugin = RuntimeLocator.pluginWorker(repoRoot: repoRoot)
            let pyReady: Bool
            if let python { pyReady = await RuntimeLocator.verifiesHello(executable: python.executable, arguments: ["-m", "AudioEngine.worker_main"], directory: python.workingDirectory, version: "6.0") }
            else { pyReady = false }
            let pwReady: Bool
            if let plugin { pwReady = await RuntimeLocator.verifiesHello(executable: plugin, version: "6.1") }
            else { pwReady = false }
            let pvBinary = await PluginvalAdapter().locateBinary()
            return .success(requestId: req.requestId, result: [
                "pythonReady": String(pyReady),
                "pluginWorkerReady": String(pwReady),
                "pluginvalReady": String(pvBinary != nil),
                "pythonPath": python?.executable.path ?? "",
                "pluginWorkerPath": plugin?.path ?? "",
                "pluginvalPath": pvBinary?.path ?? "",
            ])

        case "storage.move":
            guard let token = req.jsonPayload?["destinationToken"]?.string ?? req.payload["destinationToken"],
                  let resolved = await securityStore.resolveURL(token: token) else {
                throw DatabaseError.invalidMutation("storage.destinationPermissionRequired")
            }
            let kind = (req.jsonPayload?["kind"]?.string ?? req.payload["kind"] ?? "").lowercased()
            let canonicalKind: String = switch kind {
            case "project", "projects": "projects"
            case "model", "models": "models"
            case "export", "exports": "exports"
            case "cache": "cache"
            default: kind
            }
            guard ["projects", "models", "exports", "cache"].contains(canonicalKind) else { throw DatabaseError.invalidMutation("storage.invalidKind") }
            let lease = try await db.acquireStorageLease(exclusive: true)
            defer { lease.closeOnce() }
            let target = resolved.standardizedFileURL.resolvingSymlinksInPath(), operationID = UUID().uuidString
            try await db.reconcileStorageMove(leaseHeld:true)
            let source = try await db.prepareStorageMove(req, destination: target, operationID: operationID)
            do {
                try await db.stageStorageMove(destination:target,operationID:operationID)
                let manifestTask=Task.detached(priority:.utility) { try ManagedStorageTransfer.manifest(source) }
                let files=try await withTaskCancellationHandler { try await manifestTask.value } onCancel: { manifestTask.cancel() }
                let copyTask=Task.detached(priority:.utility) { try ManagedStorageTransfer.stage(files,from:source,to:target,operationID:operationID) }
                let owned=try await withTaskCancellationHandler { try await copyTask.value } onCancel: { copyTask.cancel() }
                try await db.recordStorageOwnership(owned,operationID:operationID)
                try Task.checkCancellation()
                let publishTask=Task.detached(priority:.utility) { try ManagedStorageTransfer.publish(owned,destination:target,operationID:operationID) }
                try await withTaskCancellationHandler { try await publishTask.value } onCancel: { publishTask.cancel() }
                try Task.checkCancellation()
                let response=try await db.moveStorageLocation(req,destinationToken:token,resolvedRoot:target)
                _ = try? await db.reconcileStorageMove(leaseHeld:true)
                return response
            } catch {
                // A committed root wins over a cleanup error; reconciliation never deletes its files.
                try await db.reconcileStorageMove(leaseHeld:true)
                throw error
            }

        case "app.quitSafely":
            guard let token = req.jsonPayload?["confirmationToken"]?.string ?? req.payload["confirmationToken"], !token.isEmpty else {
                throw DatabaseError.invalidMutation("app.quitConfirmationRequired")
            }
            let quitAllowed = await securityStore.isConfirmationAllowed(token: token, action: "app.quitSafely", entityID: "app", contentHash: "quit")
            guard quitAllowed else {
                throw DatabaseError.invalidMutation("app.quitConfirmationRequired")
            }
            let active = try await db.query("SELECT COUNT(*) FROM jobs WHERE state IN ('preflight','running','pausing','cancelling')")
            let activeCount: Int64 = if case .int(let n) = active.first?.first { n } else { 0 }
            return .success(requestId: req.requestId, result: ["command": req.command, "safeToQuit": activeCount == 0 ? "true" : "false", "activeJobs": "\(activeCount)"])

        case "appUpdate.check", "appUpdate.install", "runtime.install", "runtime.repair":
            return .success(requestId: req.requestId, result: ["command": req.command, "status": "offline_manual_required"])

        case "ui.navigate", "ui.dismiss", "ui.chooseFile", "ui.chooseFolder", "ui.openFolder", "ui.review", "ui.openLicense":
            return .success(requestId: req.requestId, result: ["command": req.command, "status": "ok"])

        case "analysis.cancel":
            if let jobId = req.jsonPayload?["jobId"]?.string ?? req.payload["jobId"], !jobId.isEmpty {
                try? await db.execute("UPDATE jobs SET state='cancelled' WHERE id=? AND state IN ('queued','preflight','running')", params: [.text(jobId)])
            }
            return .success(requestId: req.requestId, result: ["cancelled": "true"])

        case "consent.set":
            guard let pid = req.projectId, let revision = req.expectedRevision,
                  let trackId = req.jsonPayload?["trackId"]?.string ?? req.payload["trackId"],
                  let kindRaw = req.jsonPayload?["kind"]?.string ?? req.payload["kind"],
                  let kind = ConsentKind(rawValue: kindRaw),
                  let sourceHash = req.jsonPayload?["sourceHash"]?.string ?? req.payload["sourceHash"],
                  let regionObj = req.jsonPayload?["region"]?.object,
                  let startF = regionObj["startFrame"]?.integer,
                  let endF = regionObj["endFrame"]?.integer,
                  startF >= 0, endF >= startF,
                  let allowed = req.jsonPayload?["allowed"]?.bool else {
                return .failure(requestId: req.requestId, code: "INVALID_CONSENT", messageKey: "consent.invalid")
            }
            let entry: JSONValue = .object([
                "trackId": .string(trackId),
                "kind": .string(kindRaw),
                "region": .object(["startFrame": .integer(startF), "endFrame": .integer(endF)]),
                "sourceHash": .string(sourceHash.lowercased()),
                "allowed": .bool(allowed),
            ])
            let grant = TrackPermissionGrant(
                trackId: trackId, kind: kind,
                startFrame: Int(startF), endFrame: Int(endF),
                sourceHash: sourceHash.lowercased(), allowed: allowed
            )
            let response = try await db.requestTransaction(req) { store in
                let rows = try store.query(
                    "SELECT a.sha256,p.document FROM tracks t JOIN assets a ON a.id=t.asset_id AND a.project_id=t.project_id JOIN projects p ON p.id=t.project_id WHERE t.id=? AND t.project_id=?",
                    params: [.text(trackId), .text(pid)])
                guard let row = rows.first, case .text(let assetSHA) = row[0], case .text(let raw) = row[1], assetSHA.lowercased() == sourceHash.lowercased(),
                      var document = try JSONValue.decode(Data(raw.utf8)).object else { throw DatabaseError.invalidMutation("consent.sourceHashMismatch") }
                var grants = document["consentGrants"]?.array ?? []
                grants.removeAll { $0["trackId"]?.string == trackId && $0["kind"]?.string == kindRaw }
                if allowed { grants.append(entry) }
                document["consentGrants"] = .array(grants)
                let encodedDoc = try CanonicalJSON.serialize(JSONValue.object(document).foundation)
                let next = try store.mutateProject(
                    projectID: pid,
                    expectedRevision: revision,
                    statements: [("UPDATE projects SET document=? WHERE id=?", [.text(encodedDoc), .text(pid)])]
                )
                return ["trackId": trackId, "kind": kind.rawValue, "allowed": "\(allowed)", "revision": "\(next)"]
            }
            await securityStore.setConsent(grant)
            return response

        case "diagnostics.inspect":
            let text = try await DiagnosticsExporter.inspect(db: db)
            return .success(requestId: req.requestId, result: ["report": text])

        case "diagnostics.export":
            guard let token = req.payload["destinationToken"], let redacted = req.jsonPayload?["redacted"]?.bool,
                  let destination = await securityStore.pickedExportDestination(token: token) else {
                throw DatabaseError.invalidMutation("diagnostics.destinationPermissionRequired")
            }
            let out = try await DiagnosticsExporter.export(db: db, to: destination, redacted: redacted)
            let expected = try CanonicalJSON.sha256Hex(fileAt: out)
            do {
                return try await db.requestTransaction(req) { _ in ["path": redacted ? DiagnosticsExporter.redactPersonalPaths(out.path) : out.path] }
            } catch {
                if (try? CanonicalJSON.sha256Hex(fileAt: out)) == expected { try? FileManager.default.removeItem(at: out) }
                throw error
            }

        default:
            return .failure(requestId: req.requestId, code: "UNBOUND_SUBSYSTEM", messageKey: "ipc.unbound_\(req.command)")
        }
    }
}
