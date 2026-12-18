import Foundation
import StudioFixtures

/// The queue is a projection of persisted jobs. Scheduling belongs to the processing coordinator.
public actor QueueManager {
    private let db:DatabaseStore
    public init(db:DatabaseStore,resourceManager:ResourceManager,fsm:StateMachineEngine) { self.db=db }

    public func listJobs() async throws -> [QueueJobItem] {
        let rows=try await db.query("SELECT j.id,p.name,j.state,p.id,json_extract(j.document,'$.versionId'),json_extract(j.document,'$.outputExport.state') FROM jobs j JOIN snapshots s ON s.hash=j.snapshot_hash JOIN projects p ON p.id=s.project_id ORDER BY j.queue_order,j.rowid")
        var items: [QueueJobItem] = rows.compactMap { row in
            guard case .text(let id)=row[0],case .text(let name)=row[1],case .text(let state)=row[2] else { return nil }
            guard case .text(let project) = row[3] else { return nil }
            let version: String? = if case .text(let value) = row[4] { value } else { nil }
            let title = ["completed", "partial"].contains(state) && version != nil ? "Mở kết quả" : ["queued": "Xóa tác vụ", "running": "Tạm dừng", "paused": "Tiếp tục", "failed": "Thử lại", "cancelled": "Thử lại", "partial": "Thử lại"][state] ?? "Chi tiết"
            let exportState: String? = if case .text(let value) = row[5] { value } else { nil }
            let subtitle = exportState.map { state + " · export." + $0 } ?? state
            return QueueJobItem(id:id,title:name,subtitle:subtitle,actionTitle:title,reorderDisabled:state != "queued",kind:.audio,isPaused:state=="paused",runtimeState:state,projectID:project,versionID:version)
        }
        let pluginRows = try await db.query("""
            SELECT j.job_id, c.native_id, c.format, j.state
            FROM plugin_scan_jobs j
            JOIN plugin_installations i ON i.installation_id = j.installation_id
            JOIN plugin_catalog c ON c.plugin_id = i.plugin_id
            ORDER BY CASE WHEN j.state IN ('running','queued','paused','pause_requested','cancel_requested') THEN 0 ELSE 1 END, j.rowid DESC
        """)
        for row in pluginRows {
            guard row.count == 4,
                  case .text(let jid) = row[0],
                  case .text(let nativeId) = row[1],
                  case .text(let fmt) = row[2],
                  case .text(let st) = row[3] else { continue }
            let baseName = URL(fileURLWithPath: nativeId).deletingPathExtension().lastPathComponent
            let displayName = baseName.isEmpty ? nativeId : baseName
            let stateLabel: String = switch st {
            case "queued": "Đang chờ"
            case "running": "Đang quét"
            case "paused", "pause_requested": "Tạm dừng"
            case "succeeded": "Hoàn tất"
            case "failed": "Thất bại"
            case "cancelled", "cancel_requested": "Đã hủy"
            default: st
            }
            let actionTitle: String = switch st {
            case "queued", "running", "pause_requested": "Hủy"
            case "paused": "Tiếp tục"
            default: stateLabel
            }
            items.append(QueueJobItem(
                id: jid,
                title: "Quét Plugin · \(displayName)",
                subtitle: "\(st) · \(fmt)",
                actionTitle: actionTitle,
                reorderDisabled: true,
                kind: .plugin,
                isPaused: st == "paused",
                runtimeState: st,
                projectID: nil,
                versionID: nil
            ))
        }
        return items
    }

    public func enqueue(_ job:QueueJobItem) async throws {
        guard try await db.renderJob(job.id).state=="queued" else { throw DatabaseError.invalidMutation("queue.immutableSpecRequired") }
    }
    public func reorder(id:String,toIndex:Int) async throws {
        var ids = try await listJobs().filter { $0.kind == .audio && $0.runtimeState == "queued" }.map(\.id)
        if let old = ids.firstIndex(of: id) {
            ids.remove(at: old)
            ids.insert(id, at: max(0, min(ids.count, toIndex)))
        }
        _=try await db.updateRenderQueue(IPCRequestEnvelope(command:"queue.reorder",idempotencyKey:UUID().uuidString,jsonPayload:["orderedJobIds":.array(ids.map(JSONValue.string))]))
    }
    public func remove(id:String) async throws {
        _=try await db.updateRenderQueue(IPCRequestEnvelope(command:"queue.remove",idempotencyKey:UUID().uuidString,jsonPayload:["jobId":.string(id)]))
    }
    public func pauseAll() async throws {
        _=try await db.updateRenderQueue(IPCRequestEnvelope(command:"queue.pauseAll",idempotencyKey:UUID().uuidString,jsonPayload:[:]))
    }
    public func resume(id:String) async throws {
        _=try await db.requestRenderResume(IPCRequestEnvelope(command:"processing.resume",idempotencyKey:UUID().uuidString,jsonPayload:["jobId":.string(id)]))
    }

    public func registerPlaybackAndQueueHandlers(on router: IPCCommandRouter, player: AudioPlayerService) async {
        await router.registerHandler(for: "playback.play") { [self] req in
            let frame = req.jsonPayload?["fromFrame"]?.integer ?? req.payload["fromFrame"].flatMap(Int64.init) ?? req.payload["frame"].flatMap(Int64.init)
            var resolvedURL: URL?
            if let assetId = req.jsonPayload?["assetId"]?.string ?? req.payload["assetId"], !assetId.isEmpty {
                let assetRows = try await self.db.query(
                    "SELECT locator_token, document FROM assets WHERE id = ? AND (? IS NULL OR project_id = ?) LIMIT 1",
                    params: [.text(assetId), req.projectId.map(SQLiteValue.text) ?? .null, req.projectId.map(SQLiteValue.text) ?? .null]
                )
                if let row = assetRows.first, row.count == 2, case .text(let loc) = row[0], case .text(let rawDoc) = row[1] {
                    if let path = (try? JSONValue.decode(Data(rawDoc.utf8)))?["path"]?.string, FileManager.default.isReadableFile(atPath: path) {
                        resolvedURL = URL(fileURLWithPath: path)
                    } else if loc.hasPrefix("/"), FileManager.default.isReadableFile(atPath: loc) {
                        resolvedURL = URL(fileURLWithPath: loc)
                    } else if let tokURL = await router.securityStore.resolveURL(token: loc) {
                        resolvedURL = tokURL
                    }
                }
            }
            let playing = try await MainActor.run { [resolvedURL] in
                try player.play(req, fallback: resolvedURL, fromFrame: frame)
            }
            return .success(requestId: req.requestId, result: ["playing": String(playing)])
        }
        await router.registerHandler(for: "playback.pause") { req in
            try await MainActor.run { try player.pause(req) }
            return .success(requestId: req.requestId, result: ["playing": "false"])
        }
        await router.registerHandler(for: "playback.seek") { req in
            guard let frame = req.jsonPayload?["frame"]?.integer, frame >= 0 else {
                throw DatabaseError.invalidMutation("playback.invalidFrame")
            }
            let applied = try await MainActor.run { try player.seek(req, toFrame: frame) }
            return .success(requestId: req.requestId, result: ["frame": "\(applied)"])
        }
        await router.registerHandler(for: "playback.selectAB") { req in
            guard let raw = req.jsonPayload?["side"]?.string ?? req.payload["side"], let stream = PlaybackStreamKind(rawValue: raw), ["A", "B"].contains(raw) else { throw DatabaseError.invalidMutation("playback.invalidSide") }
            return try await MainActor.run {
                guard player.isCurrentPlayback(req) else { throw DatabaseError.scopeMismatch }
                let matchDB = req.jsonPayload?["loudnessMatchDB"]?.number ?? req.payload["loudnessMatchDB"].flatMap(Double.init) ?? player.loudnessMatchGainDB
                let timeSync = req.jsonPayload?["timeSync"]?.bool ?? req.payload["timeSync"].map { $0 != "false" } ?? player.timeSyncEnabled
                if let enabled = req.nativeLoudnessMatching {
                    player.selectMatchedAB(stream, enabled: enabled, timeSync: timeSync)
                } else if player.usesNativeMatching {
                    player.selectAB(stream, timeSync: timeSync)
                } else {
                    player.selectAB(stream, loudnessMatchDB: matchDB, timeSync: timeSync)
                }
                let side = player.hasOriginal || player.hasProcessed ? player.selectedStream : stream
                return .success(requestId: req.requestId, result: ["stream": side.rawValue, "loudnessMatchDB": String(matchDB), "timeSync": String(timeSync)])
            }
        }
        await router.registerHandler(for: "playback.setMonitorGain") { req in
            guard let db = req.payload["gainDb"].flatMap(Double.init), db.isFinite else { throw DatabaseError.invalidMutation("playback.invalidGain") }
            let g = Float(min(2, pow(10, db / 20)))
            await MainActor.run { player.setMonitorGain(linear: g) }
            return .success(requestId: req.requestId, result: ["gain": "\(g)"])
        }
        await router.registerHandler(for: "playback.setDevice") { [self] req in
            let dev = req.jsonPayload?["deviceId"]?.string ?? req.payload["deviceId"] ?? req.payload["device"] ?? "system-default"
            let previous = await MainActor.run { player.outputDeviceID }
            let currentRev = try await self.db.applicationSettings().revision
            try await MainActor.run { try player.setOutputDevice(dev) }
            do { _ = try await self.db.mutateApplicationSettings(IPCRequestEnvelope(
                command: "settings.update",
                expectedRevision: currentRev,
                idempotencyKey: UUID().uuidString,
                jsonPayload: ["path": .string("audio.deviceId"), "value": .string(dev)]
            )) } catch {
                try? await MainActor.run { try player.setOutputDevice(previous) }
                throw error
            }
            return .success(requestId: req.requestId, result: ["deviceId": dev, "device": dev])
        }
        await router.registerHandler(for:"playback.setAudition") { [self] request in
            guard let pid=request.projectId,let target=request.payload["targetId"],let mode=request.payload["mode"],["solo","normal"].contains(mode) else { throw DatabaseError.invalidMutation("playback.auditionTargetAndModeRequired") }
            let rows=try await self.db.query("SELECT a.sha256,a.locator_token,a.document,t.document FROM tracks t JOIN assets a ON a.id=t.asset_id AND a.project_id=t.project_id WHERE t.id=? AND t.project_id=?",params:[.text(target),.text(pid)])
            guard let row=rows.first,case .text(let expected)=row[0],case .text(let locator)=row[1],case .text(let assetJSON)=row[2],case .text(let trackJSON)=row[3] else { throw DatabaseError.scopeMismatch }
            if mode=="solo" {
                let track=try JSONValue.decode(Data(trackJSON.utf8))
                guard (track["offsetFrames"]?.number ?? 0)==0,(track["offsetMs"]?.number ?? 0)==0 else { throw DatabaseError.invalidMutation("playback.offsetPreviewRequired") }
                let asset=try JSONValue.decode(Data(assetJSON.utf8))
                let url:URL
                if let path=asset["path"]?.string { url=URL(fileURLWithPath:path) }
                else if locator.hasPrefix("/") { url=URL(fileURLWithPath:locator) }
                else if let resolved=await router.securityStore.resolveURL(token:locator) { url=resolved }
                else { throw DatabaseError.invalidMutation("playback.sourcePermissionRequired") }
                guard try CanonicalJSON.sha256Hex(fileAt:url)==expected else { throw DatabaseError.invalidMutation("playback.sourceChanged") }
                try await MainActor.run {
                    guard player.isCurrentPlayback(request) else { throw DatabaseError.scopeMismatch }
                    try player.setAuditionSource(url, trackID: target)
                }
            } else {
                try await MainActor.run {
                    guard player.isCurrentPlayback(request) else { throw DatabaseError.scopeMismatch }
                    try player.setAuditionSource(nil)
                }
            }
            return .success(requestId:request.requestId,result:["targetId":target,"mode":mode,"scope":"source","isPlaying":String(await player.isPlaying)])
        }
        for command in ["queue.add","queue.reorder","queue.remove","queue.pauseAll","queue.resume","queue.edit"] {
            await router.registerHandler(for:command) { [self] request in try await self.db.updateRenderQueue(request) }
        }
    }
}
