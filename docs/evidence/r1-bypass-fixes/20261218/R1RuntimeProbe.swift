import Foundation
import StudioBackend
import StudioFixtures

@main struct R1RuntimeProbe {
    static func require(_ value:Bool,_ message:String) throws {
        if !value { throw NSError(domain:"R1 QA",code:1,userInfo:[NSLocalizedDescriptionKey:message]) }
    }
    static func emit(_ object:[String:Any]) throws {
        let data=try JSONSerialization.data(withJSONObject:object,options:[.sortedKeys])
        FileHandle.standardOutput.write(data);FileHandle.standardOutput.write(Data([10]))
    }
    @MainActor static func main() async {
        do {
            let mode=CommandLine.arguments.dropFirst().first ?? "check"
            let runtime=Bundle.main.resourceURL!.appendingPathComponent("Runtime")
            let expected=CommandLine.arguments.dropFirst(2).first
            let stamp:JSONValue
            do { stamp=try RuntimeLocator.processingBackend(repoRoot:runtime) }
            catch {
                guard let expected else { throw error }
                try require(error.localizedDescription.contains(expected),error.localizedDescription)
                try emit(["negativeAccepted":false,"expectedError":expected,"actualError":error.localizedDescription,"bundle":Bundle.main.bundleURL.path])
                return
            }
            try require(expected==nil,"Invalid backend was accepted")
            try require(stamp["dspRevision"] == .integer(4),"Swift revision must be4")
            let python=RuntimeLocator.python(repoRoot:runtime)!
            try require(python.workingDirectory==runtime,"Python must come from bundle")
            try emit(["swiftBackend":stamp.foundation,"bundle":Bundle.main.bundleURL.path,"python":python.executable.path,"mode":mode])
            if mode != "smoke" { return }
            let qa=URL(fileURLWithPath:"/private/tmp/automix-r1-bypass-20261218")
            let root=qa.appendingPathComponent("smoke-data"), input=qa.appendingPathComponent("program.wav")
            let db=try DatabaseStore(dbURL:root.appendingPathComponent("studio.sqlite"),repoRoot:runtime)
            let router=try IPCCommandRouter(db:db,backupDirectory:root.appendingPathComponent("backups"))
            let bridge=AudioEngineBridge(db:db,repoRoot:runtime)
            await bridge.registerHandlers(on:router)
            let coordinator=try ProcessingExportCoordinator(db:db,bridge:bridge)
            await coordinator.registerHandlers(on:router)
            func dispatch(_ command:String,_ revision:Int?,_ body:[String:JSONValue]) async throws -> IPCResponseEnvelope {
                let response=await router.dispatch(.init(command:command,projectId:"R1",expectedRevision:revision,idempotencyKey:UUID().uuidString,jsonPayload:body))
                try require(response.ok,command+": "+(response.error?.messageKey ?? "unknown"))
                return response
            }
            _=try await dispatch("project.create",nil,["name":.string("R1 runtime QA"),"type":.string("multitrack")])
            await router.securityStore.attachDatabase(db)
            let locator=await router.securityStore.registerURL(input)
            let imported=try await dispatch("asset.import",0,["fileTokens":.array([.string(locator)])])
            var revision=Int(imported.result!["revision"]!)!
            let files=try JSONValue.decode(Data(imported.result!["filesJson"]!.utf8))
            let track=files.array!.first!["trackId"]!.string!
            let originalHash=try CanonicalJSON.sha256Hex(fileAt:input)
            for (kind,param) in [("noise_reduction","noise_reduction.strength"),("breath","breath.amount")] {
                var params:[String:JSONValue]=[param:.number(0.05),kind+".region":.null]
                if kind=="noise_reduction" { params["noise_reduction.profile"] = .string("selection") }
                let set=try await dispatch("effect.setParams",revision,["effectId":.string(track+"::"+kind),"params":.object(params)])
                revision=Int(set.result!["revision"]!)!
                let manual=try await dispatch("effect.setMode",revision,["effectId":.string(track+"::"+kind),"mode":.string("manual")])
                revision=Int(manual.result!["revision"]!)!
            }
            let point:JSONValue = .object(["frame":.integer(48000),"value":.number(0.05),"locked":.bool(true)])
            let edit=await router.dispatchAutomationFromNative(.init(command:"automation.edit",projectId:"R1",expectedRevision:revision,idempotencyKey:UUID().uuidString,jsonPayload:["laneId":.string("r1-lane"),"operation":.string("add"),"point":point]),context:.init(projectID:"R1",expectedRevision:revision,effectID:track+"::breath",targetParam:"breath.amount"))
            try require(edit.ok,edit.error?.messageKey ?? "automation failed");revision=Int(edit.result!["revision"]!)!
            let intent=try await db.projectIntent(projectID:"R1")
            let saved=try await dispatch("preset.save",revision,["name":.string("R1 fractional"),"intent":intent.intent])
            let presetID=saved.result!["id"]!
            let snap=try ProjectSnapshot.build(archive:await db.projectArchive(projectID:"R1"),intentJSON:nil,repoRoot:runtime)
            let preview=try await dispatch("processing.preview",revision,["intent":intent.intent,"region":.object(["startFrame":.integer(48000),"endFrame":.integer(96000)])])
            try JSONEncoder().encode(preview).write(to:root.appendingPathComponent("preview.json"))
            let destination=root.appendingPathComponent("export.wav")
            let token=await router.securityStore.registerExportDestination(destination)
            let exportSpec:JSONValue = .object(["outputTypes":.array([.string("master")]),"format":.string("wav"),"rate":.integer(48000),"channels":.integer(2),"bitDepth":.integer(24),"destinationToken":.string(token),"filename":.string("export.wav"),"collisionPolicy":.string("ask")])
            let queued=try await dispatch("queue.add",revision,["projectIds":.array([.string("R1")]),"intent":intent.intent,"outputRequirements":.object(["enabled":.bool(true),"spec":exportSpec])])
            let ids=try JSONDecoder().decode([String].self,from:Data(queued.result!["jobIdsJson"]!.utf8)),id=ids[0]
            let rendered=try await coordinator.waitForJob(id,projectID:"R1",timeout:90)
            try require(rendered.ok,rendered.error?.messageKey ?? "render failed")
            let deadline=Date().addingTimeInterval(30)
            var job=try await db.renderJob(id)
            while job.document["outputExport"]?["state"] == .string("queued"),Date()<deadline {
                try await Task.sleep(for:.milliseconds(50));job=try await db.renderJob(id)
            }
            try require(job.document["outputExport"]?["state"] == .string("completed"),"Export did not complete: \(job.document)")
            try require(job.document["processingBackend"]==stamp,"Job stamp mismatch")
            try require(try CanonicalJSON.sha256Hex(fileAt:input)==originalHash,"Source changed")
            let exportHash=try CanonicalJSON.sha256Hex(fileAt:destination),version=job.document["versionId"]!.string!
            let versionRows=try await db.query("SELECT document FROM render_versions WHERE id=?",params:[.text(version)])
            let before=try await db.projectArchive(projectID:"R1")
            try await coordinator.shutdown();await bridge.stopWorker()
            let reopened=try DatabaseStore(dbURL:root.appendingPathComponent("studio.sqlite"),repoRoot:runtime)
            let after=try await reopened.projectArchive(projectID:"R1")
            for table in ["assets","tracks","effects","automation","presets"] { try require(before.tables[table]==after.tables[table],"Reopen changed "+table) }
            let integrity=try await reopened.query("PRAGMA integrity_check"),fk=try await reopened.query("PRAGMA foreign_key_check")
            try require(integrity == [[.text("ok")]] && fk.isEmpty,"DB integrity failed")
            let versionsAfter=try await reopened.query("SELECT document FROM render_versions WHERE id=?",params:[.text(version)])
            try require(versionsAfter==versionRows,"Completed version changed")
            try require(try CanonicalJSON.sha256Hex(fileAt:destination)==exportHash,"Completed export changed")
            let qc=try await reopened.query("SELECT document FROM qc_reports WHERE version_id=?",params:[.text(version)])
            try emit(["smoke":"passed","jobId":id,"versionId":version,"snapshotHash":snap.hash,"presetId":presetID,
                "sourceHash":originalHash,"exportHash":exportHash,"integrity":"ok","foreignKeys":fk.count,
                "job":job.document.foundation,"qc":qc.map { $0.map { String(describing:$0) } },"database":root.appendingPathComponent("studio.sqlite").path])
        } catch {
            try? emit(["error":error.localizedDescription]);exit(1)
        }
    }
}
