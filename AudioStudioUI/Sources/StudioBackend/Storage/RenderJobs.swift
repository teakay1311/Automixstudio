import Foundation
import StudioFixtures

public struct RenderJobRecord: Sendable {
    public let id: String
    public let state: String
    public let snapshotHash: String
    public let document: JSONValue
    var storageLease: PluginHostLease? = nil
}

extension DatabaseStore {
    func enqueueStereoFallback(_ request: IPCRequestEnvelope) throws -> IPCResponseEnvelope {
        guard let pid = request.projectId, let revision = request.expectedRevision, let parentID = request.payload["jobId"] else {
            throw DatabaseError.invalidMutation("processing.projectAndRevisionRequired")
        }
        return try requestTransaction(request) { store in
            let parent = try store.renderJob(parentID, projectID: pid)
            guard ["waitingForModel", "paused", "failed"].contains(parent.state),
                  parent.document["spec"]?["task"]?.string != "separate_only",
                  parent.document["publication"]?.string != "committed",
                  try store.query("SELECT type FROM projects WHERE id=?", params: [.text(pid)]).first?.first == .text("full_song") else {
                throw DatabaseError.invalidMutation("processing.fallbackScopeUnavailable")
            }
            let current = try store.projectIntent(projectID: pid)
            guard current.revision == revision, var intent = current.intent.object else { throw DatabaseError.casConflict(entity: "project:\(pid)", expected: revision) }
            intent["task"] = .string("master_only")
            let childRequest = IPCRequestEnvelope(sessionId: request.sessionId, command: "processing.start", projectId: pid, expectedRevision: revision, jsonPayload: [:])
            let child = try store.enqueueRender(childRequest, intentJSON: CanonicalJSON.serialize(JSONValue.object(intent).foundation))
            guard let id = child.result?["jobId"] else { throw DatabaseError.integrityCheckFailed("processing.fallbackAdmissionFailed") }
            try store.execute("UPDATE jobs SET parent_id=?,document=json_set(document,'$.spec.parentJobId',?,'$.fallbackReason','stereo_master_only') WHERE id=?", params: [.text(parentID), .text(parentID), .text(id)])
            if parent.state == "paused" { _ = try store.transitionRenderJob(parentID, to: "cancelling") }
            if parent.state != "failed" { _ = try store.transitionRenderJob(parentID, to: "cancelled") }
            return (child.result ?? [:]).merging(["parentJobId": parentID, "fallbackDSP": "true", "task": "master_only"]) { _, new in new }
        }
    }

