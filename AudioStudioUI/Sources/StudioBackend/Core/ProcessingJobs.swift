import AVFoundation
import Foundation
import Darwin
import StudioFixtures

extension ProcessingExportCoordinator {
    func submitRender(_ request: IPCRequestEnvelope) async throws -> IPCResponseEnvelope {
        guard schedulerReady else { throw DatabaseError.invalidMutation("processing.schedulerUnavailable") }
        let settings = try await db.applicationSettings().document
        if let name = settings["performance"]?["profile"]?.string, let budget = settings["performance"]?["budgetGB"]?.integer {
            try await resources.configure(profile: name == "eco" ? .eco : name == "performance" ? .performance : .balanced, budgetGB: Int(budget))
        }
        var intentJSON: String?
        if let intent = request.jsonPayload?["intent"] { intentJSON = try CanonicalJSON.serialize(intent.foundation) }
        else if let profile = request.payload["profile"] {
            if let pid = request.projectId,
               var existingObj = (try? await db.projectIntent(projectID: pid).intent)?.object {
                existingObj["styleTarget"] = .string(profile.lowercased())
                intentJSON = try CanonicalJSON.serialize(JSONValue.object(existingObj).foundation)
            } else {
                intentJSON = try CanonicalJSON.serialize(["styleTarget": profile.lowercased()])
            }
        }
        if request.jsonPayload?["region"] != nil { throw DatabaseError.invalidMutation("processing.regionRequiresVerifiedContext") }
        // A client cannot use an intent payload to create a native permission grant.
        if let permissions = request.jsonPayload?["intent"]?["permissions"]?.array, permissions.contains(where: { $0["allowed"] == .bool(true) }) {
            throw DatabaseError.invalidMutation("processing.nativeConsentLedgerRequired")
        }
        return try await db.enqueueRender(request,intentJSON:intentJSON)
    }

    public func scheduleNextRender() async {
        guard schedulerReady,activeTask == nil else { return }
        guard await resources.acquireHeavyJobSlot() else {
            if wakeTask==nil { wakeTask=Task { [weak self] in
                try? await Task.sleep(for:.milliseconds(250))
                guard !Task.isCancelled,let self else { return }
                await self.wakeScheduler()
            } }
            return
        }
        do {
            guard let job = try await db.claimNextRenderJob() else {
                await resources.releaseHeavyJobSlot()
                let hasQueued = !((try? await db.query("SELECT 1 FROM jobs WHERE state='queued' LIMIT 1")) ?? []).isEmpty
                if hasQueued, wakeTask == nil {
                    wakeTask = Task { [weak self] in
                        try? await Task.sleep(for: .milliseconds(250))
                        guard !Task.isCancelled, let self else { return }
                        await self.wakeScheduler()
                    }
                }
                return
            }
            activeJobID = job.id
            activeTask = Task { await self.executeRender(job) }
        } catch {
            await resources.releaseHeavyJobSlot()
            if case DatabaseError.invalidMutation("storage.busy") = error, wakeTask == nil {
                wakeTask = Task { [weak self] in
                    try? await Task.sleep(for: .milliseconds(250))
                    guard !Task.isCancelled, let self else { return }
                    await self.wakeScheduler()
                }
            }
        }
    }

