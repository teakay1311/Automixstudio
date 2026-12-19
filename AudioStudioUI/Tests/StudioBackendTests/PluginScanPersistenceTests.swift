import Foundation
import XCTest
@testable import StudioBackend

@MainActor
final class PluginScanPersistenceTests: XCTestCase {
    private func fixture(reuseHash: Bool, withValidator: Bool = false) async throws -> (DatabaseStore, IPCCommandRouter, URL) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ScanPersistenceQA-\(UUID().uuidString)")
        let db = try DatabaseStore(dbURL: root.appendingPathComponent("studio.sqlite"))
        let router = try IPCCommandRouter(db: db, backupDirectory: root.appendingPathComponent("backup"))
        let fp = String(repeating: "a", count: 64), env = String(repeating: "b", count: 64), hash = String(repeating: "c", count: 64)
        try await db.executeBatch([
            ("INSERT INTO plugin_catalog VALUES('plugin','qa','VST3','qa','{}')", []),
            ("INSERT INTO plugin_installations VALUES('installation','plugin','qa',?,'present','auto','auto','completed',0,0,'{}')", [.text(fp)]),
            ("INSERT INTO plugin_profiles VALUES('canonical','installation',?,?,?,'2026-12-11','{}')", [.text(fp), .text(env), .text(hash)])
        ])
        let state = Data("isolated QA state".utf8)
        let profile: [String: Any] = ["profileId": "incoming", "installationId": "installation", "fingerprint": fp, "environmentHash": env,
            "profileHash": reuseHash ? hash : String(repeating: "d", count: 64), "evidenceIds": [reuseHash ? "evidence" : "missing"],
            "capabilities": [["baseline": ["stateArtifactId": "plugin-state-" + CanonicalJSON.sha256Hex(data: state), "stateHash": CanonicalJSON.sha256Hex(data: state)]]]]
        let reply: [String: Any] = ["ok": true, "support": "auto", "profile": profile, "baselineStateBase64": state.base64EncodedString(),
            "evidenceRecords": [["evidenceId": "evidence", "testId": "qa", "outcome": "pass"]], "observations": [["metric": "qa"]]]
        let payload = root.appendingPathComponent("probe.json")
        try JSONSerialization.data(withJSONObject: reply).write(to: payload)
        let executable = root.appendingPathComponent("AudioEngine/.venv/bin/python")
        try FileManager.default.createDirectory(at: executable.deletingLastPathComponent(), withIntermediateDirectories: true)
        let script = """
        #!/usr/bin/env python3
        import json,os,sys,struct
        while True:
            h=sys.stdin.buffer.read(4)
            if not h:break
            r=json.loads(sys.stdin.buffer.read(struct.unpack('<I',h)[0]))
            if r['op']=='hello':out={'ok':True,'version':'6.0'}
            elif r['op']=='plugin.discover' and os.path.isfile('\(root.appendingPathComponent("discover.json").path)'):
                with open('\(root.appendingPathComponent("discover.json").path)') as f:out=json.load(f)
            elif r['op']=='plugin.discover':out={'ok':True,'plugins':[{'pluginId':'qa-found','identityKey':'qa-found-identity','format':'VST3','nativeId':'qa-found','locatorToken':'qa-found-path','fingerprint':'\(fp)'}]}
            else:
                with open('\(payload.path)') as f:out=json.load(f)
            out.update(seq=r['seq'],launchToken=os.environ['AUDIOSTUDIO_LAUNCH_TOKEN'])
            raw=json.dumps(out).encode()
            sys.stdout.buffer.write(struct.pack('<I',len(raw))+raw)
            sys.stdout.buffer.flush()
        """
        try script.write(to: executable, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
        let worker = root.appendingPathComponent("NativeWorkers/build/PluginWorker")
        try FileManager.default.createDirectory(at: worker.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("#!/bin/sh\nexit 1\n".utf8).write(to: worker)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: worker.path)
        if withValidator {
            try await db.execute("UPDATE plugin_installations SET locator_token=?",params:[.text(root.appendingPathComponent("QA.vst3").path)])
            let validator = root.appendingPathComponent("NativeWorkers/build_pluginval/pluginval_build/pluginval")
            try FileManager.default.createDirectory(at: validator.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("#!/bin/sh\nprintf '%s\\n' 'QA pluginval completed' \"$*\"\nexit 0\n".utf8).write(to: validator)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: validator.path)
        }
        let bridge = AudioEngineBridge(db: db, repoRoot: root)
        await PluginCoordinator(db: db, bridge: bridge, pluginval: PluginvalAdapter(repoRoot: root), repoRoot: root).registerHandlers(on: router)
        return (db, router, root)
    }