    public func snapshotPluginContextAndModels(projectID: String) throws -> (pluginContext: SnapshotPluginContext, verifiedModelPins: [JSONValue], modelSources: [String: String], hasVerifiedSeparationModel: Bool) {
        let settingsRows = try query("SELECT document, revision FROM plugin_settings WHERE key='global'")
        var globalAuto = false
        var settingsRev = 0
        if let row = settingsRows.first, row.count == 2, case .text(let raw) = row[0], case .int(let rev) = row[1] {
            settingsRev = Int(rev)
            if let doc = try? JSONValue.decode(Data(raw.utf8)) {
                globalAuto = (doc["enabled"] == .bool(true))
            }
        }
        let projExtRows = try query("SELECT policy FROM plugin_project_extensions WHERE project_id=?", params: [.text(projectID)])
        let policy: String = {
            if let row = projExtRows.first, case .text(let p) = row[0], ["inherit", "auto", "hybrid", "manual"].contains(p) { return p }
            return "inherit"
        }()
        let effectiveAuto: Bool = switch policy {
        case "auto", "hybrid": true
        case "manual": false
        default: globalAuto
        }
        var activeProfileIDs: [String: String] = [:]
        for row in try query("SELECT DISTINCT a.installation_id,a.profile_id FROM plugin_active_profiles a JOIN plugin_effect_pins p ON p.installation_id=a.installation_id JOIN effects e ON e.id=p.effect_id WHERE e.project_id=?", params: [.text(projectID)]) {
            if case .text(let installation) = row[0], case .text(let profile) = row[1] { activeProfileIDs[installation] = profile }
        }
        let modelRows = try query("SELECT model_id, version, sha256, state, document FROM model_versions WHERE lower(state) IN ('verified','ready') ORDER BY model_id, rowid DESC")
        var pins: [JSONValue] = []
        var modelSources: [String: String] = [:]
        var hasSep = false
        var seenModels = Set<String>()
        for row in modelRows {
            guard row.count == 5,
                  case .text(let mid) = row[0],
                  case .text(let ver) = row[1],
                  case .text(let sha) = row[2],
                  case .text(let docRaw) = row[4],
                  sha.count == 64,
                  seenModels.insert(mid).inserted else { continue }
            let doc = (try? JSONValue.decode(Data(docRaw.utf8))) ?? .object([:])
            let backend = doc["backend"]?.string ?? "onnx"
            let runtimeVer = doc["runtimeVersion"]?.string ?? "1.0"
            let localPath = doc["localPath"]?.string ?? doc["path"]?.string ?? ""
            let capability = (doc["capability"]?.string ?? doc["task"]?.string ?? "").lowercased()
            if !localPath.isEmpty {
                modelSources[mid] = localPath
                if capability == "separation" || mid.lowercased().contains("demucs") || mid.lowercased().contains("sep") {
                    hasSep = true
                }
            }
            pins.append(.object([
                "modelId": .string(mid),
                "version": .string(ver),
                "sha256": .string(sha),
                "backend": .string(backend),
                "runtimeVersion": .string(runtimeVer),
            ]))
        }
        return (
            SnapshotPluginContext(pluginPolicy: policy, effectivePluginAutoEnabled: effectiveAuto, pluginSettingsRevision: settingsRev, activeProfileIDs: activeProfileIDs),
            pins,
            modelSources,
            hasSep
        )
    }

