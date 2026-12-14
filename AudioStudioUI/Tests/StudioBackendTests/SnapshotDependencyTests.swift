import Foundation
import Testing
@testable import StudioBackend

struct SnapshotDependencyTests {
    private func fixture(_ dir: URL) async throws -> (DatabaseStore, IPCCommandRouter, String) {
        let db = try DatabaseStore(dbURL: dir.appendingPathComponent("test.sqlite"))
        let router = try IPCCommandRouter(db: db, backupDirectory: dir.appendingPathComponent("backup"))
        let created = await router.dispatch(IPCRequestEnvelope(command: "project.create", idempotencyKey: UUID().uuidString,
            jsonPayload: ["name": .string("QA"), "type": .string("full_song")]))
        let pid = try #require(created.result?["projectId"])
        let song = dir.appendingPathComponent("song.wav")
        try BackendTestFixtures.writeProgram(to: song, seconds: 0.25, seed: 42)
        let hash = try CanonicalJSON.sha256Hex(fileAt: song)
        let doc = try CanonicalJSON.serialize(["path": song.path, "sampleRate": 48000, "frames": 12000])
        try await db.executeBatch([
            ("INSERT INTO assets VALUES('song',?,?,'loc_song',?)", [.text(pid), .text(hash), .text(doc)]),
            ("INSERT INTO buses VALUES('main',?,NULL,'{\"kind\":\"master\"}')", [.text(pid)]),
            ("INSERT INTO tracks(id,project_id,asset_id,bus_id,document) VALUES('t',?,'song','main','{}')", [.text(pid)])])
        return (db, router, pid)
    }

    private func version(_ db: DatabaseStore, _ pid: String, _ graph: [String: JSONValue]) async throws -> String {
        var body = graph
        body.removeValue(forKey: "snapshotHash")
        let key = try CanonicalJSON.sha256Hex(of: JSONValue.object(body).foundation)
        body["snapshotHash"] = .string(key)
        let id = UUID().uuidString
        let doc = try CanonicalJSON.serialize(["version": ["id": id, "projectId": pid, "snapshotHash": key, "task": "mix_master", "outputs": []]])
        try await db.executeBatch([
            ("INSERT INTO snapshots(hash,project_id,revision,document) VALUES(?,?,?,?)",
             [.text(key), .text(pid), .int(body["project"]!["revision"]!.integer!), .text(try CanonicalJSON.serialize(JSONValue.object(body).foundation))]),
            ("INSERT INTO render_versions(id,project_id,snapshot_hash,parent_id,document) VALUES(?,?,?,NULL,?)", [.text(id), .text(pid), .text(key), .text(doc)])])
        return id
    }

    private func restore(_ db: DatabaseStore, _ router: IPCCommandRouter, _ pid: String, _ id: String) async throws -> IPCResponseEnvelope {
        let rev = try await db.projectIntent(projectID: pid).revision
        let hash = try await db.versionRestoreConfirmationHash(versionID: id, projectID: pid, expectedRevision: rev)
        let token = await router.securityStore.registerConfirmation(action: "version.restore", entityID: id, contentHash: hash)
        return await router.dispatch(IPCRequestEnvelope(command: "version.restore", projectId: pid, expectedRevision: rev,
            idempotencyKey: UUID().uuidString, jsonPayload: ["versionId": .string(id), "confirmationToken": .string(token)]))
    }