    private func executeRender(_ job: RenderJobRecord) async {
        defer { job.storageLease?.closeOnce() }
        let root = await db.artifactsRootURL()
        let stage = root.appendingPathComponent("staging/\(job.id)",isDirectory:true)
        let final = root.appendingPathComponent("renders/\(job.id)",isDirectory:true)
        do {
            try Task.checkCancellation()
            try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true)
            guard resources.hasSufficientDiskReserve(at:root,requiredBytes:16*1_048_576) else { throw DatabaseError.invalidMutation("processing.insufficientDiskReserve") }
            guard await resources.evaluatePressure() != .pauseAndUnload else { throw DatabaseError.invalidMutation("processing.resourcePressure") }
            let rows = try await db.query("SELECT document FROM snapshots WHERE hash=?",params:[.text(job.snapshotHash)])
            guard let row=rows.first,case .text(let snapshotJSON)=row[0] else { throw DatabaseError.integrityCheckFailed("Snapshot missing") }
            let snapshot = try JSONValue.decode(Data(snapshotJSON.utf8))
            guard !FileManager.default.fileExists(atPath:stage.path),!FileManager.default.fileExists(atPath:final.path) else { throw DatabaseError.invalidMutation("processing.outputAlreadyExists") }
            try FileManager.default.createDirectory(at:stage,withIntermediateDirectories:true)
            let journal = JSONValue.object(["jobId":.string(job.id),"snapshotHash":.string(job.snapshotHash),"phase":.string("staged"),"destination":.string(final.path)])
            try JSONEncoder().encode(journal).write(to:stage.appendingPathComponent("publication.json"),options:.atomic)
            _ = try await db.transitionRenderJob(job.id,to:"running",stage:"render",progress:0.1)
            try Task.checkCancellation()
            let backend=try RuntimeLocator.processingBackend(repoRoot:db.repoRoot)
            guard job.document["processingBackend"] == backend else { throw DatabaseError.invalidMutation("processing.backendReviewRequired") }
            let payload: [String:JSONValue] = [
                "processingBackend":backend,
                "op": .string("processing.render"),
                "snapshot": snapshot,
                "sources": job.document["sources"] ?? .object([:]),
                "pluginSources": job.document["pluginSources"] ?? .object([:]),
                "modelSources": job.document["modelSources"] ?? .object([:]),
                "directory": .string(stage.path),
            ]
            let data = try await renderBridge.callWorkerData(jsonData:try JSONEncoder().encode(JSONValue.object(payload)),timeoutSeconds:600)
            try Task.checkCancellation()
            let result = try JSONValue.decode(data)
            guard result["ok"] == .bool(true),result["snapshotHash"]?.string==job.snapshotHash, result["processingBackend"] == backend,
                  let outputs=result["outputs"]?.array,!outputs.isEmpty,let qc=result["qc"],let overall=qc["overall"]?.string,["PASS","WARN","FAIL"].contains(overall) else { throw DatabaseError.invalidMutation(result["error"]?.string ?? "processing.invalidWorkerResult") }
            var artifacts: [[String:JSONValue]] = []
            var publishedOutputs: [JSONValue] = []
            var finalResult = result.object ?? [:]
            let versionID=UUID().uuidString
            let isSeparateOnly = snapshot["intent"]?["task"]?.string == "separate_only"
            for output in outputs {
                guard let kind=output["type"]?.string,let path=output["path"]?.string,let expected=output["sha256"]?.string,
                      let frames=output["frames"]?.integer,let rate=output["rate"]?.integer,let channels=output["channels"]?.integer,
                      (["mix","master","restored_audio"].contains(kind) || (isSeparateOnly && kind.hasPrefix("stem_"))) else { throw DatabaseError.integrityCheckFailed("Invalid render output") }
                let url=URL(fileURLWithPath:path).resolvingSymlinksInPath()
                guard url.deletingLastPathComponent()==stage.resolvingSymlinksInPath(),try CanonicalJSON.sha256Hex(fileAt:url)==expected else { throw DatabaseError.integrityCheckFailed("Render output hash/path mismatch") }
                let file=try AVAudioFile(forReading:url)
                guard file.length==frames,Int64(file.processingFormat.sampleRate)==rate,Int64(file.processingFormat.channelCount)==channels else { throw DatabaseError.integrityCheckFailed("Render output format mismatch") }
                let bytes=(try FileManager.default.attributesOfItem(atPath:url.path)[.size] as? NSNumber)?.int64Value ?? -1
                guard bytes>=0 else { throw DatabaseError.integrityCheckFailed("Render output size invalid") }
                let aid=UUID().uuidString,relative="renders/\(job.id)/\(url.lastPathComponent)"
                artifacts.append(["id":.string(aid),"sha256":.string(expected),"relativePath":.string(relative),"kind":.string(kind),"bytes":.integer(bytes)])
                var descriptor=output.object ?? [:]; descriptor["artifactId"] = .string(aid);descriptor["path"] = .string(final.appendingPathComponent(url.lastPathComponent).path)
                publishedOutputs.append(.object(descriptor))
            }
            try Task.checkCancellation()
            try FileManager.default.createDirectory(at:final.deletingLastPathComponent(),withIntermediateDirectories:true)
            try FileManager.default.moveItem(at:stage,to:final)
            finalResult["outputs"] = .array(publishedOutputs); finalResult["versionId"] = .string(versionID)
            let master=publishedOutputs.first { $0["type"]?.string=="master" }
            let stems=publishedOutputs.filter { ($0["type"]?.string ?? "").hasPrefix("stem_") }
            let mix=publishedOutputs.first { $0["type"]?.string=="mix" || $0["type"]?.string=="restored_audio" } ?? stems.first
            finalResult["masterOutputPath"] = master?["path"] ?? .null
            finalResult["mixOutputPath"] = mix?["path"] ?? .null
            if !stems.isEmpty { finalResult["stemOutputs"] = .array(stems) }
            finalResult["qcOverall"] = .string(overall)
            let resultJSON=try CanonicalJSON.serialize(JSONValue.object(finalResult).foundation)
            let version: [String:JSONValue] = ["id":.string(versionID),"projectId":snapshot["project"]?["id"] ?? .null,"projectRevision":snapshot["project"]?["revision"] ?? .null,"snapshotHash":.string(job.snapshotHash),"task":snapshot["intent"]?["task"] ?? .null,"recipeHash":.string(job.snapshotHash),"outputs":.array(publishedOutputs.map { .object(($0.object ?? [:]).filter { ["type","artifactId","sha256","frames","rate","channels"].contains($0.key) }) }),"qcReportId":.string("qc-\(versionID)"),"state":.string(overall=="PASS" ? "valid":"partial"),"modelPins":snapshot["modelPins"] ?? .array([])]
            let schema=try JSONValue.decode(Data(contentsOf:RegistryLoader.locateRepoRoot().appendingPathComponent("contracts/domain.schema.json")))
            try JSONSchemaValidator(root:schema).validate(.object(version),schema:.object(["$ref":.string("#/$defs/version")]))
            let document=try CanonicalJSON.serialize(JSONValue.object(["version":.object(version),"renderResult":.object(finalResult),"exportEligible":.bool(overall=="PASS")]).foundation)
            try await db.finishRenderJob(job.id,versionID:versionID,versionJSON:document,qcJSON:try CanonicalJSON.serialize(qc.foundation),resultJSON:resultJSON,artifacts:artifacts,overall:overall)
            // The DB pointer is authoritative. A missing final journal update is reconciled
            // against that commit; it must not convert a committed version into a failure.
            if let committed=try? JSONEncoder().encode(JSONValue.object(["jobId":.string(job.id),"phase":.string("committed"),"versionId":.string(versionID)])) { try? committed.write(to:final.appendingPathComponent("publication.json"),options:.atomic) }
            await performQueuedAutoExport(job: job, versionID: versionID)
        } catch {
            do {
                let current=try await db.renderJob(job.id)
                if current.state=="pausing" {
                    _ = try await db.transitionRenderJob(job.id,to:"paused",message:"processing.pausedRestartPhase")
                } else if current.state=="cancelling" {
                    _ = try await db.transitionRenderJob(job.id,to:"cancelled")
                } else if ["preflight","running"].contains(current.state) {
                    _ = try await db.transitionRenderJob(job.id,to:"failed",message:error.localizedDescription)
                }
                let after=try await db.renderJob(job.id)
                if after.document["publication"]?.string != "committed" {
                    if FileManager.default.fileExists(atPath:stage.path) { try await removeUnpublishedDirectory(stage) }
                    if FileManager.default.fileExists(atPath:final.path) { try await removeUnpublishedDirectory(final) }
                }
            } catch {
                // Leave the owned journal for startup reconciliation if SQLite is unavailable.
            }
        }
        activeJobID=nil;activeTask=nil
        await resources.releaseHeavyJobSlot()
        await scheduleNextRender()
    }

    public func jobStatus(_ id:String,projectID:String? = nil) async throws -> IPCResponseEnvelope {
        let job=try await db.renderJob(id,projectID:projectID)
        var result=job.document["result"]?.object?.mapValues(\.legacyString) ?? [:]
        if let rendered=job.document["result"] { result["resultJson"] = try CanonicalJSON.serialize(rendered.foundation) }
        result["jobId"]=id;result["state"]=job.state;result["snapshotHash"]=job.snapshotHash
        if ["failed","cancelled"].contains(job.state) { return .failure(requestId:id,code:job.state=="cancelled" ? "CANCELLED":"JOB_FAILED",messageKey:job.document["lastMessage"]?.string ?? "processing.failed") }
        return .success(requestId:id,result:result)
    }

    public func waitForJob(_ id:String,projectID:String? = nil,timeout:TimeInterval = 600) async throws -> IPCResponseEnvelope {
        let deadline=Date().addingTimeInterval(timeout)
        while Date()<deadline {
            let response=try await jobStatus(id,projectID:projectID)
            if !response.ok || ["completed","partial"].contains(response.result?["state"] ?? "") { return response }
            try await Task.sleep(for:.milliseconds(100))
        }
        throw WorkerSupervisorError.timeout
    }

    func controlRender(_ request:IPCRequestEnvelope) async throws -> IPCResponseEnvelope {
        guard let id=request.payload["jobId"] else { throw DatabaseError.invalidMutation("processing.jobIDRequired") }
        let job=try await db.renderJob(id,projectID:request.projectId)
        if ["completed","partial","cancelled","failed"].contains(job.state),request.command=="processing.cancel" {
            return .success(requestId:request.requestId,result:["jobId":id,"state":job.state])
        }
        switch request.command {
        case "processing.cancel":
            let cancelResp = try await db.requestTransaction(request) { store in
                let cur = try store.renderJob(id, projectID: request.projectId)
                if ["queued","preflight","waitingForConsent","waitingForModel"].contains(cur.state) {
                    _ = try store.transitionRenderJob(id, projectID: request.projectId, to: "cancelled")
                } else if cur.state != "cancelling" && cur.state != "cancelled" {
                    _ = try store.transitionRenderJob(id, projectID: request.projectId, to: "cancelling")
                }
                let updated = try store.renderJob(id, projectID: request.projectId)
                return ["jobId": id, "state": updated.state]
            }
            if activeJobID == id {
                activeTask?.cancel()
                await renderBridge.stopWorker()
            } else if ["paused","pausing","cancelling"].contains(job.state) {
                _ = try await db.transitionRenderJob(id, to: "cancelled")
            }
            let current = try await db.renderJob(id, projectID: request.projectId)
            return .success(requestId: request.requestId, result: ["jobId": id, "state": current.state, "prevState": cancelResp.result?["state"] ?? current.state])
        case "processing.pause":
            let response=try await db.requestRenderPause(request)
            if response.result?["state"]=="pausing",activeJobID==id { activeTask?.cancel();await renderBridge.stopWorker() }
            return response
        case "processing.resume":
            let response=try await db.requestRenderResume(request)
            await scheduleNextRender();return response
        case "processing.restoreCheckpoint":
            guard ["paused","failed","cancelled"].contains(job.state) else {
                throw DatabaseError.invalidMutation("processing.checkpointNotAvailable")
            }
            let response = job.state == "paused" ? try await db.requestRenderResume(request) : try await db.retryRender(request)
            await scheduleNextRender(); return response
        case "processing.acceptBaseline":
            guard job.document["versionId"]?.string != nil else {
                throw DatabaseError.invalidMutation("processing.verifiedBaselineArtifactRequired")
            }
            return try await db.requestTransaction(request) { store in
                try store.execute("UPDATE jobs SET document=json_set(document,'$.acceptedBaseline',1) WHERE id=?", params: [.text(id)])
                return ["jobId": id, "acceptedBaseline": "true", "state": job.state]
            }
        case "processing.fallback":
            let response = try await db.enqueueStereoFallback(request)
            await scheduleNextRender()
            return response
        case "processing.acceptSafeLoudness":
            return try await db.requestTransaction(request) { store in
                guard let pid = request.projectId else { throw DatabaseError.scopeMismatch }
                let current = try store.renderJob(id, projectID: pid)
                let result = current.document["result"]
                let master = result?["master"]
                guard ["completed", "partial"].contains(current.state),
                      current.document["publication"]?.string == "committed",
                      current.document["spec"]?["projectId"]?.string == pid,
                      let revision = current.document["spec"]?["revision"]?.integer,
                      request.expectedRevision == nil || request.expectedRevision == Int(revision),
                      let version = current.document["versionId"]?.string,
                      result?["versionId"]?.string == version,
                      result?["snapshotHash"]?.string == current.snapshotHash,
                      result?["qcOverall"]?.string != "FAIL",
                      master?["steppedDown"] == .bool(true),
                      let safe = master?["safeLoudnessTargetLUFS"]?.number, (-30 ... -6).contains(safe),
                      let measured = master?["achievedLUFS"]?.number, abs(measured - safe) <= 0.5
                else { throw DatabaseError.invalidMutation("processing.verifiedBaselineArtifactRequired") }
                let project = try store.projectIntent(projectID: pid)
                guard var loudness = project.intent["loudness"]?.object else { throw DatabaseError.scopeMismatch }
                loudness["mode"] = .string("custom")
                loudness["targetLUFS"] = .number(safe)
                let json = try CanonicalJSON.serialize(JSONValue.object(loudness).foundation)
                let next = try store.mutateProject(projectID: pid, expectedRevision: Int(revision), checks: [
                    ("SELECT 1 FROM projects WHERE id=? AND json_extract(document,'$.currentVersionId')=?",
                     [.text(pid), .text(version)])
                ], statements: [
                    ("UPDATE projects SET document=json_set(document,'$.intent.loudness',json(?)) WHERE id=?", [.text(json), .text(pid)]),
                    ("UPDATE jobs SET document=json_set(document,'$.acceptedSafeLoudness',1) WHERE id=?", [.text(id)])
                ])
                return ["jobId": id, "acceptedSafeLoudness": "true", "state": current.state, "revision": String(next)]
            }
        case "processing.reviewStems":
            return try await db.requestTransaction(request) { store in
                var stemPaths: [String] = []
                if let vid = job.document["versionId"]?.string {
                    let sRows = try store.query("""
                        SELECT a.relative_path FROM version_artifacts va
                        JOIN artifacts a ON a.id = va.artifact_id
                        WHERE va.version_id = ? AND a.kind LIKE 'stem_%'
                    """, params: [.text(vid)])
                    stemPaths = sRows.compactMap { if case .text(let p) = $0.first { return p }; return nil }
                    try store.execute("UPDATE render_versions SET document=json_set(document,'$.stemsReviewed',1) WHERE id=?", params: [.text(vid)])
                }
                try store.execute("UPDATE jobs SET document=json_set(document,'$.stemsReviewed',1) WHERE id=?", params: [.text(id)])
                return ["jobId": id, "stemsReviewed": "true", "stemCount": "\(stemPaths.count)", "state": job.state]
            }
        case "processing.retry":
            let response=try await db.retryRender(request)
            await scheduleNextRender();return response
        default:
            throw DatabaseError.invalidMutation("processing.transitionNotVerified")
        }
    }

    func previewRender(_ request:IPCRequestEnvelope) async throws -> IPCResponseEnvelope {
        let storageLease = try await db.acquireStorageLease()
        defer { storageLease.closeOnce() }
        guard let pid=request.projectId else { throw DatabaseError.invalidMutation("processing.projectRequired") }
        let archive = try await db.projectArchive(projectID: pid)
        let ctx = try await db.snapshotPluginContextAndModels(projectID: pid)
        let intentVal = request.jsonPayload?["intent"]
        let intentJSONStr: String? = try intentVal.map { try CanonicalJSON.serialize($0.foundation) }
        let resolvedTask: String = {
            if let t = intentVal?["task"]?.string { return t }
            if case .text(let raw) = archive.tables["projects"]?.first?["document"],
               let doc = try? JSONValue.decode(Data(raw.utf8)) {
                return ProjectIntent.read(document: doc)["task"]?.string ?? "mix_master"
            }
            return "mix_master"
        }()
        let artifactsRoot = await db.artifactsRootURL()
        let snapshot = try ProjectSnapshot.build(
            archive: archive,
            intentJSON: intentJSONStr,
            pluginContext: ctx.pluginContext,
            verifiedModelPins: resolvedTask == "separate_only" ? ctx.verifiedModelPins : [],
            artifactsRoot: artifactsRoot,
            repoRoot: db.repoRoot
        )
        if let revision = request.expectedRevision, revision != snapshot.revision {
            throw DatabaseError.casConflict(entity: "project:" + pid, expected: revision)
        }
        let previewDir = artifactsRoot.appendingPathComponent("previews/\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: previewDir, withIntermediateDirectories: true)
        let previewLease = try DatabaseStore.acquirePreviewLease(directory: previewDir)
        let backend=try RuntimeLocator.processingBackend(repoRoot:db.repoRoot)
        var renderReq: [String: Any] = [
            "op": "processing.render",
            "processingBackend": backend.foundation,
            "snapshot": try JSONSerialization.jsonObject(with: Data(snapshot.json.utf8)),
            "sources": snapshot.sources,
            "directory": previewDir.path,
            "pluginSources": snapshot.pluginSources,
            "modelSources": ctx.modelSources,
            "forceFast": true,
            "includePreviewBaseline": true,
        ]
        if let region = request.jsonPayload?["region"]?.object {
            renderReq["previewRegion"] = JSONValue.object(region).foundation
        } else {
            renderReq["previewRegion"] = ["startFrame": 0]
        }
        let previewBridge = bridge.independentWorkerSession()
        var published = false
        defer { if !published { try? FileManager.default.removeItem(at: previewDir) } }
        let rawResp: Data
        do {
            rawResp = try await previewBridge.callWorkerData(jsonData: encodeJSON(renderReq), timeoutSeconds: 45.0)
        } catch {
            await previewBridge.stopWorker()
            throw error
        }
        await previewBridge.stopWorker()
        try Task.checkCancellation()
        let parsed = try JSONValue.decode(rawResp)
        guard parsed["ok"] == .bool(true), parsed["snapshotHash"]?.string == snapshot.hash, parsed["processingBackend"] == backend,
              parsed["task"]?.string == resolvedTask, let outputs = parsed["outputs"]?.array,
              let baseline = parsed["previewBaseline"],
              let chosen = outputs.first(where: { $0["type"] == .string("master") })
                ?? outputs.first(where: { $0["type"] == .string("mix") }) ?? outputs.first,
              let kind = chosen["type"]?.string,
              ["master", "mix", "restored_audio"].contains(kind) || (resolvedTask == "separate_only" && kind.hasPrefix("stem_")),
              let frames = chosen["frames"]?.integer, frames > 0,
              case .int(let rate) = archive.tables["projects"]?.first?["sample_rate"] else {
            throw DatabaseError.invalidMutation(parsed["error"]?.string ?? "processing.previewFailed")
        }
        let region = request.jsonPayload?["region"]
        let first = region?["startFrame"]?.integer ?? 0
        guard first >= 0, first <= Int64.max - frames,
              region?["endFrame"] == nil || region?["endFrame"]?.integer == first + frames else {
            throw DatabaseError.invalidMutation("processing.invalidPreviewRegion")
        }
        // Both descriptors must be freshly produced in this request's private
        // directory. No fallback to a source path, stale version or cached mix.
        func verified(_ descriptor: JSONValue, name: String) throws -> (URL, String) {
            guard let path = descriptor["path"]?.string, let hash = descriptor["sha256"]?.string,
                  descriptor["frames"]?.integer == frames, descriptor["rate"]?.integer == rate,
                  descriptor["channels"]?.integer == 2 else { throw DatabaseError.integrityCheckFailed("preview.formatMismatch") }
            let url = URL(fileURLWithPath: path).resolvingSymlinksInPath()
            guard url.deletingLastPathComponent() == previewDir.resolvingSymlinksInPath(),
                  url.lastPathComponent == name + ".wav", try CanonicalJSON.sha256Hex(fileAt: url) == hash else {
                throw DatabaseError.integrityCheckFailed("preview.artifactMismatch")
            }
            return (url, hash)
        }
        let a = try verified(baseline, name: "baseline")
        let b = try verified(chosen, name: kind)
        try await db.registerManagedPreview(directory: previewDir, projectID: pid, snapshotHash: snapshot.hash,
            files: [a.0.lastPathComponent: a.1, b.0.lastPathComponent: b.1])
        var result = try await db.requestTransaction(request) { store in
            let rows = try store.query("SELECT revision FROM projects WHERE id=?", params: [.text(pid)])
            guard rows.first?.first == .int(Int64(snapshot.revision)) else {
                throw DatabaseError.casConflict(entity: "project:" + pid, expected: snapshot.revision)
            }
            return ["snapshotHash": snapshot.hash, "previewPath": b.0.path, "state": "ready"]
        }
        guard result.result?["previewPath"] == b.0.path else { return result }
        result.previewPair = .init(project: pid, revision: snapshot.revision, snapshotHash: snapshot.hash,
            start: first, frames: frames, rate: Int(rate), baseline: a.0, processed: b.0,
            baselineHash: a.1, processedHash: b.1, lease: previewLease)
        published = true
        return result
    }
}