    public func enqueueRender(_ request: IPCRequestEnvelope, intentJSON: String?) throws -> IPCResponseEnvelope {
        guard let pid = request.projectId, let revision = request.expectedRevision else { throw DatabaseError.invalidMutation("processing.projectAndRevisionRequired") }
        return try requestTransaction(request) { store in
            let archive = try store.projectArchive(projectID: pid)
            let ctx = try store.snapshotPluginContextAndModels(projectID: pid)
            let resolvedTask: String = {
                if let intentJSON,
                   let obj = try? JSONSerialization.jsonObject(with: Data(intentJSON.utf8)) as? [String: Any],
                   let t = obj["task"] as? String {
                    return t
                }
                if case .text(let raw) = archive.tables["projects"]?.first?["document"],
                   let doc = try? JSONValue.decode(Data(raw.utf8)) {
                    return ProjectIntent.read(document: doc)["task"]?.string ?? "mix_master"
                }
                return "mix_master"
            }()
            let effectiveModelPins = (resolvedTask == "separate_only") ? ctx.verifiedModelPins : []
            let artifactsRoot = store.artifactsRootURL()
            let snapshot = try ProjectSnapshot.build(
                archive: archive,
                intentJSON: intentJSON,
                pluginContext: ctx.pluginContext,
                verifiedModelPins: effectiveModelPins,
                artifactsRoot: artifactsRoot,
                repoRoot: store.repoRoot
            )
            guard snapshot.revision == revision else { throw DatabaseError.casConflict(entity: "project:\(pid)", expected: revision) }
            let value = try JSONValue.decode(Data(snapshot.json.utf8))
            if value["intent"]?["task"]?.string == "separate_only" {
                guard ctx.hasVerifiedSeparationModel else { throw DatabaseError.invalidMutation("processing.verifiedSeparationModelRequired") }
            }
            // A permission in a submitted intent cannot grant consent by itself.
            // Every allowed permission in the frozen snapshot must match a persisted native consent grant in projects.document["consentGrants"].
            let snapshotPerms = (value["intent"]?["permissions"]?.array ?? []).filter { $0["allowed"] == .bool(true) }
            if !snapshotPerms.isEmpty {
                let projectDocRaw: String
                if case .text(let raw) = archive.tables["projects"]?.first?["document"] { projectDocRaw = raw } else { projectDocRaw = "{}" }
                let projectDoc = try JSONValue.decode(Data(projectDocRaw.utf8))
                let ledger = projectDoc["consentGrants"]?.array ?? []
                let allBacked = snapshotPerms.allSatisfy { perm in
                    ledger.contains { entry in
                        entry["trackId"] == perm["trackId"] &&
                        entry["kind"] == perm["kind"] &&
                        entry["sourceHash"] == perm["sourceHash"] &&
                        entry["region"] == perm["region"] &&
                        entry["allowed"] == .bool(true)
                    }
                }
                guard allBacked else { throw DatabaseError.invalidMutation("processing.nativeConsentLedgerRequired") }
            }
            let id = UUID().uuidString, now = ISO8601DateFormatter().string(from: Date())
            let spec: [String: JSONValue] = ["jobId":.string(id),"projectId":.string(pid),"revision":.integer(Int64(revision)),"snapshotHash":.string(snapshot.hash),"task":value["intent"]?["task"] ?? .string("mix_master"),"intent":value["intent"] ?? .null,"modelPins":.array(snapshot.modelPins),"state":.string("queued"),"attempt":.integer(0),"createdAt":.string(now)]
            let schema = try JSONValue.decode(Data(contentsOf: store.repoRoot.appendingPathComponent("contracts/domain.schema.json")))
            try JSONSchemaValidator(root: schema).validate(.object(spec), schema:.object(["$ref":.string("#/$defs/job")]))
            let pluginSourcesValue: JSONValue = .object(snapshot.pluginSources.mapValues { dict in
                .object(dict.mapValues(JSONValue.string))
            })
            let metadata = JSONValue.object([
                "spec": .object(spec),
                "sources": .object(snapshot.sources.mapValues(JSONValue.string)),
                "pluginSources": pluginSourcesValue,
                "modelSources": .object(ctx.modelSources.mapValues(JSONValue.string)),
                "publication": .string("pending"),
                "processingBackend": try RuntimeLocator.processingBackend(repoRoot:store.repoRoot),
                "recoveryHold": .bool(false),
            ])
            let existing = try store.query("SELECT document FROM snapshots WHERE hash=?", params:[.text(snapshot.hash)])
            if let row = existing.first { guard row[0] == .text(snapshot.json) else { throw DatabaseError.integrityCheckFailed("Snapshot identity conflict") } }
            else {
                try store.execute("INSERT INTO snapshots(hash,project_id,revision,document) VALUES(?,?,?,?)", params:[.text(snapshot.hash),.text(pid),.int(Int64(revision)),.text(snapshot.json)])
                try store.execute("""
                    INSERT OR IGNORE INTO plugin_snapshot_pins(snapshot_hash,effect_id,installation_id,profile_id,state_artifact_id,document)
                    SELECT ?,p.effect_id,p.installation_id,p.profile_id,p.state_artifact_id,p.document
                    FROM plugin_effect_pins p JOIN effects e ON e.id=p.effect_id WHERE e.project_id=?
                    """, params: [.text(snapshot.hash), .text(pid)])
            }
            try store.execute("INSERT INTO jobs(id,snapshot_hash,parent_id,state,queue_order,document) VALUES(?,?,NULL,'queued',(SELECT COALESCE(MAX(queue_order),-1)+1 FROM jobs),?)", params:[.text(id),.text(snapshot.hash),.text(try CanonicalJSON.serialize(metadata.foundation))])
            for pin in snapshot.modelPins {
                if let mid = pin["modelId"]?.string, let ver = pin["version"]?.string {
                    try store.execute("INSERT OR IGNORE INTO job_models(job_id, model_id, version) VALUES (?, ?, ?)", params: [.text(id), .text(mid), .text(ver)])
                }
            }
            try store.appendRenderEvent(jobID:id,stage:"queued",state:"queued",progress:0)
            return ["jobId":id,"state":"queued","snapshotHash":snapshot.hash,"revision":String(revision)]
        }
    }

