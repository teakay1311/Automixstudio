import Foundation
import Darwin
import StudioFixtures

/// Coordinates Mixing, Mastering, QC, and Audio Export across `AudioEngineBridge` and `DatabaseStore`
/// (`processing.*` 12 commands + `export.*` 3 commands = 15 IPC commands).
public actor ProcessingExportCoordinator {
    let db: DatabaseStore
    let bridge: AudioEngineBridge
    let renderBridge: AudioEngineBridge
    let resources: ResourceManager
    let fsm: StateMachineEngine
    var activeTask: Task<Void, Never>?
    var activeJobID: String?
    var activeExportBridges: [String: AudioEngineBridge] = [:]
    var schedulerLockFD:Int32?
    var schedulerReady=false
    var wakeTask:Task<Void,Never>?

    deinit { if let schedulerLockFD { close(schedulerLockFD) } }

    public init(db: DatabaseStore, bridge: AudioEngineBridge, resources: ResourceManager = ResourceManager()) throws {
        self.db = db; self.bridge = bridge; self.resources = resources
        self.renderBridge = bridge.independentWorkerSession()
        self.fsm = try StateMachineEngine()
    }

    nonisolated func encodeJSON(_ dict: [String: Any]) throws -> Data {
        try JSONSerialization.data(withJSONObject: dict)
    }

    nonisolated func decodeJSON(_ data: Data) throws -> [String: Any] {
        guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw WorkerSupervisorError.invalidFrame
        }
        return obj
    }

    private func takeActiveExportBridge(id: String) -> AudioEngineBridge? {
        activeExportBridges.removeValue(forKey: id)
    }

    public func registerHandlers(on router: IPCCommandRouter) async {
        if !schedulerReady {
            do { try await initializeScheduler() }
            catch { schedulerReady=false }
        }
        // processing.plan
        await router.registerHandler(for: "processing.plan") { [self] req in
            var tracksArr: [[String: Any]] = []
            if let tracksJson = req.payload["tracksJson"],
               let parsed = try? JSONSerialization.jsonObject(with: Data(tracksJson.utf8)) as? [[String: Any]] {
                tracksArr = parsed
            } else if let pid = req.projectId {
                let rows = try await self.db.query(
                    "SELECT t.id, t.document, a.locator_token, a.document FROM tracks t JOIN assets a ON a.id = t.asset_id WHERE t.project_id = ?",
                    params: [.text(pid)]
                )
                tracksArr = rows.compactMap { row in
                    guard row.count == 4,
                          case .text(let tid) = row[0],
                          case .text(let raw) = row[1],
                          case .text(let locToken) = row[2],
                          case .text(let assetRaw) = row[3],
                          let doc = try? JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any] else { return nil }
                    let assetDoc = (try? JSONSerialization.jsonObject(with: Data(assetRaw.utf8)) as? [String: Any]) ?? [:]
                    let resolvedPath = (assetDoc["path"] as? String) ?? (locToken.hasPrefix("/") ? locToken : "")
                    guard !resolvedPath.isEmpty else { return nil }
                    return [
                        "id": tid,
                        "trackId": tid,
                        "path": resolvedPath,
                        "role": (doc["role"] as? String) ?? "other",
                        "roleLocked": (doc["roleLocked"] as? Bool) == true || (doc["roleLocked"] as? Int) == 1,
                        "features": (doc["analysis"] as? [String: Any]) ?? [:],
                    ]
                }
            }
            var workerBody: [String: Any] = ["op": "processing.plan", "tracks": tracksArr]
            if let intentVal = req.jsonPayload?["intent"] {
                workerBody["intent"] = intentVal.foundation
            }
            let reqData = try self.encodeJSON(workerBody)
            let respData = try await self.bridge.callWorkerData(jsonData: reqData)
            let resp = try self.decodeJSON(respData)
            guard (resp["ok"] as? Bool) == true else {
                return .failure(requestId: req.requestId, code: "PLAN_FAILED", messageKey: (resp["error"] as? String) ?? "processing.plan.failed")
            }
            let jsonOut = String(data: respData, encoding: .utf8) ?? "{}"
            return .success(requestId: req.requestId, result: ["planJson": jsonOut])
        }

        await router.registerHandler(for: "processing.start") { [self] request in
            let response = try await self.submitRender(request)
            await self.scheduleNextRender()
            return response
        }
        for command in ["processing.pause", "processing.resume", "processing.cancel", "processing.retry", "processing.fallback", "processing.reviewStems", "processing.acceptSafeLoudness", "processing.restoreCheckpoint", "processing.acceptBaseline"] {
            await router.registerHandler(for: command) { [self] request in try await self.controlRender(request) }
        }
        await router.registerHandler(for: "processing.preview") { [self] request in
            // Preview follows the same frozen input boundary; no persisted render is fabricated.
            try await self.previewRender(request)
        }

        for command in ["queue.add","queue.edit","queue.reorder","queue.remove","queue.pauseAll","queue.resume"] {
            await router.registerHandler(for:command) { [self] request in
                guard await self.schedulerReady else { throw DatabaseError.invalidMutation("processing.schedulerUnavailable") }
                let response=try await self.db.updateRenderQueue(request)
                if command=="queue.pauseAll",let id=await self.activeJobID {
                    _=try await self.controlRender(IPCRequestEnvelope(command:"processing.pause",idempotencyKey:UUID().uuidString,jsonPayload:["jobId":.string(id)]))
                } else if command != "queue.reorder" && command != "queue.remove" { await self.scheduleNextRender() }
                return response
            }
        }

        await router.registerHandler(for: "export.start") { [self] request in
            try await self.exportVerifiedVersion(request, router: router)
        }

        await router.registerHandler(for: "export.cancel") { [self] req in
            guard let exportID = req.jsonPayload?["exportId"]?.string ?? req.payload["exportId"], !exportID.isEmpty else {
                throw DatabaseError.invalidMutation("export.idRequired")
            }
            let resp = try await self.db.requestTransaction(req) { store in
                let rows = try store.query(
                    "SELECT e.id, v.project_id FROM exports e JOIN render_versions v ON v.id = e.version_id WHERE e.id = ?",
                    params: [.text(exportID)]
                )
                guard let row = rows.first, row.count == 2, case .text(let ownerProjectID) = row[1],
                      req.projectId == nil || req.projectId == ownerProjectID else { throw DatabaseError.scopeMismatch }
                try store.execute(
                    "UPDATE exports SET document=json_set(document,'$.state','cancelled') WHERE id=? AND COALESCE(json_extract(document,'$.state'),'queued') IN ('queued','running')",
                    params: [.text(exportID)]
                )
                return ["exportId": exportID, "cancelled": "true"]
            }
            if let expBridge = await self.takeActiveExportBridge(id: exportID) {
                await expBridge.stopWorker()
            }
            return resp
        }

        await router.registerHandler(for: "export.retry") { [self] req in
            guard let exportID = req.jsonPayload?["exportId"]?.string ?? req.payload["exportId"], !exportID.isEmpty else {
                throw DatabaseError.invalidMutation("export.idRequired")
            }
            let rows = try await self.db.query(
                "SELECT e.version_id, e.document, v.project_id FROM exports e JOIN render_versions v ON v.id = e.version_id WHERE e.id = ?",
                params: [.text(exportID)]
            )
            guard let row = rows.first, row.count == 3,
                  case .text(let versionID) = row[0],
                  case .text(let rawDoc) = row[1],
                  case .text(let ownerProjectID) = row[2] else {
                throw DatabaseError.scopeMismatch
            }
            if let reqPid = req.projectId, reqPid != ownerProjectID {
                throw DatabaseError.scopeMismatch
            }
            let doc = try JSONValue.decode(Data(rawDoc.utf8))
            let state = doc["state"]?.string ?? "failed"
            guard ["failed", "cancelled"].contains(state) else {
                throw DatabaseError.invalidMutation("export.notRetryable")
            }
            guard var specObj = doc["spec"]?.object else {
                throw DatabaseError.invalidMutation("export.specMissingForRetry")
            }
            if let freshToken = req.jsonPayload?["destinationToken"]?.string ?? req.payload["destinationToken"], !freshToken.isEmpty {
                specObj["destinationToken"] = .string(freshToken)
            }
            guard let destToken = specObj["destinationToken"]?.string,
                  let filename = specObj["filename"]?.string,
                  await router.securityStore.resolveExportDestination(token: destToken, filename: filename) != nil else {
                throw DatabaseError.invalidMutation("export.destinationPermissionRequired")
            }
            var retryBody: [String: JSONValue] = [
                "versionId": .string(versionID),
                "spec": .object(specObj),
            ]
            if let reviewTok = req.jsonPayload?["confirmationToken"]?.string ?? doc["confirmationToken"]?.string {
                retryBody["confirmationToken"] = .string(reviewTok)
            }
            // Use a distinct child idempotency key so commitExport does not conflict with IPCCommandRouter's outer dedup key for export.retry.
            let retryReq = IPCRequestEnvelope(
                requestId: req.requestId,
                command: "export.start",
                projectId: ownerProjectID,
                expectedRevision: req.expectedRevision,
                idempotencyKey: "retry-child-\(req.idempotencyKey ?? UUID().uuidString)",
                jsonPayload: retryBody
            )
            return try await self.exportVerifiedVersion(retryReq, router: router)
        }
    }
}