    @Test func replacingReferenceAndRestoringHistoricalSuperset() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let (db, router, pid) = try await fixture(dir)
        let bridge = AudioEngineBridge(db: db)
        await bridge.registerHandlers(on: router)
        let a = dir.appendingPathComponent("old.wav"), b = dir.appendingPathComponent("active.wav")
        var recipes: [[String: JSONValue]] = []
        for (index, url) in [a,b].enumerated() {
            try BackendTestFixtures.writeProgram(to: url, seconds: 0.25, seed: UInt64(111+index))
            let token = await router.securityStore.stageReferenceURL(url)
            let current = try await db.projectIntent(projectID: pid)
            let req = IPCRequestEnvelope(command: "intent.apply", projectId: pid, expectedRevision: current.revision,
                idempotencyKey: UUID().uuidString, jsonPayload: ["intent": current.intent])
            let bound = await router.dispatchIntentFromNative(req, edit: .reference(fileToken: token, preserveDynamics: true))
            await router.securityStore.finishReferenceURL(token, committed: bound.ok)
            try #require(bound.ok, "\(String(describing: bound.error))")
            let snapshot = try ProjectSnapshot.build(archive: await db.projectArchive(projectID: pid), intentJSON: nil)
            #expect(Set(snapshot.sources.values) == [dir.appendingPathComponent("song.wav").path, url.path])
            recipes.append(try #require(try JSONValue.decode(Data(snapshot.json.utf8)).object))
        }
        await bridge.stopWorker()
        let oldVersion = try await version(db, pid, recipes[0])
        let newVersion = try await version(db, pid, recipes[1])
        var legacy = recipes[1]
        let former = try #require(recipes[0]["assets"]?.array?.first { $0["id"] == recipes[0]["intent"]?["referenceId"] })
        legacy["assets"] = .array(legacy["assets"]!.array! + [former])
        let legacyVersion = try await version(db, pid, legacy)
        let frozen = try await db.query("SELECT hash,document FROM snapshots ORDER BY hash")
        try FileManager.default.moveItem(at: a, to: dir.appendingPathComponent("aside.wav"))
        for id in [newVersion, legacyVersion] {
            let result = try await restore(db,router,pid,id)
            #expect(result.ok, "\(String(describing: result.error))")
        }
        let previous = try await restore(db,router,pid,oldVersion)
        #expect(!previous.ok && previous.error?.messageKey == "version.sourceChangedOrMissing")
        let before = try await db.projectArchive(projectID: pid).json()
        try FileManager.default.moveItem(at: b, to: dir.appendingPathComponent("away.wav"))
        for missing in [true,false] {
            if !missing { try BackendTestFixtures.writeProgram(to: b, seconds: 0.25, seed: 999) }
            let invalid = try await restore(db,router,pid,legacyVersion)
            #expect(!invalid.ok && invalid.error?.messageKey == "version.sourceChangedOrMissing")
            let after = try await db.projectArchive(projectID: pid).json()
            #expect(before == after)
        }
        let unchanged = try await db.query("SELECT hash,document FROM snapshots ORDER BY hash")
        #expect(frozen == unchanged)
    }

    @Test func policyIsPreservedOnV1AndRestoredOnV2() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let (db,router,pid) = try await fixture(dir)
        let base = try ProjectSnapshot.build(archive: await db.projectArchive(projectID: pid), intentJSON: nil)
        var recipe = try #require(try JSONValue.decode(Data(base.json.utf8)).object)
        let v1 = try await version(db,pid,recipe)
        let query = "SELECT policy,document FROM plugin_project_extensions WHERE project_id=?"
        let args: [SQLiteValue] = [.text(pid)]
        let empty = try await restore(db,router,pid,v1)
        let absent = try await db.query(query,params:args)
        #expect(empty.ok && absent.isEmpty)
        let metadata = #"{"test":"retain"}"#
        try await db.execute("INSERT INTO plugin_project_extensions VALUES(?,'manual',?)",params:args + [.text(metadata)])
        let manual = try await restore(db,router,pid,v1)
        let retained = try await db.query(query,params:args)
        #expect(manual.ok && retained == [[.text("manual"),.text(metadata)]])
        recipe["schemaVersion"] = .integer(2)
        recipe["pluginSettingsRevision"] = .integer(0)
        recipe["effectivePluginAutoEnabled"] = .bool(true)
        recipe["pluginPolicy"] = .string("hybrid")
        let v2 = try await version(db,pid,recipe)
        let valid = try await restore(db,router,pid,v2)
        let changed = try await db.query(query,params:args)
        #expect(valid.ok && changed == [[.text("hybrid"),.text(metadata)]])
        let rev = try await db.projectIntent(projectID: pid).revision
        _ = try await db.moveDraftHistory(projectID:pid,expectedRevision:rev,redo:false)
        let undone = try await db.query(query,params:args)
        #expect(undone == retained)
        _ = try await db.moveDraftHistory(projectID:pid,expectedRevision:rev+1,redo:true)
        let redone = try await db.query(query,params:args)
        #expect(redone == changed)
        for policy in [JSONValue.string("invalid"), nil] {
            recipe["pluginPolicy"] = policy
            let invalid = try await version(db,pid,recipe)
            let before = try await db.projectArchive(projectID:pid).json()
            let result = try await restore(db,router,pid,invalid)
            let after = try await db.projectArchive(projectID:pid).json()
            #expect(!result.ok && before == after)
        }
    }

    @Test func conservativeLinkClosure() throws {
        var graph: [String: Any] = ["tracks": [["assetId": "song"]], "intent": ["referenceId": "active"],
            "effects": [["mode":"off", "params":["reference.referenceId":"bound", "nested":[["link":"opaque"]]]]]]
        let all: Set<String> = ["song","active","bound","opaque","unused"]
        #expect(try ProjectSnapshot.requiredAssetIDs(in: graph, available: all) == all.subtracting(["unused"]))
        #expect(throws: DatabaseError.self) { try ProjectSnapshot.requiredAssetIDs(in: graph, available: all.subtracting(["active"])) }
        graph["assets"] = [["decodeRef":"unknown"]]
        #expect(try ProjectSnapshot.requiredAssetIDs(in: graph, available: all) == all)
    }
}