    public func renderJob(_ id: String, projectID: String? = nil) throws -> RenderJobRecord {
        let rows = try query("SELECT j.state,j.snapshot_hash,j.document,s.project_id FROM jobs j JOIN snapshots s ON s.hash=j.snapshot_hash WHERE j.id=?",params:[.text(id)])
        guard let row = rows.first, case .text(let state)=row[0],case .text(let hash)=row[1],case .text(let doc)=row[2],case .text(let owner)=row[3], projectID == nil || projectID == owner else { throw DatabaseError.scopeMismatch }
        return RenderJobRecord(id:id,state:state,snapshotHash:hash,document:try JSONValue.decode(Data(doc.utf8)))
    }

    public func appendRenderEvent(jobID:String,stage:String,state:String,progress:Double,message:String? = nil) throws {
        let rows = try query("SELECT COALESCE(MAX(seq),0)+1 FROM job_events WHERE job_id=?",params:[.text(jobID)])
        guard case .int(let seq) = rows[0][0] else { throw DatabaseError.integrityCheckFailed("Job sequence invalid") }
        let event: [String:Any] = ["jobId":jobID,"seq":seq,"stage":stage,"state":state,"progress":min(1,max(0,progress)),"messageKey":message ?? "processing.\(stage)","params":[:],"timestamp":ISO8601DateFormatter().string(from:Date())]
        try execute("INSERT INTO job_events(job_id,seq,document) VALUES(?,?,?)",params:[.text(jobID),.int(seq),.text(try CanonicalJSON.serialize(event))])
    }

    public func transitionRenderJob(_ id:String, projectID:String? = nil, to:String, stage:String? = nil, progress:Double = 0, message:String? = nil) throws -> RenderJobRecord {
        try inTransaction {
            let job = try renderJob(id,projectID:projectID)
            try StateMachineEngine(repoRoot:repoRoot).validateV5Transition(axis:"job",from:job.state,to:to)
            try execute("UPDATE jobs SET state=?,document=json_set(document,'$.stage',?,'$.lastMessage',?) WHERE id=? AND state=?",params:[.text(to),.text(stage ?? to),.text(message ?? "processing.\(to)"),.text(id),.text(job.state)])
            guard changesCount()==1 else { throw DatabaseError.invalidMutation("processing.stateConflict") }
            try appendRenderEvent(jobID:id,stage:stage ?? to,state:to,progress:progress,message:message)
            return try renderJob(id)
        }
    }

    public func claimNextRenderJob() throws -> RenderJobRecord? {
        try inTransaction {
            let storageLease = try acquireStorageLease()
            if try pluginHostIsBusy() { return nil }
            let paused = try query("SELECT json_extract(document,'$.paused') FROM settings WHERE key='queue.control'")
            if paused.first?.first == .int(1) { return nil }
            let busy = try query("SELECT 1 FROM jobs WHERE state IN ('preflight','running','pausing','cancelling') UNION ALL SELECT 1 FROM plugin_scan_jobs WHERE state IN ('queued','running','pause_requested','cancel_requested') LIMIT 1")
            guard busy.isEmpty else { return nil }
            let rows = try query("SELECT id FROM jobs WHERE (state='queued' OR (state='paused' AND json_extract(document,'$.resumeRequested')=1)) AND COALESCE(json_extract(document,'$.recoveryHold'),0)=0 ORDER BY queue_order,rowid LIMIT 1")
            guard let row=rows.first,case .text(let id)=row[0] else { return nil }
            var job = try transitionRenderJob(id,to:"preflight")
            job.storageLease = storageLease
            try execute("UPDATE jobs SET document=json_set(document,'$.ownerPID',?) WHERE id=?",params:[.int(Int64(ProcessInfo.processInfo.processIdentifier)),.text(id)])
            return job
        }
    }