extension ProcessingExportCoordinator {
    func initializeScheduler() async throws {
        if schedulerReady { return }
        if let task = schedulerInitializationTask { try await task.value; return }
        let task = Task { try await self.initializeOwnedScheduler() }
        schedulerInitializationTask = task
        defer { schedulerInitializationTask = nil }
        try await task.value
    }

    private func initializeOwnedScheduler() async throws {
        guard schedulerLockFD==nil else { throw DatabaseError.invalidMutation("processing.schedulerUnavailable") }
        let path=db.dbURL.appendingPathExtension("scheduler.lock").path
        let descriptor=open(path,O_CREAT|O_RDWR|O_CLOEXEC,0o600)
        guard descriptor>=0 else { throw DatabaseError.invalidMutation("processing.schedulerLockUnavailable") }
        guard flock(descriptor,LOCK_EX|LOCK_NB)==0 else { close(descriptor);throw DatabaseError.invalidMutation("processing.schedulerAlreadyOwned") }
        schedulerLockFD=descriptor
        do {
            try await db.reconcilePluginScanRecords()
            let pending=try await db.reconcileRenderRecords()
            let root = await db.artifactsRootURL()
            for id in pending {
                guard UUID(uuidString:id) != nil else { continue }
                for area in ["staging","renders"] {
                    let directory=root.appendingPathComponent("\(area)/\(id)")
                    guard FileManager.default.fileExists(atPath:directory.path) else { continue }
                    let journalURL=directory.appendingPathComponent("publication.json")
                    if FileManager.default.fileExists(atPath:journalURL.path) {
                        let journal=try JSONValue.decode(Data(contentsOf:journalURL))
                        guard journal["jobId"]?.string==id else { throw DatabaseError.integrityCheckFailed("Render journal identity mismatch") }
                    }
                    let job=try await db.renderJob(id)
                    if job.document["publication"]?.string != "committed" { try await removeUnpublishedDirectory(directory) }
                }
            }
            try await db.recoverInterruptedExports()
            schedulerReady=true
        } catch { schedulerReady=false;close(descriptor);schedulerLockFD=nil;throw error }
    }

