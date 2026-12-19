import Foundation
import StudioFixtures

/// Bridges Swift `IPCCommandRouter` to the isolated Python `AudioEngine.worker_main` process
/// and SQLite persistence (`contracts/database_v1.sql` document schema) for Subsystem 3
/// (`asset.*`, `track.*`, `analysis.*`, `effect.*`, `routing.edit`, `automation.edit`, `intent.*` — 24 IPC commands).
public actor AudioEngineBridge {
    private let worker: WorkerSupervisor
    private let db: DatabaseStore
    private let repoRoot: URL
    private var isWorkerReady: Bool = false
    private var launchTask: Task<Void, Error>?
    private var launchGeneration = UUID()
    private var analyses: [String: (projectID: String?, worker: AudioEngineBridge, task: Task<IPCResponseEnvelope, Error>)] = [:]

    public init(db: DatabaseStore, repoRoot: URL = RegistryLoader.locateRepoRoot()) {
        self.worker = WorkerSupervisor()
        self.db = db
        self.repoRoot = repoRoot
    }

    nonisolated func independentWorkerSession() -> AudioEngineBridge {
        AudioEngineBridge(db: db, repoRoot: repoRoot)
    }

    public func ensureWorkerRunning() async throws {
        if let existing = launchTask {
            return try await existing.value
        }
        let identity = UUID()
        launchGeneration = identity
        let task = Task { [self] in
            let running = await self.worker.isRunning
            guard launchGeneration == identity else { throw CancellationError() }
            if running && self.isWorkerReady { return }
            try await self.startWorker(generation: identity)
        }
        launchTask = task
        do {
            try await task.value
            if launchGeneration == identity { launchTask = nil }
        } catch {
            if launchGeneration == identity { launchTask = nil }
            throw error
        }
    }

    private func startWorker(generation: UUID) async throws {
        try Task.checkCancellation()
        guard launchGeneration == generation else { throw CancellationError() }
        guard let runtime = RuntimeLocator.python(repoRoot: repoRoot) else { throw WorkerSupervisorError.processNotRunning }
        try await worker.launch(executableURL: runtime.executable, arguments: ["-m", "AudioEngine.worker_main"], workingDirectory: runtime.workingDirectory)
        guard launchGeneration == generation else { throw CancellationError() }
        let hello = try await worker.sendAndReceiveData(jsonData: Data(#"{"op":"hello"}"#.utf8), timeoutSeconds: 5)
        try Task.checkCancellation()
        guard launchGeneration == generation else { throw CancellationError() }
        let response = try decodeJSON(hello)
        guard response["ok"] as? Bool == true, response["version"] as? String == "6.0" else { await worker.stop(); throw WorkerSupervisorError.launchTokenMismatch }
        isWorkerReady = true
    }

    public func stopWorker() async {
        launchGeneration = UUID()
        isWorkerReady = false
        launchTask?.cancel()
        launchTask = nil
        await worker.stop()
    }

    public func callWorkerData(jsonData: Data, timeoutSeconds: TimeInterval = 30.0) async throws -> Data {
        try await ensureWorkerRunning()
        return try await worker.sendAndReceiveData(jsonData: jsonData, timeoutSeconds: timeoutSeconds)
    }

    /// Native-only, read-only measurement of the installed, verified playback pair.
    public func measurePlaybackPair(_ request: PlaybackLoudnessRequest, projectID: String,
                                    versionID: String?, memoryBudgetBytes: Int64 = 4 * 1_073_741_824) async throws -> PlaybackLoudnessMeasurement {
        let sources = request.sources
        guard sources.count == 2 else { return .init(gainA: 0, gainB: 0, reason: "unmeasured") }
        // The existing meter decodes a whole side. Reserve room for its filter/energy arrays;
        // oversized pairs remain playable at unity instead of risking worker memory pressure.
        guard memoryBudgetBytes > 0, sources.allSatisfy({
            Double($0.frames) * Double($0.channels) * 4 * 10 <= Double(memoryBudgetBytes)
        }) else { return .unavailable }
        if let versionID {
            let paths = try await db.verifiedVersionAudioOutputs(versionID: versionID, projectID: projectID)
            guard paths.original == sources[0].url.path, paths.processed == sources[1].url.path else {
                throw DatabaseError.scopeMismatch
            }
        } else if sources.contains(where: { $0.sha256 == nil }) {
            return .init(gainA: 0, gainB: 0, reason: "unmeasured")
        }
        var hashes: [String] = []
        var descriptors: [[String: Any]] = []
        for source in sources {
            try Task.checkCancellation()
            guard try PlaybackLoudnessRequest.Source.identity(at: source.url) == source.identity else {
                throw DatabaseError.integrityCheckFailed("playback.pairChanged")
            }
            let hash = try CanonicalJSON.sha256Hex(fileAt: source.url)
            guard source.sha256 == nil || source.sha256 == hash else { throw DatabaseError.integrityCheckFailed("playback.pairChanged") }
            hashes.append(hash)
            descriptors.append(["path": source.url.path, "sha256": hash, "frames": source.frames,
                                "rate": source.rate, "channels": source.channels])
        }
        // Cancellation stops only this measurement, never an import/analysis exchange.
        let session = independentWorkerSession()
        let responseData: Data
        do {
            responseData = try await session.callWorkerData(jsonData: encodeJSON(["op": "playback.measurePair", "sources": descriptors]), timeoutSeconds: 60)
        } catch { await session.stopWorker(); throw error }
        await session.stopWorker()
        let response = try decodeJSON(responseData)
        try Task.checkCancellation()
        for (index, source) in sources.enumerated() {
            guard try PlaybackLoudnessRequest.Source.identity(at: source.url) == source.identity,
                  try CanonicalJSON.sha256Hex(fileAt: source.url) == hashes[index] else {
                throw DatabaseError.integrityCheckFailed("playback.pairChanged")
            }
        }
        guard response["ok"] as? Bool == true else { throw DatabaseError.invalidMutation("playback.measurementFailed") }
        guard response["status"] as? String == "ready" else {
            let reason = response["reason"] as? String ?? "unmeasured"
            return .init(gainA: 0, gainB: 0, reason: ["format", "range", "unmeasured"].contains(reason) ? reason : "unmeasured")
        }
        guard response["method"] as? String == "bs1770_pair_v1",
              let a = response["lufsA"] as? Double, let b = response["lufsB"] as? Double,
              let ga = response["gainA"] as? Double, let gb = response["gainB"] as? Double,
              [a,b,ga,gb].allSatisfy(\.isFinite), ga >= -12, gb >= -12, ga <= 0, gb <= 0,
              abs(ga - (min(a,b)-a)) < 0.001, abs(gb - (min(a,b)-b)) < 0.001 else {
            throw DatabaseError.invalidMutation("playback.measurementFailed")
        }
        return .init(gainA: ga, gainB: gb, reason: nil, sourceHashes: hashes)
    }

    /// Revalidate the pinned measurement without decoding PCM or touching project data.
    public func verifyPlaybackPair(_ request: PlaybackLoudnessRequest) async -> PlaybackLoudnessMeasurement {
        guard let cached = request.cachedMeasurement, let hashes = cached.sourceHashes, hashes.count == 2,
              request.sources.count == 2, let deadline = request.deadline else { return .unavailable }
        func unchanged() -> Bool {
            request.sources.allSatisfy { (try? PlaybackLoudnessRequest.Source.identity(at: $0.url)) == $0.identity }
        }
        guard unchanged() else { return .init(gainA: 0, gainB: 0, reason: "changed") }
        guard ContinuousClock.now < deadline, !Task.isCancelled else {
            return .init(gainA: 0, gainB: 0, reason: "verificationFailed")
        }
        let session = independentWorkerSession()
        // The watchdog includes launch/hello time; it owns only this session.
        let watchdog = Task {
            do { try await ContinuousClock().sleep(until: deadline) } catch { return }
            await session.stopWorker()
        }
        defer { watchdog.cancel() }
        do {
            let raw = try await withTaskCancellationHandler {
                try await session.verifyPairData(request, hashes: hashes, deadline: deadline)
            } onCancel: { Task { await session.stopWorker() } }
            await session.stopWorker()
            try Task.checkCancellation()
            guard ContinuousClock.now < deadline else { throw WorkerSupervisorError.timeout }
            guard unchanged() else { return .init(gainA: 0, gainB: 0, reason: "changed") }
            let response = try decodeJSON(raw)
            if response["ok"] as? Bool == true, response["status"] as? String == "unavailable",
               response["reason"] as? String == "changed" { return .init(gainA: 0, gainB: 0, reason: "changed") }
            guard response["ok"] as? Bool == true, response["status"] as? String == "verified",
                  response["hashes"] as? [String] == hashes else { throw WorkerSupervisorError.invalidFrame }
            return cached
        } catch {
            await session.stopWorker()
            return .init(gainA: 0, gainB: 0, reason: unchanged() ? "verificationFailed" : "changed")
        }
    }

    private func verifyPairData(_ request: PlaybackLoudnessRequest, hashes: [String],
                                deadline: ContinuousClock.Instant) async throws -> Data {
        try Task.checkCancellation()
        guard ContinuousClock.now < deadline else { throw WorkerSupervisorError.timeout }
        try await ensureWorkerRunning()
        try Task.checkCancellation()
        let remaining = ContinuousClock.now.duration(to: deadline).components
        let seconds = Double(remaining.seconds) + Double(remaining.attoseconds) / 1e18
        guard seconds > 0 else { throw WorkerSupervisorError.timeout }
        let sources = zip(request.sources, hashes).map { ["path": $0.0.url.path, "sha256": $0.1] }
        // Send directly: a watchdog stop must never trigger another launch.
        return try await worker.sendAndReceiveData(jsonData: encodeJSON(["op": "playback.verifyPair",
            "sources": sources, "timeoutSeconds": min(10, seconds)]), timeoutSeconds: seconds)
    }

    private nonisolated func encodeJSON(_ dict: [String: Any]) throws -> Data {
        try JSONSerialization.data(withJSONObject: dict)
    }

    private nonisolated func decodeJSON(_ data: Data) throws -> [String: Any] {
        guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw WorkerSupervisorError.invalidFrame
        }
        return obj
    }

    private nonisolated func jsonString(_ dict: [String: Any]) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: dict, options: [.sortedKeys]),
              let str = String(data: data, encoding: .utf8) else { return "{}" }
        return str
    }

    private func parameterDefinitions(_ kind: String) throws -> [String: JSONValue] {
        let data = try Data(contentsOf: repoRoot.appendingPathComponent("registries/dsp_parameters.json"))
        let registry = try JSONValue.decode(data)
        guard let effect = registry["effects"]?.array?.first(where: { $0["id"]?.string == kind }) else {
            throw DatabaseError.invalidMutation("effect.unknownType")
        }
        return Dictionary(uniqueKeysWithValues: (effect["parameters"]?.array ?? []).compactMap { value in
            value["id"]?.string.map { ($0, value) }
        })
    }

    private func validateParameters(_ patch: [String: JSONValue], definitions: [String: JSONValue]) throws {
        for (key, value) in patch {
            guard let definition = definitions[key] else { throw DatabaseError.invalidMutation("effect.unknownParameter") }
            do { try NativeParameterSchema.validate(value, definition: definition) }
            catch { throw DatabaseError.invalidMutation("effect.invalidParameter") }
        }
    }

    private func performAnalysis(_ req: IPCRequestEnvelope) async throws -> IPCResponseEnvelope {
        try Task.checkCancellation()
        var inputs: [(id: String?, path: String, role: String?, hash: String?)] = []
        var revision = req.expectedRevision
        if let pid = req.projectId {
            let project = try await self.db.query("SELECT revision FROM projects WHERE id=?", params: [.text(pid)])
            guard let first = project.first, case .int(let actual) = first[0] else { throw DatabaseError.scopeMismatch }
            if let revision, revision != Int(actual) { throw DatabaseError.casConflict(entity: "project:\(pid)", expected: revision) }
            revision = Int(actual)
            let rows = try await self.db.query("SELECT t.id,t.document,a.document,a.sha256 FROM tracks t JOIN assets a ON a.id=t.asset_id AND a.project_id=t.project_id WHERE t.project_id=? ORDER BY t.rowid", params: [.text(pid)])
            for row in rows {
                guard case .text(let tid) = row[0], case .text(let trackJSON) = row[1], case .text(let assetJSON) = row[2], case .text(let hash) = row[3] else { throw DatabaseError.integrityCheckFailed("analysis.track") }
                if let requested = req.payload["trackId"], requested != tid { continue }
                let track = try self.decodeJSON(Data(trackJSON.utf8))
                let asset = try self.decodeJSON(Data(assetJSON.utf8))
                guard let path = asset["path"] as? String ?? track["path"] as? String else { throw DatabaseError.invalidMutation("analysis.sourceMissing") }
                let locked = (track["roleLocked"] as? Bool) == true || (track["roleLocked"] as? Int) == 1
                inputs.append((tid, path, locked ? track["role"] as? String : nil, hash))
            }
            if req.payload["trackId"] != nil && inputs.isEmpty { throw DatabaseError.scopeMismatch }
        } else if let path = req.payload["path"], req.jsonPayload == nil {
            inputs.append((nil, path, nil, nil))
        } else { throw DatabaseError.invalidMutation("analysis.projectRequired") }
        guard !inputs.isEmpty else { throw DatabaseError.invalidMutation("analysis.noTracks") }
        var analyses: [String: String] = [:]
        var statements: [(String, [SQLiteValue])] = []
        var last: [String: String] = [:]
        for input in inputs {
            try Task.checkCancellation()
            var payload: [String: Any] = ["op": "analysis.run", "path": input.path]
            if let id = input.id { payload["trackId"] = id }
            if let role = input.role { payload["lockedRole"] = role }
            let data = try await self.callWorkerData(jsonData: try self.encodeJSON(payload))
            try Task.checkCancellation()
            let response = try self.decodeJSON(data)
            guard (response["ok"] as? Bool) == true else { throw DatabaseError.invalidMutation("analysis.failed") }
            if let expected = input.hash, response["sha256"] as? String != expected { throw DatabaseError.invalidMutation("analysis.sourceChanged") }
            let roleObject = response["role"] as? [String: Any] ?? [:]
            let role = input.role ?? roleObject["role"] as? String ?? "other"
            let json = String(decoding: data, as: UTF8.self)
            last = ["role": role, "confidence": String((roleObject["confidence"] as? Double) ?? 0), "analysisJson": json]
            if let tid = input.id, let pid = req.projectId {
                analyses[tid] = json
                statements.append(("UPDATE tracks SET document=json_set(document,'$.analysis',json(?),'$.role',?) WHERE id=? AND project_id=?", [.text(json), .text(role), .text(tid), .text(pid)]))
            }
        }
        last["analysesJson"] = self.jsonString(analyses)
        if let pid = req.projectId, let revision {
            return try await self.db.requestTransaction(req) { [statements, last] store in
                try Task.checkCancellation()
                let next = try store.mutateProject(projectID: pid, expectedRevision: revision, statements: statements)
                var committed = last; committed["revision"] = String(next)
                return committed
            }
        }
        return .success(requestId: req.requestId, result: last)
    }

    private func runTrackedAnalysis(_ request: IPCRequestEnvelope) async throws -> IPCResponseEnvelope {
        let id = request.requestId
        guard analyses[id] == nil else { throw DatabaseError.invalidMutation("analysis.alreadyRunning") }
        let session = independentWorkerSession()
        let task = Task<IPCResponseEnvelope, Error> {
            do {
                let result = try await session.performAnalysis(request)
                await session.stopWorker()
                return result
            } catch {
                await session.stopWorker()
                throw error
            }
        }
        analyses[id] = (request.projectId, session, task)
        do {
            let result = try await task.value
            analyses.removeValue(forKey: id)
            return result
        } catch {
            analyses.removeValue(forKey: id)
            if task.isCancelled { return .failure(requestId: request.requestId, code: "CANCELLED", messageKey: "analysis.cancelled") }
            throw error
        }
    }

    private func cancelAnalysis(_ request: IPCRequestEnvelope) async -> IPCResponseEnvelope {
        guard let id = request.payload["jobId"], let operation = analyses[id], operation.projectID == request.projectId else {
            return .failure(requestId: request.requestId, code: "NOT_FOUND", messageKey: "analysis.notRunning")
        }
        operation.task.cancel()
        await operation.worker.stopWorker()
        let committed = (try? await operation.task.value)?.ok == true
        analyses.removeValue(forKey: id)
        return .success(requestId: request.requestId, result: ["jobId": id, "cancelled": committed ? "false" : "true", "state": committed ? "completed" : "cancelled"])
    }


    private func mutateEffect(_ req: IPCRequestEnvelope) async throws -> IPCResponseEnvelope {
        guard let pid = req.projectId, let revision = req.expectedRevision,
              let requestedID = req.payload["effectId"], !requestedID.isEmpty else {
            throw DatabaseError.invalidMutation("effect.targetAndRevisionRequired")
        }
        var rowID = requestedID
        var rows = try await db.query("SELECT document FROM effects WHERE id=? AND project_id=?", params: [.text(rowID), .text(pid)])
        var checks: [(String, [SQLiteValue])] = []
        var targetTrack: String?
        var targetBus: String?
        var inferredEffectType = req.payload["effectType"] ?? requestedID
        let resolveTarget: (String) async throws -> Void = { candidate in
            let tRows = try await self.db.query("SELECT 1 FROM tracks WHERE id=? AND project_id=?", params: [.text(candidate), .text(pid)])
            if !tRows.isEmpty {
                targetTrack = candidate
                checks.append(("SELECT 1 FROM tracks WHERE id=? AND project_id=?", [.text(candidate), .text(pid)]))
            } else {
                let bRows = try await self.db.query("SELECT 1 FROM buses WHERE id=? AND project_id=?", params: [.text(candidate), .text(pid)])
                if !bRows.isEmpty {
                    targetBus = candidate
                    checks.append(("SELECT 1 FROM buses WHERE id=? AND project_id=?", [.text(candidate), .text(pid)]))
                }
            }
        }
        if rows.isEmpty, let target = req.payload["trackId"], !target.isEmpty {
            rowID = requestedID.contains("::") ? requestedID : "\(target)::\(requestedID)"
            rows = try await db.query("SELECT document FROM effects WHERE id=? AND project_id=?", params: [.text(rowID), .text(pid)])
            if rows.isEmpty {
                try await resolveTarget(target)
            }
        } else if rows.isEmpty, let sepRange = requestedID.range(of: "::") {
            let target = String(requestedID[..<sepRange.lowerBound])
            let etype = String(requestedID[sepRange.upperBound...])
            if !target.isEmpty && !etype.isEmpty {
                rowID = requestedID
                inferredEffectType = etype
                try await resolveTarget(target)
            }
        }
        let existed = !rows.isEmpty
        var document: [String: JSONValue]
        if let value = rows.first?.first, case .text(let raw) = value,
           let decoded = try JSONValue.decode(Data(raw.utf8)).object { document = decoded }
        else if !existed, (targetTrack != nil || targetBus != nil) { document = ["id": .string(rowID), "effectType": .string(inferredEffectType), "mode": .string("auto"), "locked": .bool(false)] }
        else { throw DatabaseError.scopeMismatch }
        let kind = document["type"]?.string ?? document["effectType"]?.string ?? document["effectId"]?.string ?? inferredEffectType
        let definitions = try parameterDefinitions(kind)
        let preservesSourceParameters = req.command == "effect.setParams" && ["offset_phase", "parallel_compression"].contains(kind)
        var parameters = document["params"]?.object ?? [:]
        if preservesSourceParameters {
            parameters = try NativeEffectState.mergedParameters(.object(document), strictContainers: true)
        } else if parameters.isEmpty, let raw = document["paramsJson"]?.string {
            guard let legacy = try JSONValue.decode(Data(raw.utf8)).object else { throw DatabaseError.integrityCheckFailed("Invalid effect parameters") }
            parameters = legacy
        }
        let globallyLocked = document["locked"]?.bool ?? (document["locked"]?.string == "true")
        var locks = document["locks"]?.object ?? [:]
        for key in document["paramLocks"]?.array?.compactMap(\.string) ?? [] { locks[key] = .bool(true) }
        var bands = document["bands"]?.array ?? []
        func readPatch() throws -> [String: JSONValue] {
            if let values = req.jsonPayload?["params"]?.object { return values }
            guard let raw = req.payload["paramsJson"] ?? req.payload["params"],
                  let values = try JSONValue.decode(Data(raw.utf8)).object else { throw DatabaseError.invalidMutation("effect.paramsRequired") }
            return values
        }
        switch req.command {
        case "effect.setMode":
            guard let mode = req.payload["mode"], ["auto", "manual", "off"].contains(mode) else { throw DatabaseError.invalidMutation("effect.invalidMode") }
            document["mode"] = .string(mode)
        case "effect.lock":
            guard let raw = req.payload["locked"], ["true", "false"].contains(raw) else { throw DatabaseError.invalidMutation("effect.lockValueRequired") }
            if let path = req.payload["parameterPath"] {
                guard definitions[path] != nil else { throw DatabaseError.invalidMutation("effect.unknownParameter") }
                locks[path] = .bool(raw == "true"); document["locks"] = .object(locks)
                document["paramLocks"] = .array(locks.filter { $0.value == .bool(true) }.keys.sorted().map(JSONValue.string))
            } else if req.jsonPayload == nil { document["locked"] = .bool(raw == "true") }
            else { throw DatabaseError.invalidMutation("effect.parameterPathRequired") }
        case "effect.setParams":
            let patch = try readPatch(); try validateParameters(patch, definitions: definitions)
            if let bandID = req.payload["bandId"] {
                guard kind == "parametric_eq", let index = bands.firstIndex(where: { $0["id"]?.string == bandID }),
                      var band = bands[index].object else { throw DatabaseError.invalidMutation("effect.bandNotFound") }
                var bandParams = band["params"]?.object ?? [:]
                for (key, value) in patch {
                    guard !(globallyLocked || locks[key]?.bool == true || band["locked"]?.bool == true) || bandParams[key] == value else { throw DatabaseError.invalidMutation("effect.parameterLocked") }
                    bandParams[key] = value
                }
                band["params"] = .object(bandParams)
                bands[index] = .object(band)
                document["bands"] = .array(bands)
            } else {
                for (key, value) in patch {
                    guard !(globallyLocked || locks[key]?.bool == true) || parameters[key] == value else { throw DatabaseError.invalidMutation("effect.parameterLocked") }
                    parameters[key] = value
                }
                if preservesSourceParameters { try validateParameters(parameters, definitions: definitions) }
                document["params"] = .object(parameters); document.removeValue(forKey: "paramsJson")
            }
        case "effect.reset":
            guard !globallyLocked else { throw DatabaseError.invalidMutation("effect.parameterLocked") }
            for (key, definition) in definitions where locks[key]?.bool != true { parameters[key] = definition["default"] ?? .null }
            document["params"] = .object(parameters); document.removeValue(forKey: "paramsJson")
        case "effect.bandAdd", "effect.bandRemove":
            guard kind == "parametric_eq", !globallyLocked else { throw DatabaseError.invalidMutation("effect.bandEditUnavailable") }
            if req.command == "effect.bandAdd" {
                let patch = try readPatch(); try validateParameters(patch, definitions: definitions)
                bands.append(.object(["id": .string(UUID().uuidString), "params": .object(patch), "locked": .bool(false)]))
            } else {
                guard let bandID = req.payload["bandId"], let index = bands.firstIndex(where: { $0["id"]?.string == bandID }) else { throw DatabaseError.invalidMutation("effect.bandNotFound") }
                guard bands[index]["locked"]?.bool != true else { throw DatabaseError.invalidMutation("effect.parameterLocked") }
                bands.remove(at: index)
            }
            document["bands"] = .array(bands)
        default: throw DatabaseError.invalidMutation("effect.unknownMutation")
        }
        let encoded = try CanonicalJSON.serialize(JSONValue.object(document).foundation)
        let statements: [(String, [SQLiteValue])]
        if existed {
            checks.append(("SELECT 1 FROM effects WHERE id=? AND project_id=?", [.text(rowID), .text(pid)]))
            statements = [("UPDATE effects SET document=? WHERE id=? AND project_id=?", [.text(encoded), .text(rowID), .text(pid)])]
        } else {
            guard targetTrack != nil || targetBus != nil else { throw DatabaseError.scopeMismatch }
            statements = [("INSERT INTO effects(id,project_id,target_track_id,target_bus_id,document) VALUES(?,?,?,?,?)", [
                .text(rowID),
                .text(pid),
                targetTrack.map(SQLiteValue.text) ?? .null,
                targetBus.map(SQLiteValue.text) ?? .null,
                .text(encoded),
            ])]
        }
        return try await db.requestTransaction(req) { [checks, statements, rowID, parameters, targetTrack] store in
            for key in ["pitch.region", "timing.region", "noise_reduction.region", "breath.region"] where parameters[key]?.object != nil {
                let bounds = try store.query("SELECT t.document,a.document,p.sample_rate FROM tracks t JOIN assets a ON a.id=t.asset_id JOIN projects p ON p.id=t.project_id WHERE t.project_id=? AND t.id=COALESCE(?,(SELECT target_track_id FROM effects WHERE id=? AND project_id=?))", params: [.text(pid), targetTrack.map(SQLiteValue.text) ?? .null, .text(rowID), .text(pid)])
                guard let row = bounds.first, case .text(let tr) = row[0], case .text(let ar) = row[1], case .int(let projectRate) = row[2], projectRate > 0 else { throw DatabaseError.invalidMutation("effect.regionRequiresTrack") }
                let track = try JSONValue.decode(Data(tr.utf8)), asset = try JSONValue.decode(Data(ar.utf8))
                let rate = Double(projectRate)
                let offset = track["offsetFrames"]?.integer ?? Int64(((track["offsetMs"]?.number ?? 0) * rate / 1000).rounded())
                let length = Int64(((asset["frames"]?.number ?? 0) * rate / (asset["sampleRate"]?.number ?? asset["rate"]?.number ?? rate)).rounded())
                guard let start = parameters[key]?["startFrame"]?.integer, let end = parameters[key]?["endFrame"]?.integer, start >= offset, end <= offset + length else { throw DatabaseError.invalidMutation("effect.regionOutsideTrack") }
            }
            let next = try store.mutateProject(projectID: pid, expectedRevision: revision, checks: checks, statements: statements)
            if ["offset_phase","parallel_compression"].contains(kind) {
                try RoutingGraph.validateDSPBindings(archive:store.projectArchive(projectID:pid),repoRoot:store.repoRoot,strictEffects:[rowID])
            }
            return ["effectId": rowID, "effectType": kind, "revision": String(next), "persisted": "true"]
        }
    }

    private func mutateTrack(_ req: IPCRequestEnvelope) async throws -> IPCResponseEnvelope {
        guard let pid = req.projectId, let revision = req.expectedRevision else {
            throw DatabaseError.invalidMutation("track.projectAndRevisionRequired")
        }
        var checks: [(String, [SQLiteValue])] = []
        var statements: [(String, [SQLiteValue])] = []
        var result: [String: String] = [:]
        let roleData = try Data(contentsOf: repoRoot.appendingPathComponent("registries/role_profiles.json"))
        let roles = try JSONSerialization.jsonObject(with: roleData) as? [String: Any] ?? [:]
        if req.command == "track.setRoles" {
            let edits: [String: String]
            if let typed = req.jsonPayload?["roles"]?.array {
                var values: [String: String] = [:]
                for item in typed {
                    guard let id = item["trackId"]?.string, let role = item["role"]?.string, values[id] == nil else { throw DatabaseError.invalidMutation("track.duplicateRoleTarget") }
                    values[id] = role
                }
                edits = values
            } else if let raw = req.payload["rolesJson"], let values = try JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: String] { edits = values }
            else { throw DatabaseError.invalidMutation("track.rolesRequired") }
            guard !edits.isEmpty else { throw DatabaseError.invalidMutation("track.rolesRequired") }
            for (tid, role) in edits {
                guard roles[role] != nil else { throw DatabaseError.invalidMutation("track.invalidRole") }
                checks.append(("SELECT 1 FROM tracks WHERE id=? AND project_id=?", [.text(tid), .text(pid)]))
                statements.append(("UPDATE tracks SET document=json_set(document,'$.role',?,'$.roleLocked',json('true')) WHERE id=? AND project_id=?", [.text(role), .text(tid), .text(pid)]))
            }
            result["updated"] = String(edits.count)
        } else {
            guard let tid = req.payload["trackId"], !tid.isEmpty else { throw DatabaseError.invalidMutation("track.idRequired") }
            checks.append(("SELECT 1 FROM tracks WHERE id=? AND project_id=?", [.text(tid), .text(pid)]))
            result["trackId"] = tid
            var field = ""
            var value = SQLiteValue.null
            switch req.command {
            case "track.setRole":
                guard let role = req.payload["role"], roles[role] != nil else { throw DatabaseError.invalidMutation("track.invalidRole") }
                statements.append(("UPDATE tracks SET document=json_set(document,'$.role',?,'$.roleLocked',json('true')) WHERE id=? AND project_id=?", [.text(role), .text(tid), .text(pid)]))
                result["role"] = role
            case "track.setGain", "track.setPan":
                field = req.command == "track.setGain" ? "gainDb" : "pan"
                guard let number = req.payload[field].flatMap(Double.init), number.isFinite,
                      (field == "gainDb" ? -24.0...24.0 : -1.0...1.0).contains(number) else {
                    throw DatabaseError.invalidMutation("track.outOfRange")
                }
                value = .double(number); result[field] = String(number)
            case "track.setMute":
                guard let raw = req.payload["renderMute"] ?? req.payload["muted"], ["true", "false", "0", "1"].contains(raw) else {
                    throw DatabaseError.invalidMutation("track.muteValueRequired")
                }
                let muted = raw == "true" || raw == "1"
                statements.append(("UPDATE tracks SET document=json_set(document,'$.muted',?,'$.renderMute',json(?)) WHERE id=? AND project_id=?", [.int(muted ? 1 : 0), .text(muted ? "true" : "false"), .text(tid), .text(pid)]))
                result["muted"] = muted ? "true" : "false"
            case "track.setOffset":
                let project = try await db.query("SELECT sample_rate FROM projects WHERE id=?", params: [.text(pid)])
                guard let item = project.first?.first, case .int(let rate) = item, rate > 0 else { throw DatabaseError.scopeMismatch }
                let frames: Int64
                if let raw = req.payload["offsetFrames"], let parsed = Int64(raw) { frames = parsed }
                else if let ms = req.payload["offsetMs"].flatMap(Double.init), ms.isFinite, abs(ms) < 1e9 {
                    frames = Int64((ms * Double(rate) / 1000).rounded())
                } else { throw DatabaseError.invalidMutation("track.offsetRequired") }
                statements.append(("UPDATE tracks SET document=json_set(document,'$.offsetFrames',?,'$.offsetMs',?) WHERE id=? AND project_id=?", [.int(frames), .double(Double(frames) * 1000 / Double(rate)), .text(tid), .text(pid)]))
                result["offsetFrames"] = String(frames)
            case "track.setRouting":
                guard let bus = req.payload["groupBusId"] ?? req.payload["bus"] else { throw DatabaseError.invalidMutation("track.busRequired") }
                checks.append(("SELECT 1 FROM buses WHERE id=? AND project_id=?", [.text(bus), .text(pid)]))
                statements.append(("UPDATE tracks SET bus_id=?,document=json_set(document,'$.busId',?) WHERE id=? AND project_id=?", [.text(bus), .text(bus), .text(tid), .text(pid)]))
                result["bus"] = bus
            default: throw DatabaseError.invalidMutation("track.unknownMutation")
            }
            if !field.isEmpty {
                statements.append(("UPDATE tracks SET document=json_set(document,'$.\(field)',?) WHERE id=? AND project_id=?", [value, .text(tid), .text(pid)]))
            }
        }
        return try await db.requestTransaction(req) { [checks, statements, result] store in
            let next = try store.mutateProject(projectID: pid, expectedRevision: revision, checks: checks, statements: statements)
            var committed = result; committed["revision"] = String(next)
            return committed
        }
    }

    private func mutateAutomation(_ request: IPCRequestEnvelope) async throws -> IPCResponseEnvelope {
        try await db.editAutomation(request)
    }

    private func prepareAudioAsset(token: String, index: Int, security: SecurityBookmarkStore) async throws -> PreparedAssetImport {
        guard let url = await security.resolveURL(token: token), FileManager.default.isReadableFile(atPath: url.path) else { throw DatabaseError.invalidMutation("asset.permissionRequired") }
        let response = try decodeJSON(try await callWorkerData(jsonData: encodeJSON(["op": "asset.import", "path": url.path])))
        guard response["ok"] as? Bool == true, let hash = response["sha256"] as? String, hash.count == 64,
              let rate = response["sampleRate"] as? Int, rate > 0, let channels = response["channels"] as? Int, channels > 0,
              let frames = response["frames"] as? Int, frames > 0 else { throw DatabaseError.invalidMutation((response["error"] as? String) ?? "asset.invalidAudio") }
        // Bind the prepared metadata to the bytes that will be referenced at commit.
        guard try CanonicalJSON.sha256Hex(fileAt: url) == hash else { throw DatabaseError.invalidMutation("asset.sourceChanged") }
        let document = try CanonicalJSON.serialize(["path": url.path, "sampleRate": rate, "channels": channels, "frames": frames,
            "bytes": response["bytes"] ?? 0, "durationSec": response["durationSec"] ?? 0, "format": response["format"] ?? "WAV",
            "status": "READY", "waveformPeaks": (response["waveform"] as? [String: Any])?["peaks64"] ?? []])
        return PreparedAssetImport(index: index, token: token, path: url.path, sha256: hash,
                                   assetID: UUID().uuidString, trackID: UUID().uuidString, document: document)
    }

    private func importAssetBatch(_ request: IPCRequestEnvelope, security: SecurityBookmarkStore) async throws -> IPCResponseEnvelope {
        guard let pid = request.projectId, let revision = request.expectedRevision,
              let tokens = request.jsonPayload?["fileTokens"]?.array?.compactMap(\.string), !tokens.isEmpty else { throw DatabaseError.invalidMutation("asset.filesAndRevisionRequired") }
        let rows = try await db.query("SELECT revision FROM projects WHERE id=?", params: [.text(pid)])
        guard let row = rows.first else { throw DatabaseError.scopeMismatch }
        guard row[0] == .int(Int64(revision)) else { throw DatabaseError.casConflict(entity: "project:\(pid)", expected: revision) }
        var prepared: [PreparedAssetImport] = [], reports: [JSONValue] = []
        for (index, token) in tokens.enumerated() {
            do {
                prepared.append(try await prepareAudioAsset(token: token, index: index, security: security))
                reports.append(.object(["fileToken": .string(token), "status": .string("prepared")]))
            } catch {
                reports.append(.object(["fileToken": .string(token), "status": .string("failed"), "error": .string(error.localizedDescription)]))
            }
        }
        return try await db.commitAssetImports(prepared, reports: reports, request: request)
    }

    public func registerHandlers(on router: IPCCommandRouter) async {
        let securityStore=router.securityStore
        // 1. asset.* (5)
        await router.registerHandler(for: "asset.import") { [self] req in
            if req.jsonPayload != nil { return try await importAssetBatch(req, security: securityStore) }
            guard let path = req.payload["path"], !path.isEmpty else {
                return .failure(requestId: req.requestId, code: "INVALID_ARGUMENT", messageKey: "asset.import.missingPath")
            }
            let reqData = try self.encodeJSON(["op": "asset.import", "path": path])
            let resp = try self.decodeJSON(try await self.callWorkerData(jsonData: reqData))
            guard (resp["ok"] as? Bool) == true else {
                return .failure(requestId: req.requestId, code: "ASSET_IMPORT_FAILED", messageKey: (resp["error"] as? String) ?? "asset.import.failed")
            }
            let assetId = req.payload["assetId"] ?? "asset-\(UUID().uuidString.prefix(8))"
            let trackId = req.payload["trackId"] ?? "track-\(UUID().uuidString.prefix(8))"
            let sha = (resp["sha256"] as? String) ?? ""
            let sr = (resp["sampleRate"] as? Int) ?? 48000
            let ch = (resp["channels"] as? Int) ?? 2
            let frames = (resp["frames"] as? Int) ?? 0
            let waveJson = (try? String(data: JSONSerialization.data(withJSONObject: resp["waveform"] ?? [:]), encoding: .utf8)) ?? "{}"
            guard let pid = req.projectId, let revision = req.expectedRevision else { throw DatabaseError.invalidMutation("asset.projectAndRevisionRequired") }
            let busId = "bus-master-\(pid)"
                let assetDoc = self.jsonString([
                    "path": path,
                    "bytes": (resp["bytes"] as? Int) ?? 0,
                    "durationSec": (resp["durationSec"] as? Double) ?? 0.0,
                    "sampleRate": sr,
                    "channels": ch,
                    "frames": frames,
                    "format": (resp["format"] as? String) ?? "WAV",
                    "status": "READY",
                    "waveformPeaks": (resp["waveform"] as? [String: Any])?["peaks64"] ?? [],
                ])
                let trackDoc = self.jsonString([
                    "name": URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent,
                    "path": path,
                    "role": req.payload["role"] ?? "other",
                    "gainDb": 0.0,
                    "pan": 0.0,
                    "muted": 0,
                    "offsetMs": 0.0,
                    "busId": busId,
                ])
                let statements: [(String, [SQLiteValue])] = [
                    ("INSERT OR IGNORE INTO buses(id, project_id, parent_id, document) VALUES (?, ?, NULL, '{\"name\":\"Master\",\"kind\":\"master\"}')", [.text(busId), .text(pid)]),
                    ("INSERT INTO assets(id, project_id, sha256, locator_token, document) VALUES (?, ?, ?, ?, ?)", [.text(assetId), .text(pid), .text(sha), .text(path), .text(assetDoc)]),
                    ("INSERT INTO tracks(id, project_id, asset_id, bus_id, document) VALUES (?, ?, ?, ?, ?)", [.text(trackId), .text(pid), .text(assetId), .text(busId), .text(trackDoc)]),
                ]
            let result = [
                "assetId": assetId,
                "trackId": trackId,
                "sampleRate": String(sr),
                "channels": String(ch),
                "frames": String(frames),
                "sha256": sha,
                "waveformJson": waveJson,
            ]
            return try await self.db.requestTransaction(req) { [statements, result] store in
                let next = try store.mutateProject(projectID: pid, expectedRevision: revision, statements: statements)
                var committed = result; committed["revision"] = String(next); return committed
            }
        }

        await router.registerHandler(for: "asset.validate") { [self] req in
            let path: String
            var expectedHash: String? = nil
            if let assetId = req.jsonPayload?["assetId"]?.string ?? req.payload["assetId"], !assetId.isEmpty {
                let rows: [[SQLiteValue]]
                if let pid = req.projectId {
                    rows = try await self.db.query("SELECT sha256, locator_token, document FROM assets WHERE id = ? AND project_id = ?", params: [.text(assetId), .text(pid)])
                } else {
                    rows = try await self.db.query("SELECT sha256, locator_token, document FROM assets WHERE id = ?", params: [.text(assetId)])
                }
                guard let row = rows.first, case .text(let sha) = row[0], case .text(let locator) = row[1], case .text(let docRaw) = row[2] else {
                    return .failure(requestId: req.requestId, code: "NOT_FOUND", messageKey: "asset.notFound")
                }
                expectedHash = sha
                let doc = try JSONValue.decode(Data(docRaw.utf8))
                if let p = doc["path"]?.string, !p.isEmpty { path = p }
                else if locator.hasPrefix("/") { path = locator }
                else if let resolved = await securityStore.resolveURL(token: locator) { path = resolved.path }
                else { return .failure(requestId: req.requestId, code: "PERMISSION_REQUIRED", messageKey: "asset.validate.permissionRequired") }
            } else if let directPath = req.payload["path"], !directPath.isEmpty {
                path = directPath
            } else {
                return .failure(requestId: req.requestId, code: "INVALID_ARGUMENT", messageKey: "asset.validate.missingAssetId")
            }
            let reqData = try self.encodeJSON(["op": "asset.import", "path": path])
            let resp = try self.decodeJSON(try await self.callWorkerData(jsonData: reqData))
            if (resp["ok"] as? Bool) == true {
                let actual = (resp["sha256"] as? String) ?? ""
                let hashMatched = expectedHash == nil || actual.lowercased() == expectedHash?.lowercased()
                return .success(requestId: req.requestId, result: [
                    "valid": hashMatched ? "true" : "false",
                    "hashMatched": hashMatched ? "true" : "false",
                    "sha256": actual,
                    "path": path,
                ])
            }
            return .failure(requestId: req.requestId, code: "ASSET_INVALID", messageKey: (resp["error"] as? String) ?? "asset.invalid")
        }

        await router.registerHandler(for: "asset.relink") { [self] req in
            guard let pid = req.projectId, let revision = req.expectedRevision, let assetId = req.payload["assetId"] else {
                throw DatabaseError.invalidMutation("asset.targetAndRevisionRequired")
            }
            let rows = try await self.db.query("SELECT sha256,document FROM assets WHERE id=? AND project_id=?", params: [.text(assetId), .text(pid)])
            guard let row = rows.first, case .text(let oldHash) = row[0], case .text(let raw) = row[1],
                  var document = try JSONValue.decode(Data(raw.utf8)).object else { throw DatabaseError.scopeMismatch }
            let path: String
            if let token = req.payload["fileToken"], let url = await securityStore.resolveURL(token: token) { path = url.path }
            else if req.jsonPayload == nil, let localPath = req.payload["path"] { path = localPath }
            else { return .failure(requestId: req.requestId, code: "PERMISSION_REQUIRED", messageKey: "asset.relink.permissionRequired") }
            guard FileManager.default.isReadableFile(atPath: path) else {
                return .failure(requestId: req.requestId, code: "SOURCE_MISSING", messageKey: "asset.sourceMissing")
            }
            let response = try self.decodeJSON(try await self.callWorkerData(jsonData: self.encodeJSON(["op": "asset.import", "path": path])))
            guard response["ok"] as? Bool == true, let newHash = response["sha256"] as? String else {
                return .failure(requestId: req.requestId, code: "INVALID_SOURCE", messageKey: "asset.invalidSource")
            }
            guard newHash == oldHash || req.payload["acceptChangedSource"] == "true" else {
                return .failure(requestId: req.requestId, code: "SOURCE_CHANGED", messageKey: "asset.confirmChangedSource")
            }
            document["path"] = .string(path); document["status"] = .string("READY")
            for key in ["sampleRate", "channels", "frames", "bytes", "durationSec", "format"] {
                if let value = response[key] { document[key] = try JSONValue.decode(JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed])) }
            }
            if let waveObj = response["waveform"] as? [String: Any], let peaks = waveObj["peaks64"] as? [Double] {
                document["waveformPeaks"] = .array(peaks.map(JSONValue.number))
            }
            let encoded = try CanonicalJSON.serialize(JSONValue.object(document).foundation)
            return try await self.db.requestTransaction(req) { store in
                let next = try store.mutateProject(projectID: pid, expectedRevision: revision,
                    checks: [("SELECT 1 FROM assets WHERE id=? AND project_id=? AND sha256=?", [.text(assetId), .text(pid), .text(oldHash)])],
                    statements: [
                        ("UPDATE assets SET sha256=?,locator_token=?,document=? WHERE id=? AND project_id=?", [.text(newHash), .text(req.payload["fileToken"] ?? path), .text(encoded), .text(assetId), .text(pid)]),
                        ("UPDATE tracks SET document=json_set(document,'$.path',?,'$.analysis',NULL) WHERE asset_id=? AND project_id=?", [.text(path), .text(assetId), .text(pid)]),
                    ])
                return ["assetId":assetId,"path":path,"sha256":newHash,"revision":String(next),"status":"READY"]
            }
        }

        await router.registerHandler(for: "asset.remove") { [self] req in
            guard let pid = req.projectId, let revision = req.expectedRevision, let trackID = req.payload["trackId"],
                  let token = req.payload["confirmationToken"] else { throw DatabaseError.invalidMutation("asset.confirmationRequired") }
            let hash = try await db.assetRemovalConfirmationHash(projectID: pid, trackID: trackID, expectedRevision: revision)
            guard await securityStore.isConfirmationAllowed(token: token, action: "asset.remove", entityID: trackID, contentHash: hash) else { throw DatabaseError.invalidMutation("asset.confirmationRequired") }
            return try await db.mutateAsset(req, confirmedHash: hash)
        }
        await router.registerHandler(for: "asset.duplicate") { [self] req in
            try await db.mutateAsset(req)
        }

        // All track mutations share ownership, CAS and invalidation in the database actor.
        for command in ["track.setRole", "track.setRoles", "track.setOffset", "track.setGain", "track.setPan", "track.setMute", "track.setRouting"] {
            await router.registerHandler(for: command) { [self] req in
                try await self.mutateTrack(req)
            }
        }

        for command in ["effect.setMode", "effect.setParams", "effect.lock", "effect.reset", "effect.bandAdd", "effect.bandRemove"] {
            await router.registerHandler(for: command) { [self] request in
                if request.command == "effect.reset" {
                    guard let projectID = request.projectId, let effectID = request.payload["effectId"], let token = request.payload["confirmationToken"],
                          await router.securityStore.isConfirmationAllowed(token: token, action: request.command, entityID: effectID, contentHash: projectID) else {
                        throw DatabaseError.invalidMutation("effect.confirmationRequired")
                    }
                }
                return try await self.mutateEffect(request)
            }
        }

        // 4. routing.edit & automation.edit (2) — real SQLite persistence + cycle guard
        await router.registerHandler(for: "routing.edit") { [self] req in
            guard let pid = req.projectId, let revision = req.expectedRevision else { throw DatabaseError.invalidMutation("routing.projectAndRevisionRequired") }
            let operation = req.payload["operation"] ?? "add"
            guard ["add", "update", "remove"].contains(operation) else { throw DatabaseError.invalidMutation("routing.invalidOperation") }
            let edge: [String: JSONValue]
            if let typed = req.jsonPayload?["edge"]?.object { edge = typed }
            else if let raw = req.payload["edge"], let typed = try JSONValue.decode(Data(raw.utf8)).object { edge = typed }
            else if req.jsonPayload == nil, let source = req.payload["src"], let destination = req.payload["dst"] {
                edge = ["id": .string("edge-\(source)-\(destination)"), "sourceId": .string(source), "destId": .string(destination), "type": .string("audio"), "gainDb": .integer(0), "prePost": .string("post"), "enabled": .bool(true)]
            } else { throw DatabaseError.invalidMutation("routing.edgeRequired") }
            guard let id = edge["id"]?.string, let source = edge["sourceId"]?.string, let destination = edge["destId"]?.string else { throw DatabaseError.invalidMutation("routing.invalidEdge") }
            let nodeRows = try await self.db.query("SELECT id FROM tracks WHERE project_id=? UNION SELECT id FROM buses WHERE project_id=?", params: [.text(pid), .text(pid)])
            let nodes = Set(nodeRows.compactMap { row -> String? in if case .text(let id) = row[0] { return id }; return nil })
            guard nodes.contains(source), nodes.contains(destination) else { throw DatabaseError.scopeMismatch }
            let existing = try await self.db.query("SELECT id,document FROM routing_edges WHERE project_id=?", params: [.text(pid)])
            let found = existing.contains { $0.first == .text(id) }
            guard operation == "add" ? !found : found else { throw DatabaseError.invalidMutation("routing.edgeStateMismatch") }
            var edges: [(String, String)] = []
            let trackBuses = try await self.db.query("SELECT id,bus_id FROM tracks WHERE project_id=?", params: [.text(pid)])
            for row in trackBuses { if case .text(let a) = row[0], case .text(let b) = row[1] { edges.append((a,b)) } }
            let parents = try await self.db.query("SELECT id,parent_id FROM buses WHERE project_id=? AND parent_id IS NOT NULL", params: [.text(pid)])
            for row in parents { if case .text(let a) = row[0], case .text(let b) = row[1] { edges.append((a,b)) } }
            for row in existing where row[0] != .text(id) {
                guard case .text(let raw) = row[1], let object = try JSONValue.decode(Data(raw.utf8)).object else { throw DatabaseError.integrityCheckFailed("Invalid routing edge") }
                if object["enabled"]?.bool == false { continue }
                guard let a = object["sourceId"]?.string ?? object["src"]?.string, let b = object["destId"]?.string ?? object["dst"]?.string else { throw DatabaseError.integrityCheckFailed("Invalid routing endpoints") }
                edges.append((a,b))
            }
            if operation != "remove", edge["enabled"]?.bool != false { edges.append((source,destination)) }
            if operation != "remove" { try RoutingGraph.validate(nodes: nodes, edges: edges) }
            let statements: [(String, [SQLiteValue])]
            if operation == "remove" { statements = [("DELETE FROM routing_edges WHERE id=? AND project_id=?", [.text(id), .text(pid)])] }
            else {
                let document = try CanonicalJSON.serialize(JSONValue.object(edge).foundation)
                statements = operation == "add"
                    ? [("INSERT INTO routing_edges(id,project_id,document) VALUES(?,?,?)", [.text(id), .text(pid), .text(document)])]
                    : [("UPDATE routing_edges SET document=? WHERE id=? AND project_id=?", [.text(document), .text(id), .text(pid)])]
            }
            return try await self.db.requestTransaction(req) { store in
                let next = try store.mutateProject(projectID: pid, expectedRevision: revision, statements: statements)
                try RoutingGraph.validateDSPBindings(archive:store.projectArchive(projectID:pid),repoRoot:store.repoRoot,strictEffects:[])
                return ["edgeId": id, "revision": String(next), "accepted": "true"]
            }
        }

        await router.registerHandler(for:"automation.edit") { [self] request in try await self.mutateAutomation(request) }

        // 5. analysis.* (2)
        await router.registerHandler(for: "analysis.run") { [self] req in try await self.runTrackedAnalysis(req) }

        await router.registerHandler(for: "analysis.cancel") { [self] req in await self.cancelAnalysis(req) }

        // Parsing produces a draft; only the revision-checked apply mutates the project.
        await router.registerHandler(for:"intent.parse") { [self] request in
            guard let text=request.payload["text"],!text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty else { throw DatabaseError.invalidMutation("intent.textRequired") }
            var project:JSONValue = .object([:])
            if let pid=request.projectId {
                let rows=try await self.db.query("SELECT document FROM projects WHERE id=?",params:[.text(pid)])
                guard let row=rows.first,case .text(let raw)=row[0] else { throw DatabaseError.scopeMismatch }
                project=try JSONValue.decode(Data(raw.utf8))
            }
            var draft=ProjectIntent.read(document:project).object!
            let input:JSONValue = .object(["op":.string("intent.parse"),"text":.string(text),"goals":draft["goals"]!])
            let parsed=try JSONValue.decode(await self.callWorkerData(jsonData:JSONEncoder().encode(input)))
            guard parsed["ok"] == .bool(true),let result=parsed["intent"] else { throw DatabaseError.invalidMutation("intent.parseFailed") }
            var status=result["status"]?.string ?? "INTENT_UNSUPPORTED"
            draft["goals"]=result["goals"] ?? draft["goals"]
            if let style=result["styleTarget"]?.string { draft["styleTarget"] = .string(style.lowercased()) }
            // Text cannot enable pitch or timing permissions.
            if let delta=result["loudnessDeltaLU"]?.number,delta != 0 {
                if var loudness=draft["loudness"]?.object,let target=loudness["targetLUFS"]?.number {
                    loudness["targetLUFS"] = .number(min(-6,max(-30,target+delta)))
                    loudness["mode"] = .string("custom");draft["loudness"] = .object(loudness)
                } else { status="INTENT_PARTIAL" }
            }
            try ProjectIntent.validate(.object(draft),repoRoot:self.repoRoot)
            return .success(requestId:request.requestId,result:["status":status,"intentJson":try CanonicalJSON.serialize(JSONValue.object(draft).foundation),"goalsJson":try CanonicalJSON.serialize(draft["goals"]!.foundation),"detailsJson":try CanonicalJSON.serialize(result.foundation)])
        }
        await router.registerHandler(for:"intent.apply") { [self] request in
            guard let pid=request.projectId,let revision=request.expectedRevision,
                  let intent=request.jsonPayload?["intent"] else { throw DatabaseError.invalidMutation("intent.projectRevisionAndDraftRequired") }
            try ProjectIntent.validate(intent,repoRoot:self.repoRoot)
            guard !(intent["permissions"]?.array ?? []).contains(where: { $0["allowed"] == .bool(true) }) else { throw DatabaseError.invalidMutation("intent.nativeConsentLedgerRequired") }
            let reference: PreparedAssetImport?
            if case let .reference(token, _) = request.nativeIntentEdit {
                reference = try await self.prepareAudioAsset(token: token, index: 0, security: securityStore)
            } else { reference = nil }
            return try await self.db.requestTransaction(request) { store in
                var updated = intent
                let edits = try store.intentEditStatements(request, intent: &updated, reference: reference)
                let encoded = try CanonicalJSON.serialize(updated.foundation)
                let goals = try CanonicalJSON.serialize(updated["goals"]!.foundation)
                let next=try store.mutateProject(projectID:pid,expectedRevision:revision,statements:edits + [("UPDATE projects SET document=json_set(document,'$.intent',json(?),'$.intentGoals',json(?)) WHERE id=?",[.text(encoded),.text(goals),.text(pid)])])
                return ["status":"INTENT_OK","applied":"true","revision":String(next),"intentJson":encoded,"goalsJson":goals]
            }
        }
    }
}