    public func finishRenderJob(_ id:String,versionID:String,versionJSON:String,qcJSON:String,resultJSON:String,artifacts:[[String:JSONValue]],overall:String) throws {
        try inTransaction {
            let job=try renderJob(id)
            guard job.state=="running",let pid=job.document["spec"]?["projectId"]?.string,let revision=job.document["spec"]?["revision"]?.integer else { throw DatabaseError.invalidMutation("processing.notPublishable") }
            let terminal=overall=="PASS" ? "completed":"partial"
            try StateMachineEngine(repoRoot:repoRoot).validateV5Transition(axis:"job",from:job.state,to:terminal)
            let qcID="qc-\(versionID)"
            try execute("INSERT INTO render_versions(id,project_id,snapshot_hash,parent_id,document) VALUES(?,?,?,NULL,?)",params:[.text(versionID),.text(pid),.text(job.snapshotHash),.text(versionJSON)])
            try execute("""
                INSERT OR IGNORE INTO plugin_saved_pins(owner_type,owner_id,effect_id,installation_id,profile_id,state_artifact_id,document)
                SELECT 'version',?,effect_id,installation_id,profile_id,state_artifact_id,document
                FROM plugin_snapshot_pins WHERE snapshot_hash=?
                """, params: [.text(versionID), .text(job.snapshotHash)])
            try execute("INSERT INTO qc_reports(id,version_id,document) VALUES(?,?,?)",params:[.text(qcID),.text(versionID),.text(qcJSON)])
            for artifact in artifacts {
                guard let aid=artifact["id"]?.string,let sha=artifact["sha256"]?.string,let path=artifact["relativePath"]?.string,let kind=artifact["kind"]?.string,let bytes=artifact["bytes"]?.integer else { throw DatabaseError.integrityCheckFailed("Artifact metadata invalid") }
                try execute("INSERT INTO artifacts(id,sha256,relative_path,kind,bytes,state) VALUES(?,?,?,?,?,'ready')",params:[.text(aid),.text(sha),.text(path),.text(kind),.int(bytes)])
                try execute("INSERT INTO version_artifacts(version_id,artifact_id,output_type) VALUES(?,?,?)",params:[.text(versionID),.text(aid),.text(kind)])
            }
            try execute("UPDATE jobs SET state=?,document=json_set(document,'$.result',json(?),'$.publication','committed','$.versionId',?) WHERE id=? AND state='running'",params:[.text(terminal),.text(resultJSON),.text(versionID),.text(id)])
            guard changesCount()==1 else { throw DatabaseError.invalidMutation("processing.stateConflict") }
            try execute("UPDATE projects SET document=json_set(document,'$.currentVersionId',?,'$.renderStale',json('false')) WHERE id=? AND revision=?",params:[.text(versionID),.text(pid),.int(revision)])
            try appendRenderEvent(jobID:id,stage:"publish",state:terminal,progress:1)
        }
    }
}

extension DatabaseStore {
    public func requestRenderResume(_ request:IPCRequestEnvelope) throws -> IPCResponseEnvelope {
        guard let id=request.payload["jobId"] else { throw DatabaseError.invalidMutation("processing.jobIDRequired") }
        return try requestTransaction(request) { store in
            let job=try store.renderJob(id,projectID:request.projectId)
            guard job.state=="paused" else { throw DatabaseError.invalidMutation("processing.notPaused") }
            let backend=try RuntimeLocator.processingBackend(repoRoot:store.repoRoot)
            try store.execute("UPDATE jobs SET document=json_set(document,'$.processingBackend',json(?),'$.resumeRequested',json('true'),'$.recoveryHold',json('false')) WHERE id=?",params:[.text(try CanonicalJSON.serialize(backend.foundation)),.text(id)])
            try store.appendRenderEvent(jobID:id,stage:"resumeRequested",state:"paused",progress:0)
            return ["jobId":id,"state":"paused","resumeRequested":"true"]
        }
    }