    func removeUnpublishedDirectory(_ directory:URL) async throws {
        let prefix=directory.resolvingSymlinksInPath().path+"/"
        let rows=try await db.query("SELECT document FROM assets")
        for row in rows {
            guard case .text(let raw)=row[0] else { throw DatabaseError.integrityCheckFailed("Asset document invalid") }
            let asset=try JSONValue.decode(Data(raw.utf8))
            if let path=asset["path"]?.string,URL(fileURLWithPath:path).resolvingSymlinksInPath().path.hasPrefix(prefix) { throw DatabaseError.invalidMutation("processing.directoryContainsLinkedSource") }
        }
        try FileManager.default.removeItem(at:directory)
    }

    func wakeScheduler() async { wakeTask=nil;await scheduleNextRender() }

    public func shutdown() async throws {
        if let task = schedulerInitializationTask { _ = try? await task.value }
        guard schedulerReady else {
            if let descriptor = schedulerLockFD { close(descriptor); schedulerLockFD=nil }
            return
        }
        _=try await db.updateRenderQueue(IPCRequestEnvelope(command:"queue.pauseAll",idempotencyKey:UUID().uuidString,jsonPayload:[:]))
        wakeTask?.cancel();wakeTask=nil
        if let id=activeJobID {
            _=try await db.requestRenderPause(IPCRequestEnvelope(command:"processing.pause",idempotencyKey:UUID().uuidString,jsonPayload:["jobId":.string(id)]))
            let task=activeTask;task?.cancel();await renderBridge.stopWorker();await task?.value
        }
        await renderBridge.stopWorker()
        schedulerReady=false
        if let descriptor=schedulerLockFD { close(descriptor);schedulerLockFD=nil }
    }
}