    func testB15ScanLogLinksValidatorOutputAndRejectsTamperedArtifact() async throws {
        let (db, router, root) = try await fixture(reuseHash: true, withValidator: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let result = await router.dispatch(IPCRequestEnvelope(command: "plugin.scan", idempotencyKey: "log-scan", jsonPayload: ["installationId": .string("installation"), "expectedRevision": .integer(0)]))
        XCTAssertTrue(result.ok, result.error?.messageKey ?? "")
        let request = IPCRequestEnvelope(command: "plugin.log", jsonPayload: ["installationId": .string("installation"), "diagnosticId": .null])
        let log = await router.dispatch(request)
        XCTAssertTrue(log.ok, log.error?.messageKey ?? "")
        XCTAssertTrue(log.result?["summary"]?.contains("QA pluginval completed") == true)
        let links = try await db.query("SELECT a.relative_path FROM plugin_evidence e JOIN artifacts a ON a.id=e.log_artifact_id WHERE e.installation_id='installation' ORDER BY e.rowid DESC LIMIT 1")
        guard case .text(let relative) = links.first?.first else { XCTFail("Scan did not publish a linked log"); return }
        try Data("changed QA log".utf8).write(to: root.appendingPathComponent("artifacts/" + relative))
        let tampered = await router.dispatch(request)
        XCTAssertFalse(tampered.ok)
        XCTAssertEqual(tampered.error?.code, "DB_ERROR")
        XCTAssertTrue(tampered.error?.messageKey.contains("plugin.logArtifactChanged") == true)
        let checks = try await db.query("PRAGMA foreign_key_check")
        XCTAssertEqual(checks, [])
    }

    func testB15DeepDiagnosticWaitsForRenderUsesRequestedStrictnessAndPreservesProfile() async throws {
        let (db, router, root) = try await fixture(reuseHash: true, withValidator: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let plugin = root.appendingPathComponent("QA.vst3")
        try FileManager.default.createDirectory(at: plugin, withIntermediateDirectories: true)
        try await db.executeBatch([
            ("UPDATE plugin_installations SET locator_token=? WHERE installation_id='installation'", [.text(plugin.path)]),
            ("INSERT INTO plugin_active_profiles VALUES('installation','canonical')", []),
            ("INSERT INTO projects VALUES('render-project','QA','beat_vocal',0,48000,datetime('now'),'{}')", []),
            ("INSERT INTO snapshots VALUES(?,'render-project',0,'{}')", [.text(String(repeating: "e", count: 64))]),
            ("INSERT INTO jobs VALUES('busy-render',?,NULL,'running',0,'{}')", [.text(String(repeating: "e", count: 64))])
        ])
        let request = IPCRequestEnvelope(command: "plugin.diagnose", idempotencyKey: "deep-qa", jsonPayload: ["installationId": .string("installation"), "expectedRevision": .integer(0), "strictness": .integer(8)])
        let reply = await router.dispatch(request)
        XCTAssertTrue(reply.ok, reply.error?.messageKey ?? "")
        guard let jobID = reply.result?["jobId"] else { XCTFail("Diagnose must enqueue a real job"); return }
        let replay = await router.dispatch(request)
        XCTAssertEqual(reply.result, replay.result)
        try await Task.sleep(for: .milliseconds(80))
        let waiting = try await db.query("SELECT state FROM plugin_scan_jobs WHERE job_id=?", params: [.text(jobID)])
        XCTAssertEqual(waiting, [[.text("queued")]], "Deep validation must not compete with an audio render")
        try await db.execute("UPDATE jobs SET state='completed' WHERE id='busy-render'")
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        var state = "queued"
        while ContinuousClock.now < deadline {
            let rows = try await db.query("SELECT j.state,b.state FROM plugin_scan_jobs j JOIN plugin_scan_batches b ON b.batch_id=j.batch_id WHERE j.job_id=?", params: [.text(jobID)])
            if case .text(let value) = rows.first?.first { state = value }
            if state == "succeeded", rows.first?.last == .text("completed") { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(state, "succeeded")
        let log = await router.dispatch(IPCRequestEnvelope(command: "plugin.log", jsonPayload: ["installationId": .string("installation"), "diagnosticId": .null]))
        XCTAssertTrue(log.ok)
        XCTAssertTrue(log.result?["summary"]?.contains("--strictness-level 8") == true)
        let active = try await db.query("SELECT profile_id FROM plugin_active_profiles WHERE installation_id='installation'")
        XCTAssertEqual(active, [[.text("canonical")]])
        let count = try await db.query("SELECT COUNT(*) FROM plugin_scan_jobs")
        XCTAssertEqual(count, [[.int(1)]])
        let stale = await router.dispatch(IPCRequestEnvelope(command: "plugin.diagnose", idempotencyKey: "stale-deep", jsonPayload: ["installationId": .string("installation"), "expectedRevision": .integer(99), "strictness": .integer(8)]))
        XCTAssertFalse(stale.ok)
    }

    func testA17RescanUsesCanonicalProfileForEvidenceAndActivePins() async throws {
        let (db, router, root) = try await fixture(reuseHash: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let result = await router.dispatch(IPCRequestEnvelope(command: "plugin.scan", idempotencyKey: "scan", jsonPayload: ["installationId": .string("installation"), "expectedRevision": .integer(0)]))
        XCTAssertTrue(result.ok, result.error?.messageKey ?? "")
        let active = try await db.query("SELECT profile_id FROM plugin_active_profiles")
        XCTAssertEqual(active, [[.text("canonical")]])
        let evidence = try await db.query("SELECT profile_id FROM plugin_profile_evidence")
        XCTAssertEqual(evidence, [[.text("canonical")]])
        let observations = try await db.query("SELECT profile_id FROM plugin_observations")
        XCTAssertEqual(observations, [[.text("canonical")]])
        let checks = try await db.query("PRAGMA foreign_key_check")
        XCTAssertEqual(checks, [])
    }

    func testB30SecondConnectionCannotClaimACompetingPluginJob() async throws {
        let (db, _, root) = try await fixture(reuseHash: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let fingerprint = String(repeating: "a", count: 64)
        try await db.executeBatch([
            ("INSERT INTO plugin_installations VALUES('installation-2','plugin','qa-2',?,'present','manual','manual_only','unscanned',0,0,'{}')", [.text(fingerprint)]),
            ("INSERT INTO plugin_scan_batches VALUES('exclusive-batch','selected','running',0,'{}')", []),
            ("INSERT INTO plugin_scan_jobs VALUES('exclusive-1','exclusive-batch','installation',?,'queued',0,0,0,'{}')", [.text(fingerprint)]),
            ("INSERT INTO plugin_scan_jobs VALUES('exclusive-2','exclusive-batch','installation-2',?,'queued',1,0,0,'{}')", [.text(fingerprint)])
        ])
        let other = try DatabaseStore(dbURL: root.appendingPathComponent("studio.sqlite"))
        let first = try await db.pluginClaimNextQueuedJobAtomic()
        let second = try await other.pluginClaimNextQueuedJobAtomic()
        XCTAssertNotNil(first.job)
        XCTAssertNil(second.job, "Only one heavy plugin validation may run across coordinators")
        let running = try await db.query("SELECT COUNT(*) FROM plugin_scan_jobs WHERE state='running'")
        XCTAssertEqual(running, [[.int(1)]])
    }

    func testA17FailedScanCommitLeavesNoPublishedOrphanState() async throws {
        let (db, router, root) = try await fixture(reuseHash: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let result = await router.dispatch(IPCRequestEnvelope(command: "plugin.scan", idempotencyKey: "scan", jsonPayload: ["installationId": .string("installation"), "expectedRevision": .integer(0)]))
        XCTAssertFalse(result.ok)
        let artifacts = try await db.query("SELECT id FROM artifacts")
        XCTAssertEqual(artifacts, [])
        let files = (try? FileManager.default.contentsOfDirectory(at: root.appendingPathComponent("artifacts/plugin-states"), includingPropertiesForKeys: nil)) ?? []
        XCTAssertTrue(files.isEmpty, "Failed transaction must not leave newly published state files")
        let logs = (try? FileManager.default.contentsOfDirectory(at: root.appendingPathComponent("artifacts/logs/scans"), includingPropertiesForKeys: nil)) ?? []
        XCTAssertTrue(logs.isEmpty, "Failed transaction must not leave newly published log files")
    }

    func testA17BatchAllocationRollsBackWhenDedupReceiptFails() async throws {
        let (db, router, root) = try await fixture(reuseHash: true, withValidator: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try await db.execute("CREATE TRIGGER fail_batch_receipt BEFORE INSERT ON request_dedup WHEN NEW.idempotency_key='batch-failure' BEGIN SELECT RAISE(ABORT,'QA dedup failure'); END")
        let response = await router.dispatch(IPCRequestEnvelope(command: "plugin.batchStart", idempotencyKey: "batch-failure",
            jsonPayload: ["scope": .string("selected"), "installationIds": .array([.string("installation")]), "inventoryRevision": .integer(0)]))
        XCTAssertFalse(response.ok)
        let batches = try await db.query("SELECT COUNT(*) FROM plugin_scan_batches"), jobs = try await db.query("SELECT COUNT(*) FROM plugin_scan_jobs")
        XCTAssertEqual(batches, [[.int(0)]], "Batch and its idempotent receipt must commit together")
        XCTAssertEqual(jobs, [[.int(0)]])
    }

    func testA17DiscoveryInventoryRollsBackWhenDedupReceiptFails() async throws {
        let (db, router, root) = try await fixture(reuseHash: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try await db.execute("UPDATE plugin_settings SET document=json_set(document,'$.discoveryConsent',json('true')) WHERE key='global'")
        try await db.execute("CREATE TRIGGER fail_discovery_receipt BEFORE INSERT ON request_dedup WHEN NEW.idempotency_key='discover-failure' BEGIN SELECT RAISE(ABORT,'QA dedup failure'); END")
        let reply = await router.dispatch(IPCRequestEnvelope(command: "plugin.discover", idempotencyKey: "discover-failure", jsonPayload: [:]))
        XCTAssertFalse(reply.ok)
        let catalog = try await db.query("SELECT COUNT(*) FROM plugin_catalog WHERE plugin_id='qa-found'")
        let installations = try await db.query("SELECT COUNT(*) FROM plugin_installations WHERE plugin_id='qa-found'")
        XCTAssertEqual(catalog, [[.int(0)]])
        XCTAssertEqual(installations, [[.int(0)]])
    }
}

extension PluginScanPersistenceTests {
    func testDiscoveryRefreshesFingerprintAndMissingOnlyInsideCompletedRoots() async throws {
        let (db,router,root)=try await fixture(reuseHash:true)
        defer { try? FileManager.default.removeItem(at:root) }
        try await db.execute("UPDATE plugin_settings SET document=json_set(document,'$.discoveryConsent',json('true'))")
        let scanned=root.appendingPathComponent("plugins").path
        func discover(_ fingerprint:String?,roots:[String]) async throws -> IPCResponseEnvelope {
            var item:[String:Any]=["pluginId":"qa-found","identityKey":"qa-found-identity","format":"VST3","nativeId":"qa-found","locatorToken":scanned+"/QA.vst3"]
            if let fingerprint { item["fingerprint"]=fingerprint }
            let value:[String:Any]=["ok":true,"plugins":fingerprint == nil ? []:[item],"scannedRoots":roots]
            try JSONSerialization.data(withJSONObject:value).write(to:root.appendingPathComponent("discover.json"))
            return await router.dispatch(IPCRequestEnvelope(command:"plugin.discover",idempotencyKey:UUID().uuidString,jsonPayload:[:]))
        }
        let first=try await discover(String(repeating:"a",count:64),roots:[scanned]);XCTAssertTrue(first.ok)
        try await db.execute("UPDATE plugin_installations SET support='auto',policy='prefer',quarantined=1 WHERE installation_id='inst-qa-found'")
        let changed=try await discover(String(repeating:"b",count:64),roots:[scanned]);XCTAssertTrue(changed.ok)
        let rows=try await db.query("SELECT fingerprint,support,policy,quarantined,scan_state,revision FROM plugin_installations WHERE installation_id='inst-qa-found'")
        XCTAssertEqual(rows,[[.text(String(repeating:"b",count:64)),.text("unverified"),.text("prefer"),.int(1),.text("stale"),.int(1)]])
        let repeated=try await discover(String(repeating:"b",count:64),roots:[scanned]);XCTAssertTrue(repeated.ok)
        let stable=try await db.query("SELECT revision FROM plugin_installations WHERE installation_id='inst-qa-found'");XCTAssertEqual(stable,[[.int(1)]])
        _=try await discover(nil,roots:[])
        let unavailableRoot=try await db.query("SELECT availability FROM plugin_installations WHERE installation_id='inst-qa-found'");XCTAssertEqual(unavailableRoot,[[.text("present")]])
        _=try await discover(nil,roots:[scanned])
        let missing=try await db.query("SELECT availability,revision FROM plugin_installations WHERE installation_id='inst-qa-found'");XCTAssertEqual(missing,[[.text("missing"),.int(2)]])
        let unrelated=try await db.query("SELECT availability FROM plugin_installations WHERE installation_id='installation'");XCTAssertEqual(unrelated,[[.text("present")]])
    }

    func testCompositePaginationRetainsEveryInstallationAcrossPageBoundary() async throws {
        let (db,router,root)=try await fixture(reuseHash:true)
        defer { try? FileManager.default.removeItem(at:root) }
        var statements:[(String,[SQLiteValue])]=[]
        for index in 0..<205 {
            let id=String(format:"p%03d",index)+String(repeating:"x",count:80)
            statements.append(("INSERT INTO plugin_catalog VALUES(?,?,'VST3',?,'{}')",[.text(id),.text(id),.text(id)]))
            for copy in 0..<(index==199 ? 3:1) {
                statements.append(("INSERT INTO plugin_installations VALUES(?,?,?,?,'present','manual','manual_only','completed',0,0,'{}')",[.text(id+"-\(copy)"),.text(id),.text("/qa/"+id+"-\(copy)"),.text(String(repeating:"a",count:64))]))
            }
        }
        try await db.executeBatch(statements)
        var cursor:String?=nil,all:[String]=[],pages=0
        repeat {
            let response=await router.dispatch(IPCRequestEnvelope(command:"plugin.list",jsonPayload:["query":.string(""),"filter":.string("all"),"cursor":cursor.map(JSONValue.string) ?? .null,"limit":.integer(200)]))
            XCTAssertTrue(response.ok,response.error?.messageKey ?? "")
            let rows=try JSONValue.decode(Data(try XCTUnwrap(response.result?["pluginsJson"]).utf8)).array!
            all += rows.compactMap { $0["installationId"]?.string }
            cursor=response.result?["nextCursor"];if pages==0 { XCTAssertGreaterThan(cursor?.count ?? 0,128) };pages += 1
            XCTAssertLessThan(pages,4)
        } while cursor != nil
        XCTAssertEqual(pages,2);XCTAssertEqual(all.count,208);XCTAssertEqual(Set(all).count,208)
        for copy in 0..<3 { XCTAssertTrue(all.contains("p199"+String(repeating:"x",count:80)+"-\(copy)")) }
    }
}

extension PluginScanPersistenceTests {
    func testModelVerificationRejectsTransientAndMalformedConclusionsWithoutCorruptingState() async throws {
        let (db,router,root)=try await fixture(reuseHash:true)
        defer { try? FileManager.default.removeItem(at:root) }
        let hash=String(repeating:"a",count:64)
        try await db.execute("INSERT INTO model_versions VALUES('qa','1',?,'VERIFIED','{\"localPath\":\"/qa/model\"}')",params:[.text(hash)])
        let bridge=AudioEngineBridge(db:db,repoRoot:root)
        let manager=ModelManager(db:db,bridge:bridge);await manager.registerHandlers(on:router)
        let responses:[String]=[
            "{\"ok\":false,\"error\":\"io_timeout\"}",
            "{\"ok\":false,\"state\":\"OTHER\"}",
            "{\"ok\":false,\"state\":\"CORRUPTED\"}",
            "{\"ok\":1,\"state\":\"VERIFIED\",\"actualSha256\":\"\(hash)\"}",
            "{\"ok\":false,\"state\":\"CORRUPTED\",\"actualSha256\":\"\(hash)\"}",
        ]
        for raw in responses {
            try Data(raw.utf8).write(to:root.appendingPathComponent("probe.json"))
            let reply=await router.dispatch(IPCRequestEnvelope(command:"model.verify",idempotencyKey:UUID().uuidString,jsonPayload:["modelId":.string("qa"),"version":.string("1")]))
            XCTAssertFalse(reply.ok,raw)
            let state=try await db.query("SELECT state FROM model_versions WHERE model_id='qa'");XCTAssertEqual(state,[[.text("VERIFIED")]])
        }
        try Data("{\"ok\":false,\"state\":\"CORRUPTED\",\"actualSha256\":\"\(String(repeating:"b",count:64))\"}".utf8).write(to:root.appendingPathComponent("probe.json"))
        let mismatch=await router.dispatch(IPCRequestEnvelope(command:"model.verify",idempotencyKey:UUID().uuidString,jsonPayload:["modelId":.string("qa"),"version":.string("1")]))
        XCTAssertTrue(mismatch.ok)
        let state=try await db.query("SELECT state FROM model_versions WHERE model_id='qa'");XCTAssertEqual(state,[[.text("CORRUPTED")]])
        await bridge.stopWorker()
    }
}