    public func retryRender(_ request:IPCRequestEnvelope) throws -> IPCResponseEnvelope {
        guard let id=request.payload["jobId"] else { throw DatabaseError.invalidMutation("processing.jobIDRequired") }
        return try requestTransaction(request) { store in
            let job=try store.renderJob(id,projectID:request.projectId)
            guard ["failed","cancelled","partial"].contains(job.state),var metadata=job.document.object,var spec=metadata["spec"]?.object else { throw DatabaseError.invalidMutation("processing.notRetryable") }
            let attempt=(spec["attempt"]?.integer ?? 0)+1
            guard attempt<=3 else { throw DatabaseError.invalidMutation("processing.retryLimit") }
            let next=UUID().uuidString
            spec["jobId"] = .string(next);spec["attempt"] = .integer(attempt);spec["parentJobId"] = .string(id)
            spec["state"] = .string("queued");spec["createdAt"] = .string(ISO8601DateFormatter().string(from:Date()))
            let outputRequirements = metadata["outputRequirements"]
            metadata = [
                "spec": .object(spec),
                "sources": metadata["sources"] ?? .object([:]),
                "pluginSources": metadata["pluginSources"] ?? .object([:]),
                "modelSources": metadata["modelSources"] ?? .object([:]),
                "publication": .string("pending"),
                "processingBackend": try RuntimeLocator.processingBackend(repoRoot:store.repoRoot),
                "recoveryHold": .bool(false),
            ]
            if let outputRequirements { metadata["outputRequirements"] = outputRequirements }
            try store.execute("INSERT INTO jobs(id,snapshot_hash,parent_id,state,queue_order,document) VALUES(?,?,?,'queued',(SELECT COALESCE(MAX(queue_order),-1)+1 FROM jobs),?)",params:[.text(next),.text(job.snapshotHash),.text(id),.text(try CanonicalJSON.serialize(JSONValue.object(metadata).foundation))])
            try store.execute("INSERT OR IGNORE INTO job_models(job_id,model_id,version) SELECT ?,model_id,version FROM job_models WHERE job_id=?",params:[.text(next),.text(id)])
            try store.appendRenderEvent(jobID:next,stage:"queued",state:"queued",progress:0)
            return ["jobId":next,"parentJobId":id,"state":"queued","snapshotHash":job.snapshotHash]
        }
    }