extension ProcessingExportCoordinator {
    func verifiedExportSources(versionID: String, projectID: String?, outputTypes: [String], reviewToken: String?, reviewStore: SecurityBookmarkStore) async throws -> [(outputType: String, artifactType: String, path: String, sha256: String)] {
        guard let projectID else { throw DatabaseError.invalidMutation("export.projectRequired") }
        guard !outputTypes.isEmpty else { throw DatabaseError.invalidMutation("export.invalidDestinationOrSpec") }
        let rows = try await db.query("SELECT v.project_id,v.document,q.document FROM render_versions v JOIN qc_reports q ON q.version_id=v.id WHERE v.id=?", params: [.text(versionID)])
        guard let row = rows.first, case .text(let owner) = row[0], case .text(let raw) = row[1], case .text(let qcRaw) = row[2], projectID == owner else { throw DatabaseError.scopeMismatch }
        let document = try JSONValue.decode(Data(raw.utf8)), qc = try JSONValue.decode(Data(qcRaw.utf8))
        guard ["valid", "partial"].contains(document["version"]?["state"]?.string ?? ""),
              qc["overall"]?.string == "PASS" || qc["overall"]?.string == "WARN",
              !(qc["gates"]?.array ?? []).contains(where: { $0["status"]?.string == "FAIL" }) else { throw DatabaseError.invalidMutation("export.versionNotEligible") }
        if qc["overall"]?.string == "WARN" {
            guard let token = reviewToken, let snapshotHash = document["version"]?["snapshotHash"]?.string else { throw DatabaseError.invalidMutation("export.warningReviewRequired") }
            let qcHash = try CanonicalJSON.sha256Hex(of: qc.foundation)
            guard await reviewStore.isExportReviewAllowed(token: token, versionID: versionID, snapshotHash: snapshotHash, qcHash: qcHash) else { throw DatabaseError.invalidMutation("export.warningReviewRequired") }
        } else {
            guard document["exportEligible"] == .bool(true), document["version"]?["state"]?.string == "valid" else { throw DatabaseError.invalidMutation("export.versionNotEligible") }
        }
        var results: [(outputType: String, artifactType: String, path: String, sha256: String)] = []
        var seenKinds: Set<String> = []
        for outType in outputTypes {
            switch outType {
            case "separated_stems", "processed_stems":
                let stemRows = try await db.query(
                    "SELECT output_type FROM version_artifacts WHERE version_id=? AND output_type LIKE 'stem_%' ORDER BY CASE WHEN output_type='stem_vocals' THEN 0 WHEN output_type='stem_instrumental' THEN 1 ELSE 2 END, output_type ASC",
                    params: [.text(versionID)]
                )
                let stemKinds: [String] = stemRows.compactMap { r in
                    if case .text(let s) = r.first { return s }
                    return nil
                }
                guard !stemKinds.isEmpty else {
                    throw DatabaseError.invalidMutation("version.outputNotAvailable")
                }
                for kind in stemKinds where seenKinds.insert(kind).inserted {
                    let verified = try await db.verifiedVersionArtifact(versionID: versionID, projectID: projectID, outputType: kind)
                    results.append((outputType: outType, artifactType: kind, path: verified.path, sha256: verified.sha256))
                }
            default:
                let kind: String = switch outType {
                case "premaster": "mix"
                case "vocal_only": "stem_vocals"
                case "instrumental": "stem_instrumental"
                default: outType
                }
                if seenKinds.insert(kind).inserted {
                    let verified = try await db.verifiedVersionArtifact(versionID: versionID, projectID: projectID, outputType: kind)
                    results.append((outputType: outType, artifactType: kind, path: verified.path, sha256: verified.sha256))
                }
            }
        }
        guard !results.isEmpty else { throw DatabaseError.invalidMutation("version.outputNotAvailable") }
        return results
    }

    func verifiedExportSource(versionID: String, projectID: String?, outputType: String, reviewToken: String?, reviewStore: SecurityBookmarkStore) async throws -> (path: String, sha256: String) {
        let all = try await verifiedExportSources(versionID: versionID, projectID: projectID, outputTypes: [outputType], reviewToken: reviewToken, reviewStore: reviewStore)
        return (all[0].path, all[0].sha256)
    }
}