    public func updateRenderQueue(_ request:IPCRequestEnvelope) throws -> IPCResponseEnvelope {
        try requestTransaction(request) { store in
            switch request.command {
            case "queue.add":
                guard let ids=request.jsonPayload?["projectIds"]?.array?.compactMap(\.string),!ids.isEmpty,Set(ids).count==ids.count,let intent=request.jsonPayload?["intent"] else { throw DatabaseError.invalidMutation("queue.projectsAndIntentRequired") }
                let intentJSON=try CanonicalJSON.serialize(intent.foundation)
                var jobs:[String]=[]
                for pid in ids {
                    let rows=try store.query("SELECT revision FROM projects WHERE id=?",params:[.text(pid)])
                    guard let row=rows.first,case .int(let revision)=row[0] else { throw DatabaseError.scopeMismatch }
                    if ids.count == 1, let expected = request.expectedRevision {
                        guard request.projectId == nil || request.projectId == pid else { throw DatabaseError.scopeMismatch }
                        guard Int(revision) == expected else { throw DatabaseError.casConflict(entity: "project:\(pid)", expected: expected) }
                    }
                    let child=IPCRequestEnvelope(command:"processing.start",projectId:pid,expectedRevision:Int(revision))
                    let response=try store.enqueueRender(child,intentJSON:intentJSON)
                    guard let id=response.result?["jobId"] else { throw DatabaseError.integrityCheckFailed("Queue job missing") }
                    if let output = request.jsonPayload?["outputRequirements"] { try store.execute("UPDATE jobs SET document=json_set(document,'$.outputRequirements',json(?)) WHERE id=?", params:[.text(try CanonicalJSON.serialize(output.foundation)),.text(id)]) }
                    jobs.append(id)
                }
                return ["jobIdsJson":try CanonicalJSON.serialize(jobs),"count":String(jobs.count)]
            case "queue.reorder":
                let rows=try store.query("SELECT id FROM jobs WHERE state='queued' ORDER BY queue_order,rowid")
                let pending=rows.compactMap { row -> String? in if case .text(let id)=row[0] { id } else { nil } }
                let ordered:[String]
                if let ids=request.jsonPayload?["orderedJobIds"]?.array?.compactMap(\.string) { ordered=ids }
                else if let id=request.payload["jobId"],let to=request.payload["toIndex"].flatMap(Int.init),let from=pending.firstIndex(of:id),pending.indices.contains(to) {
                    var ids=pending;ids.remove(at:from);ids.insert(id,at:to);ordered=ids
                } else { throw DatabaseError.invalidMutation("queue.orderRequired") }
                guard Set(ordered)==Set(pending),Set(ordered).count==ordered.count else { throw DatabaseError.invalidMutation("queue.onlyPendingOrder") }
                for (index,id) in ordered.enumerated() { try store.execute("UPDATE jobs SET queue_order=? WHERE id=? AND state='queued'",params:[.int(Int64(index)),.text(id)]) }
                return ["orderedJobIdsJson":try CanonicalJSON.serialize(ordered)]
            case "queue.pauseAll","queue.resume":
                let paused=request.command=="queue.pauseAll"
                let json=try CanonicalJSON.serialize(["paused":paused])
                try store.execute("INSERT INTO settings(key,document) VALUES('queue.control',?) ON CONFLICT(key) DO UPDATE SET document=excluded.document",params:[.text(json)])
                if !paused {
                    let backend=try RuntimeLocator.processingBackend(repoRoot:store.repoRoot)
                    try store.execute("UPDATE jobs SET document=json_set(document,'$.processingBackend',json(?),'$.recoveryHold',json('false'),'$.resumeRequested',json('true')) WHERE state IN ('queued','paused')",params:[.text(try CanonicalJSON.serialize(backend.foundation))])
                }
                return ["paused":String(paused)]
            case "queue.remove":
                guard let id=request.payload["jobId"],try store.renderJob(id).state=="queued" else { throw DatabaseError.invalidMutation("queue.onlyPendingRemove") }
                _=try store.transitionRenderJob(id,to:"cancelled")
                return ["jobId":id,"state":"cancelled"]
            case "queue.edit":
                guard let id=request.payload["jobId"],let intent=request.jsonPayload?["intent"] else { throw DatabaseError.invalidMutation("queue.jobAndIntentRequired") }
                let old=try store.renderJob(id)
                guard old.state=="queued",let pid=old.document["spec"]?["projectId"]?.string else { throw DatabaseError.invalidMutation("queue.onlyPendingEdit") }
                guard request.projectId == nil || request.projectId == pid else { throw DatabaseError.scopeMismatch }
                try ProjectIntent.validate(intent, repoRoot: store.repoRoot)
                guard intent["task"] == old.document["spec"]?["task"], intent["permissions"] == old.document["spec"]?["intent"]?["permissions"] else { throw DatabaseError.invalidMutation("queue.scopeChangeRequiresNewJob") }
                guard case .text(let raw) = try store.query("SELECT document FROM snapshots WHERE hash=?", params:[.text(old.snapshotHash)]).first?.first,
                      var snapshot = try JSONValue.decode(Data(raw.utf8)).object,
                      var metadata = old.document.object, var spec = metadata["spec"]?.object else { throw DatabaseError.integrityCheckFailed("queue.snapshotMissing") }
                if let reference = intent["referenceId"]?.string {
                    guard snapshot["assets"]?.array?.contains(where: { $0["id"] == .string(reference) }) == true,
                          metadata["sources"]?[reference]?.string != nil,
                          snapshot["tracks"]?.array?.contains(where: { $0["assetId"] == .string(reference) }) != true else {
                        throw DatabaseError.invalidMutation("snapshot.referenceMissing")
                    }
                }
                snapshot["intent"] = intent; snapshot.removeValue(forKey:"snapshotHash")
                let hash = try CanonicalJSON.sha256Hex(of:JSONValue.object(snapshot).foundation)
                snapshot["snapshotHash"] = .string(hash)
                let json = try CanonicalJSON.serialize(JSONValue.object(snapshot).foundation)
                let domain = try JSONValue.decode(Data(contentsOf:store.repoRoot.appendingPathComponent("contracts/domain.schema.json")))
                try JSONSchemaValidator(root:domain).validate(.object(snapshot))
                try store.execute("INSERT OR IGNORE INTO snapshots(hash,project_id,revision,document) SELECT ?,project_id,revision,? FROM snapshots WHERE hash=?", params:[.text(hash),.text(json),.text(old.snapshotHash)])
                try store.execute("INSERT OR IGNORE INTO plugin_snapshot_pins(snapshot_hash,effect_id,installation_id,profile_id,state_artifact_id,document) SELECT ?,effect_id,installation_id,profile_id,state_artifact_id,document FROM plugin_snapshot_pins WHERE snapshot_hash=?",params:[.text(hash),.text(old.snapshotHash)])
                spec["intent"] = intent; spec["snapshotHash"] = .string(hash); metadata["spec"] = .object(spec)
                if let output = request.jsonPayload?["outputRequirements"] { metadata["outputRequirements"] = output }
                try store.execute("UPDATE jobs SET snapshot_hash=?,document=? WHERE id=? AND state='queued'",params:[.text(hash),.text(try CanonicalJSON.serialize(JSONValue.object(metadata).foundation)),.text(id)])
                try store.appendRenderEvent(jobID:id,stage:"snapshotReplaced",state:"queued",progress:0)
                return ["jobId":id,"snapshotHash":hash,"state":"queued"]
            default:throw DatabaseError.invalidMutation("queue.unknownCommand")
            }
        }
    }
}

extension DatabaseStore {
    public func requestRenderPause(_ request:IPCRequestEnvelope) throws -> IPCResponseEnvelope {
        guard let id=request.payload["jobId"] else { throw DatabaseError.invalidMutation("processing.jobIDRequired") }
        return try requestTransaction(request) { store in
            var job=try store.renderJob(id,projectID:request.projectId)
            if ["completed","partial","cancelled","failed","paused","pausing"].contains(job.state) { return ["jobId":id,"state":job.state] }
            if job.state=="preflight" { job=try store.transitionRenderJob(id,to:"running",stage:"preflight") }
            guard job.state=="running" else { throw DatabaseError.invalidMutation("processing.notRunning") }
            _=try store.transitionRenderJob(id,to:"pausing")
            return ["jobId":id,"state":"pausing"]
        }
    }

    /// Called only while holding the native scheduler lease. No abandoned job is auto-run.
    public func reconcileRenderRecords() throws -> [String] {
        try inTransaction {
            let rows=try query("SELECT id FROM jobs WHERE state IN ('queued','preflight','running','pausing','cancelling','paused')")
            var pending:[String]=[]
            for row in rows {
                guard case .text(let id)=row[0] else { throw DatabaseError.integrityCheckFailed("Job ID invalid") }
                let job=try renderJob(id)
                if job.state=="pausing" { _=try transitionRenderJob(id,to:"paused",message:"processing.interruptedRestartPhase") }
                else if job.state=="cancelling" { _=try transitionRenderJob(id,to:"cancelled") }
                else if ["preflight","running"].contains(job.state) { _=try transitionRenderJob(id,to:"failed",message:"processing.interrupted") }
                try execute("UPDATE jobs SET document=json_set(document,'$.recoveryHold',json('true'),'$.resumeRequested',json('false')) WHERE id=?",params:[.text(id)])
                pending.append(id)
            }
            return pending
        }
    }
}

