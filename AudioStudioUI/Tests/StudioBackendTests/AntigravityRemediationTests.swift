import Foundation
import XCTest
import StudioFixtures
@testable import StudioBackend

@MainActor
final class AntigravityRemediationTests: XCTestCase {
    private func fixture() throws -> (DatabaseStore, IPCCommandRouter, URL) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("automix-ag-\(UUID().uuidString)")
        let db = try DatabaseStore(dbURL: root.appendingPathComponent("studio.sqlite"))
        return (db, try IPCCommandRouter(db: db, backupDirectory: root.appendingPathComponent("backups")), root)
    }

    private func create(_ router: IPCCommandRouter, id: String = "A", type: String = "beat_vocal") async throws {
        let result = await router.dispatch(IPCRequestEnvelope(command: "project.create", projectId: id, idempotencyKey: UUID().uuidString,
            jsonPayload: ["name": .string(id), "type": .string(type)]))
        XCTAssertTrue(result.ok, "\(String(describing: result.error))")
    }

    private func importTrack(_ db: DatabaseStore, _ router: IPCCommandRouter, root: URL, id: String = "A") async throws -> Int {
        let file = root.appendingPathComponent("source.wav")
        try BackendTestFixtures.writeProgram(to: file, seconds: 0.25, seed: 71)
        let bridge = AudioEngineBridge(db: db)
        await bridge.registerHandlers(on: router)
        let request = await BackendTestFixtures.importRequest(router: router, projectID: id, revision: 0, path: file.path)
        let result = await router.dispatch(request)
        await bridge.stopWorker()
        XCTAssertTrue(result.ok, "\(String(describing: result.error))")
        return try XCTUnwrap(result.result?["revision"].flatMap(Int.init))
    }

    func testR34RejectsUnknownAndTerminalSelfTransitionsButKeepsInstanceCleanup() throws {
        let machine = try StateMachineEngine()
        for state in ["completed", "cancelled", "failed", "partial", "bogus"] {
            XCTAssertThrowsError(try machine.validateV5Transition(axis: "job", from: state, to: state))
        }
        for state in ["succeeded", "failed", "cancelled", "skipped", "bogus"] {
            XCTAssertThrowsError(try machine.validatePluginJobTransition(from: state, to: state))
        }
        XCTAssertThrowsError(try machine.validateV5Transition(axis: "bogus", from: "running", to: "running"))
        XCTAssertNoThrow(try machine.validateV5Transition(axis: "job", from: "running", to: "running"))
        XCTAssertNoThrow(try machine.validatePluginInstanceTransition(from: "failed", to: "released"))
        XCTAssertThrowsError(try machine.validatePluginInstanceTransition(from: "released", to: "released"))
    }

    func testR01LegacyFallbackReadIsPureAndRevisionStable() async throws {
        let (db, router, _) = try fixture()
        try await create(router)
        try await create(router, id: "B")
        try await db.execute("UPDATE projects SET document=json_set(document,'$.intent.fallbackDSP',json('true')) WHERE id='A'")
        let before = try await db.query("SELECT revision,document FROM projects ORDER BY id")
        let first = try await db.projectIntent(projectID: "A")
        XCTAssertNil(first.intent["fallbackDSP"])
        XCTAssertEqual(first.revision, 0)
        let again = try await db.projectIntent(projectID: "A")
        XCTAssertEqual(again.revision, first.revision)
        let after = try await db.query("SELECT revision,document FROM projects ORDER BY id")
        XCTAssertEqual(before, after)
        let backup = try await db.query("SELECT document FROM settings WHERE key='repair.fallback-intent.v1.A'")
        XCTAssertTrue(backup.isEmpty)
    }

    func testR08UndoKeepsCurrentConsentAndCopyDropsHistoricalLedger() async throws {
        let (db, router, _) = try fixture()
        try await create(router)
        try await db.execute("UPDATE projects SET document=json_set(document,'$.consentGrants',json('[{\"trackId\":\"track\",\"allowed\":true}]')) WHERE id='A'")
        let before = try await db.captureDraft(projectID: "A")
        _ = try await db.mutateProject(projectID: "A", expectedRevision: 0, statements: [
            ("UPDATE projects SET name='changed' WHERE id='A'", []),
        ])
        let after = try await db.captureDraft(projectID: "A")
        await db.recordDraftHistory(command: "project.rename", projectID: "A", before: before, after: after)
        try await db.execute("UPDATE projects SET document=json_set(document,'$.consentGrants',json('[{\"trackId\":\"track\",\"allowed\":false}]')) WHERE id='A'")
        _ = try await db.moveDraftHistory(projectID: "A", expectedRevision: 1, redo: false)
        let rows = try await db.query("SELECT name,json_extract(document,'$.consentGrants[0].allowed') FROM projects WHERE id='A'")
        XCTAssertEqual(rows[0], [.text("A"), .int(0)])
        let archive = try await db.projectArchive(projectID: "A")
        let copy = try archive.copied(projectID: "copy", name: "copy")
        guard case .text(let raw) = copy.tables["projects"]?.first?["document"] else { return XCTFail("Missing copy") }
        XCTAssertNil(try JSONValue.decode(Data(raw.utf8))["consentGrants"])
    }

    func testR35aSettingsRepairPreservesRootsAndRevision() async throws {
        let (db, _, _) = try fixture()
        try await db.execute("UPDATE plugin_settings SET revision=3,document='{\"enabled\":false,\"discoveryConsent\":true,\"customRootTokens\":[\"root-token\"],\"revision\":0,\"customRootLocators\":{\"root-token\":\"/private/tmp/plugins\"}}' WHERE key='global'")
        let repaired = try await db.pluginSettings()
        XCTAssertEqual(repaired.revision, 3)
        XCTAssertEqual(repaired.document["revision"], .integer(3))
        XCTAssertNil(repaired.document["customRootLocators"])
        let roots = try await db.pluginRootLocators()
        XCTAssertEqual(roots["root-token"], .string("/private/tmp/plugins"))
        let response = try await db.updatePluginSettings(IPCRequestEnvelope(command: "plugin.setAutoEnabled", idempotencyKey: UUID().uuidString,
            jsonPayload: ["expectedRevision": .integer(3), "enabled": .bool(true)]))
        XCTAssertEqual(response.result?["revision"], "4")
        let next = try await db.pluginSettings()
        XCTAssertEqual(next.document["revision"], .integer(4))
        XCTAssertEqual(next.document["customRootTokens"], .array([.string("root-token")]))
        let replay = try await db.pluginSettings()
        XCTAssertEqual(replay.revision, 4)
    }

    func testR04NotificationPersistsDeduplicatesAndSurvivesReopen() async throws {
        let (db, _, root) = try fixture()
        func notification(_ message: String) -> RenderedNotification {
            RenderedNotification(id: UUID().uuidString, code: "DEVICE_DISCONNECTED", dedupKey: "DEVICE_DISCONNECTED::device", severity: "warn",
                                 message: message, isBlockingModal: false, timestamp: Date(), isRead: false)
        }
        let first = notification("Device lost")
        try await db.persistNotification(first)
        try await db.execute("UPDATE notifications SET read=1")
        try await db.persistNotification(first)
        let read = try await db.query("SELECT read FROM notifications")
        XCTAssertEqual(read[0][0], .int(1))
        try await db.persistNotification(notification("Another device lost"))
        let reopened = try DatabaseStore(dbURL: root.appendingPathComponent("studio.sqlite"))
        let rows = try await reopened.query("SELECT id,code,dedup_key,read,timestamp FROM notifications")
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows[0][0], .text(first.id))
        XCTAssertEqual(rows[0][1], .text("DEVICE_DISCONNECTED"))
        XCTAssertEqual(rows[0][3], .int(0))
        XCTAssertNotEqual(rows[0][4], .null)
    }

    func testR03StorageMoveVerifiesFilesCommitsRootAndKeepsOldRoot() async throws {
        let (db, router, root) = try fixture()
        let source = await db.artifactsRootURL(), original = source.appendingPathComponent("renders/one.wav")
        try FileManager.default.createDirectory(at: original.deletingLastPathComponent(), withIntermediateDirectories: true)
        let data = Data("immutable audio fixture".utf8)
        try data.write(to: original)
        let destination = root.appendingPathComponent("moved")
        let token = await router.securityStore.registerURL(destination)
        let request = IPCRequestEnvelope(command: "storage.move", expectedRevision: 0, idempotencyKey: UUID().uuidString,
            jsonPayload: ["kind": .string("cache"), "destinationToken": .string(token)])
        let response = await router.dispatch(request)
        XCTAssertTrue(response.ok, "\(String(describing: response.error))")
        let movedRoot = await db.artifactsRootURL()
        XCTAssertEqual(movedRoot.path, destination.path)
        XCTAssertEqual(try Data(contentsOf: destination.appendingPathComponent("renders/one.wav")), data)
        XCTAssertEqual(try Data(contentsOf: original), data)
        let replay = await router.dispatch(request)
        XCTAssertEqual(response.result, replay.result)
        let settings = try await db.applicationSettings()
        XCTAssertEqual(settings.revision, 1)
        XCTAssertEqual(settings.document["storage"]?["cacheToken"], .string(token))
        let reopened = try DatabaseStore(dbURL: root.appendingPathComponent("studio.sqlite"))
        let reopenedRoot = await reopened.artifactsRootURL()
        XCTAssertEqual(reopenedRoot.path, destination.path)
    }

    func testR03StorageCollisionAndActiveLeaseLeaveSettingsUnchanged() async throws {
        let (db, router, root) = try fixture()
        let source = await db.artifactsRootURL(), destination = root.appendingPathComponent("moved")
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        try Data("source".utf8).write(to: source.appendingPathComponent("one"))
        try Data("different user file".utf8).write(to: destination.appendingPathComponent("one"))
        let token = await router.securityStore.registerURL(destination)
        func request() -> IPCRequestEnvelope {
            IPCRequestEnvelope(command: "storage.move", expectedRevision: 0, idempotencyKey: UUID().uuidString,
                jsonPayload: ["kind": .string("cache"), "destinationToken": .string(token)])
        }
        let lease = try await db.acquireStorageLease()
        let busy = await router.dispatch(request())
        XCTAssertFalse(busy.ok)
        lease.closeOnce()
        let conflict = await router.dispatch(request())
        XCTAssertFalse(conflict.ok)
        let unchangedRoot = await db.artifactsRootURL()
        XCTAssertEqual(unchangedRoot.path, source.path)
        let settings = try await db.applicationSettings()
        XCTAssertEqual(settings.revision, 0)
        XCTAssertEqual(try Data(contentsOf: destination.appendingPathComponent("one")), Data("different user file".utf8))
    }

    func testR02RequiredPluginCancellationScopesThroughSnapshotsAndReplays() async throws {
        let (db, router, _) = try fixture()
        try await create(router)
        try await create(router, id: "B")
        for pid in ["A", "B"] {
            try await db.execute("INSERT INTO snapshots VALUES(?,?,0,'{}')", params: [.text("snapshot-\(pid)"), .text(pid)])
            for state in ["queued", "paused", "failed"] {
                try await db.execute("INSERT INTO jobs VALUES(?,?,NULL,?,0,'{}')", params: [.text("\(pid)-\(state)"), .text("snapshot-\(pid)"), .text(state)])
            }
        }
        let plugins = PluginCoordinator(db: db, bridge: AudioEngineBridge(db: db))
        await plugins.registerHandlers(on: router)
        let request = IPCRequestEnvelope(command: "plugin.resolveRequired", projectId: "A", expectedRevision: 0, idempotencyKey: UUID().uuidString,
            jsonPayload: ["resolutionId": .string("resolution"), "choice": .string("cancel")])
        let first = await router.dispatch(request)
        XCTAssertTrue(first.ok, "\(String(describing: first.error))")
        for state in ["queued", "paused", "failed"] {
            let own = try await db.renderJob("A-\(state)"), other = try await db.renderJob("B-\(state)")
            XCTAssertEqual(own.state, state == "failed" ? "failed" : "cancelled")
            XCTAssertEqual(other.state, state)
        }
        let before = try await db.query("SELECT count(*) FROM job_events")
        let replay = await router.dispatch(request)
        XCTAssertEqual(replay.result, first.result)
        let after = try await db.query("SELECT count(*) FROM job_events")
        XCTAssertEqual(after, before)
    }

    func testR01FallbackCreatesNewStereoAttemptWithoutMutatingIntentOrParentSnapshot() async throws {
        let (db, router, root) = try fixture()
        try await create(router, type: "full_song")
        let revision = try await importTrack(db, router, root: root)
        let original = try await db.enqueueRender(IPCRequestEnvelope(command: "processing.start", projectId: "A", expectedRevision: revision, jsonPayload: [:]), intentJSON: nil)
        let parentID = try XCTUnwrap(original.result?["jobId"])
        _ = try await db.transitionRenderJob(parentID, to: "preflight")
        _ = try await db.transitionRenderJob(parentID, to: "waitingForModel")
        let request = IPCRequestEnvelope(command: "processing.fallback", projectId: "A", expectedRevision: revision, idempotencyKey: UUID().uuidString,
            jsonPayload: ["jobId": .string(parentID)])
        let fallback = try await db.enqueueStereoFallback(request)
        let childID = try XCTUnwrap(fallback.result?["jobId"])
        XCTAssertNotEqual(childID, parentID)
        XCTAssertNotEqual(fallback.result?["snapshotHash"], original.result?["snapshotHash"])
        let child = try await db.renderJob(childID), parent = try await db.renderJob(parentID)
        XCTAssertEqual(child.document["spec"]?["task"], .string("master_only"))
        XCTAssertEqual(child.document["spec"]?["parentJobId"], .string(parentID))
        XCTAssertEqual(parent.snapshotHash, original.result?["snapshotHash"])
        XCTAssertEqual(parent.state, "cancelled")
        let intent = try await db.projectIntent(projectID: "A")
        XCTAssertEqual(intent.revision, revision)
        XCTAssertEqual(intent.intent["task"], .string("mix_master"))
        let replay = try await db.enqueueStereoFallback(request)
        XCTAssertEqual(replay.result, fallback.result)
    }

    func testR21FailedAndCancelledCheckpointsCreateNewAttemptWhilePausedResumesInPlace() async throws {
        let (db, router, root) = try fixture()
        try await create(router)
        let revision = try await importTrack(db, router, root: root)
        let coordinator = try ProcessingExportCoordinator(db: db, bridge: AudioEngineBridge(db: db))
        for state in ["paused", "failed", "cancelled"] {
            let admitted = try await db.enqueueRender(IPCRequestEnvelope(command: "processing.start", projectId: "A", expectedRevision: revision, jsonPayload: [:]), intentJSON: nil)
            let id = try XCTUnwrap(admitted.result?["jobId"])
            try await db.execute("UPDATE jobs SET state=? WHERE id=?", params: [.text(state), .text(id)])
            let request = IPCRequestEnvelope(command: "processing.restoreCheckpoint", projectId: "A", idempotencyKey: UUID().uuidString, jsonPayload: ["jobId": .string(id)])
            let restored = try await coordinator.controlRender(request)
            XCTAssertTrue(restored.ok)
            let nextID = try XCTUnwrap(restored.result?["jobId"])
            XCTAssertEqual(nextID == id, state == "paused")
            let old = try await db.renderJob(id), next = try await db.renderJob(nextID)
            XCTAssertEqual(old.state, state)
            XCTAssertEqual(next.snapshotHash, old.snapshotHash)
            if state != "paused" { XCTAssertEqual(restored.result?["parentJobId"], id) }
        }
    }
}

extension AntigravityRemediationTests {
    func testR22PreviewLeaseProtectsPlaybackAndCleanupRetainsUnknownFolders() async throws {
        let (db, router, root) = try fixture()
        try await create(router)
        let directory = await db.artifactsRootURL().appendingPathComponent("previews/\(UUID().uuidString)")
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
        let file = directory.appendingPathComponent("b.wav"), data = Data("verified-preview".utf8)
        try data.write(to:file)
        let lease = try DatabaseStore.acquirePreviewLease(directory:directory)
        try await db.registerManagedPreview(directory:directory,projectID:"A",snapshotHash:String(repeating:"a",count:64),files:["b.wav":CanonicalJSON.sha256Hex(data:data)])
        let unknown = directory.deletingLastPathComponent().appendingPathComponent("legacy-do-not-delete")
        try FileManager.default.createDirectory(at:unknown,withIntermediateDirectories:true)
        try Data("user-file".utf8).write(to:unknown.appendingPathComponent("source.wav"))
        let held = try await db.clearManagedCache()
        XCTAssertEqual(held.freedBytes,0)
        XCTAssertTrue(FileManager.default.fileExists(atPath:file.path))
        lease.closeOnce()
        let unlocked = try DatabaseStore.acquirePreviewLease(directory:directory,exclusive:true);unlocked.closeOnce()
        let cleared = try await db.clearManagedCache()
        XCTAssertEqual(cleared.removedEntries,1);XCTAssertEqual(cleared.freedBytes,Int64(data.count))
        XCTAssertFalse(FileManager.default.fileExists(atPath:directory.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath:unknown.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath:root.path))
    }

    func testR22PreviewLinkedAsSourceCannotBeEvicted() async throws {
        let (db, router, _) = try fixture(); try await create(router)
        let directory = await db.artifactsRootURL().appendingPathComponent("previews/\(UUID().uuidString)")
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
        let source = directory.appendingPathComponent("b.wav"), data = Data("source".utf8), hash = CanonicalJSON.sha256Hex(data:data)
        try data.write(to:source)
        let lease = try DatabaseStore.acquirePreviewLease(directory:directory);lease.closeOnce()
        try await db.registerManagedPreview(directory:directory,projectID:"A",snapshotHash:String(repeating:"a",count:64),files:["b.wav":hash])
        try await db.execute("INSERT INTO assets VALUES('source','A',?,?,?)",params:[.text(hash),.text(source.path),.text(try CanonicalJSON.serialize(["path":source.path]))])
        let result = try await db.evictManagedCache(maxBytes:0,maxAgeDays:0)
        XCTAssertEqual(result.freedBytes,0);XCTAssertEqual(try Data(contentsOf:source),data)
    }

    private func exportFixture() async throws -> (DatabaseStore,IPCCommandRouter,URL,IPCRequestEnvelope) {
        let (db, router, root) = try fixture();try await create(router)
        let hash = String(repeating:"a",count:64)
        try await db.execute("INSERT INTO snapshots VALUES(?,'A',0,'{}')",params:[.text(hash)])
        try await db.execute("INSERT INTO render_versions VALUES('version','A',?,NULL,'{}')",params:[.text(hash)])
        let request = IPCRequestEnvelope(command:"export.start",projectId:"A",idempotencyKey:"attempt",jsonPayload:["versionId":.string("version"),"exportId":.string("export"),"spec":.object([:])])
        return (db,router,root,request)
    }

    private func preparedExport(_ root: URL) throws -> ExportPublication {
        var publication = try ExportPublication(destination:root.appendingPathComponent("final.wav"),database:root.appendingPathComponent("studio.sqlite"),projectID:"A",versionID:"version",id:"export")
        try BackendTestFixtures.writeProgram(to:publication.stage,seconds:0.1,seed:42)
        let data = try Data(contentsOf:publication.stage)
        _ = try publication.prepare(.object(["path":.string(publication.stage.path),"verified":.bool(true),"format":.string("WAV"),"sampleRate":.integer(48000),"channels":.integer(1),"frames":.integer(4800),"bytes":.integer(Int64(data.count)),"sha256":.string(CanonicalJSON.sha256Hex(data:data)),"postEncodeTPDBTP":.number(-6)]),format:"wav",rate:48000,channels:1)
        return publication
    }

    func testR24CancelBeforePublicationWinsAndIsDurable() async throws {
        let (db, router, root, request) = try await exportFixture()
        let admitted = try await db.admitExport(request,id:"export",versionID:"version",spec:.object([:]))
        XCTAssertNil(admitted)
        for phase in ["rendering","encoding","verifying"] { try await db.advanceExport("export",to:phase) }
        let second = try DatabaseStore(dbURL:root.appendingPathComponent("studio.sqlite"))
        let cancel = IPCRequestEnvelope(command:"export.cancel",projectId:"A",idempotencyKey:"cancel",jsonPayload:["exportId":.string("export")])
        let response = try await second.cancelExportAttempt(cancel,id:"export")
        XCTAssertEqual(response.result?["cancelled"],"true")
        let pub = try preparedExport(root), protection = try await db.exportProtection(security:router.securityStore)
        let result = await db.publishExportAttempt(request,id:"export",publications:[pub],protection:protection,metadata:.object(["exportId":.string("export"),"state":.string("completed")]))
        XCTAssertNotNil(result.error);XCTAssertFalse(FileManager.default.fileExists(atPath:pub.destination.path))
        try await db.finishExportFiles(result.publications[0],protection:protection,committed:false)
        let terminal = try await db.finishExportAttempt(request,id:"export",error:"unexpected")
        XCTAssertEqual(terminal.error?.code,"EXPORT_CANCELLED")
        let replay = try await db.admitExport(request,id:"new-id",versionID:"version",spec:.object([:]))
        XCTAssertEqual(replay?.error?.code,"EXPORT_CANCELLED")
    }

    func testR24AtomicPublicationCommitsTerminalBeforeLateCancel() async throws {
        let (db,router,root,request) = try await exportFixture()
        _ = try await db.admitExport(request,id:"export",versionID:"version",spec:.object([:]))
        for phase in ["rendering","encoding","verifying"] { try await db.advanceExport("export",to:phase) }
        let publication = try preparedExport(root), protection = try await db.exportProtection(security:router.securityStore)
        let result = await db.publishExportAttempt(request,id:"export",publications:[publication],protection:protection,metadata:.object(["exportId":.string("export"),"state":.string("completed")]))
        XCTAssertNil(result.error);XCTAssertTrue(result.response?.ok == true)
        XCTAssertTrue(FileManager.default.fileExists(atPath:publication.destination.path))
        let response = try await db.cancelExportAttempt(IPCRequestEnvelope(command:"export.cancel",projectId:"A",idempotencyKey:"late",jsonPayload:["exportId":.string("export")]),id:"export")
        XCTAssertEqual(response.result?["state"],"completed");XCTAssertEqual(response.result?["cancelled"],"false")
        try await db.finishExportFiles(result.publications[0],protection:protection,committed:true)
        let replay = try await db.admitExport(request,id:"ignored",versionID:"version",spec:.object([:]))
        XCTAssertEqual(replay?.result,result.response?.result)
    }

    func testR24RecoveryDoesNotReencodeOrDeleteJournalPaths() async throws {
        let (db,_,root,request) = try await exportFixture()
        _ = try await db.admitExport(request,id:"export",versionID:"version",spec:.object([:]))
        try await db.advanceExport("export",to:"rendering")
        let owned = try await db.exportOperationLease(request)
        try await db.recoverInterruptedExports()
        let running = try await db.exportDocument("export")
        XCTAssertEqual(running["state"],.string("rendering"))
        owned.closeOnce()
        let unrelated = root.appendingPathComponent("unrelated.wav");try Data("keep".utf8).write(to:unrelated)
        try await db.recoverInterruptedExports()
        let failed = try await db.exportDocument("export")
        XCTAssertEqual(failed["state"],.string("failed"));XCTAssertEqual(failed["error"],.string("export.interrupted"))
        XCTAssertEqual(try Data(contentsOf:unrelated),Data("keep".utf8))
    }

    func testR12CanonicalStateIdentityReusesLegacyArtifactWithoutRewritingIt() async throws {
        let (db,_,_) = try fixture(), hash = String(repeating:"a",count:64)
        let fresh = try await db.pluginStateArtifactIdentity(hash:hash,bytes:0)
        XCTAssertEqual(fresh,"plugin-state-"+hash)
        try await db.execute("INSERT INTO artifacts VALUES('legacy',?,?,'plugin_state',0,'ready')",params:[.text(hash),.text("plugin-states/\(hash).bin")])
        let identity = try await db.pluginStateArtifactIdentity(hash:hash,bytes:0)
        XCTAssertEqual(identity,"legacy")
        let rows = try await db.query("SELECT id FROM artifacts")
        XCTAssertEqual(rows,[[.text("legacy")]])
    }

    func testR33NestedRegionValidationRejectsMalformedValues() throws {
        let registry = try JSONValue.decode(Data(contentsOf:RegistryLoader.locateRepoRoot().appendingPathComponent("registries/dsp_parameters.json")))
        let pitch = try XCTUnwrap(registry["effects"]?.array?.first { $0["id"] == .string("pitch") })
        let definition = try XCTUnwrap(pitch["parameters"]?.array?.first { $0["id"] == .string("pitch.region") })
        let invalid: [JSONValue] = [.string("selected"),.object(["startFrame":.integer(2),"endFrame":.integer(1)]),.object(["startFrame":.bool(true),"endFrame":.integer(4)]),.object(["startFrame":.integer(1),"endFrame":.integer(4),"extra":.integer(0)])]
        for value in invalid {
            XCTAssertThrowsError(try NativeParameterSchema.validate(value,definition:definition))
        }
        XCTAssertNoThrow(try NativeParameterSchema.validate(.null,definition:definition))
        XCTAssertNoThrow(try NativeParameterSchema.validate(.object(["startFrame":.integer(1),"endFrame":.integer(4)]),definition:definition))
    }
}

extension AntigravityRemediationTests {
    func testR25CompositeCursorDoesNotDropEqualQueueOrders() async throws {
        let (db,router,_) = try fixture()
        try await db.execute("INSERT INTO plugin_catalog VALUES('plugin','native','VST3','qa','{}')")
        try await db.execute("INSERT INTO plugin_installations VALUES('install','plugin','locator',?,'present','manual','manual_only','completed',0,0,'{}')",params:[.text(String(repeating:"a",count:64))])
        for id in ["d","b","e","a","c"] {
            try await db.execute("INSERT INTO plugin_scan_jobs(job_id,batch_id,installation_id,fingerprint,state,queue_order,revision,seq,document) VALUES(?,NULL,'install',?,'succeeded',0,0,0,'{}')",params:[.text(id),.text(String(repeating:"a",count:64))])
        }
        let coordinator = PluginCoordinator(db:db,bridge:AudioEngineBridge(db:db));await coordinator.registerHandlers(on:router)
        var cursor: String?, ids: [String] = []
        repeat {
            let response = await router.dispatch(IPCRequestEnvelope(command:"plugin.jobs",jsonPayload:["cursor":cursor.map(JSONValue.string) ?? .null,"limit":.integer(2)]))
            XCTAssertTrue(response.ok,response.error?.messageKey ?? "")
            let rows = try JSONValue.decode(Data(XCTUnwrap(response.result?["jobsJson"]).utf8)).array ?? []
            ids += rows.compactMap { $0["jobId"]?.string };cursor=response.result?["nextCursor"]
        } while cursor != nil
        XCTAssertEqual(ids,["a","b","c","d","e"])
        let legacy = await router.dispatch(IPCRequestEnvelope(command:"plugin.jobs",jsonPayload:["cursor":.string("0"),"limit":.integer(2)]))
        XCTAssertFalse(legacy.ok)
    }

    func testR26QueueEditPreservesFrozenSourcesAndDoesNotWriteProjectOrSettings() async throws {
        let (db,router,root) = try fixture();try await create(router)
        let revision = try await importTrack(db,router,root:root)
        let intent = try await db.projectIntent(projectID:"A").intent
        let queued = try await db.enqueueRender(IPCRequestEnvelope(command:"processing.start",projectId:"A",expectedRevision:revision),intentJSON:CanonicalJSON.serialize(intent.foundation))
        let id = try XCTUnwrap(queued.result?["jobId"]), old = try await db.renderJob(id)
        let immutable = try await db.query("SELECT document FROM snapshots WHERE hash=?",params:[.text(old.snapshotHash)])
        try await db.execute("UPDATE projects SET revision=revision+1,document=json_set(document,'$.intent.goals.bass',90) WHERE id='A'")
        let projectBefore = try await db.query("SELECT revision,document FROM projects WHERE id='A'")
        var changed = intent.object!;changed["mode"] = .string("fast")
        let response = try await db.updateRenderQueue(IPCRequestEnvelope(command:"queue.edit",projectId:"A",idempotencyKey:"edit-frozen",jsonPayload:["jobId":.string(id),"intent":.object(changed),"outputRequirements":.object(["enabled":.bool(false)])]))
        XCTAssertTrue(response.ok)
        let updated = try await db.renderJob(id), projectAfter = try await db.query("SELECT revision,document FROM projects WHERE id='A'")
        XCTAssertEqual(projectAfter,projectBefore);XCTAssertNotEqual(updated.snapshotHash,old.snapshotHash)
        XCTAssertEqual(updated.document["sources"],old.document["sources"])
        XCTAssertEqual(updated.document["spec"]?["intent"]?["goals"],old.document["spec"]?["intent"]?["goals"])
        let oldAfter = try await db.query("SELECT document FROM snapshots WHERE hash=?",params:[.text(old.snapshotHash)])
        XCTAssertEqual(oldAfter,immutable)
        var invalid = changed; invalid["referenceId"] = .string("foreign-reference")
        do {
            _ = try await db.updateRenderQueue(IPCRequestEnvelope(command:"queue.edit",projectId:"A",idempotencyKey:"invalid-reference",jsonPayload:["jobId":.string(id),"intent":.object(invalid)]))
            XCTFail("A queue edit must not create a dangling reference")
        } catch { }
        let retained = try await db.renderJob(id)
        XCTAssertEqual(retained.snapshotHash,updated.snapshotHash)
    }
}

extension AntigravityRemediationTests {
    func testR26CanonicalPresetImportDropsPermissionsAndForeignOwnership() async throws {
        let (db,router,_) = try fixture();try await create(router)
        let saved = try await db.performPresetCommand(IPCRequestEnvelope(command:"preset.save",projectId:"A",expectedRevision:0,idempotencyKey:"save",jsonPayload:["name":.string("source")]))
        var imported = try JSONValue.decode(Data(XCTUnwrap(saved.result?["presetJson"]).utf8)).object!
        var intent = imported["intent"]!.object!
        intent["referenceId"] = .string("foreign-reference")
        intent["permissions"] = .array([.object(["trackId":.string("foreign"),"kind":.string("pitch"),"region":.object(["startFrame":.integer(0),"endFrame":.integer(100)]),"sourceHash":.string(String(repeating:"a",count:64)),"allowed":.bool(true)])])
        imported["intent"] = .object(intent)
        imported["policies"] = .object(["sourcePath":.string("/foreign/private"),"consent":.bool(true)])
        imported["roleParams"] = .object(["sourceProjectId":.string("foreign"),"sourcePath":.string("/foreign/private"),"targets":.array([])])
        let clean = try await db.sanitizeImportedPreset(.object(imported))
        XCTAssertEqual(clean["intent"]?["permissions"],.array([]));XCTAssertEqual(clean["intent"]?["referenceId"],.null)
        XCTAssertEqual(clean["policies"],.object([:]));XCTAssertEqual(clean["roleParams"]?["sourceProjectId"],.null)
        XCTAssertNil(clean["roleParams"]?["sourcePath"])
        let count = try await db.query("SELECT count(*) FROM presets")
        XCTAssertEqual(count,[[.int(1)]],"Sanitizing an import must not mutate saved presets or projects")
    }

    func testR33OutOfTrackRegionIsRejectedBeforeCreatingEffect() async throws {
        let (db,router,root) = try fixture();try await create(router)
        let revision = try await importTrack(db,router,root:root)
        let rows = try await db.query("SELECT id FROM tracks WHERE project_id='A'")
        guard case .text(let track) = rows.first?.first else { return XCTFail("Missing track") }
        let response = await router.dispatch(IPCRequestEnvelope(command:"effect.setParams",projectId:"A",expectedRevision:revision,idempotencyKey:"invalid-region",jsonPayload:["effectId":.string(track + "::pitch"),"params":.object(["pitch.region":.object(["startFrame":.integer(0),"endFrame":.integer(999999)])])]))
        XCTAssertFalse(response.ok)
        let effects = try await db.query("SELECT id FROM effects WHERE project_id='A'")
        XCTAssertTrue(effects.isEmpty)
        let unchanged = try await db.projectIntent(projectID:"A")
        XCTAssertEqual(unchanged.revision,revision)
    }

    func testR35BundleIdentityDetectsSameLengthEditWithRestoredMtime() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("bundle-identity-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:root) }
        let file = root.appendingPathComponent("plugin.bin")
        try Data("AAAA".utf8).write(to:file)
        let original = try PluginBundleFingerprint.measure(root)
        let date = try FileManager.default.attributesOfItem(atPath:file.path)[.modificationDate] as! Date
        try Data("BBBB".utf8).write(to:file)
        try FileManager.default.setAttributes([.modificationDate:date],ofItemAtPath:file.path)
        XCTAssertFalse(try original.isCurrent(root))
        XCTAssertNotEqual(try PluginBundleFingerprint.measure(root).hash,original.hash)
    }
}

extension AntigravityRemediationTests {
    func testR26AutoExportBindsTheActualVersionRunsOnceAndPreservesFailedOutputHistory() async throws {
        let (db,router,root,_) = try await exportFixture()
        let destination = root.appendingPathComponent("automatic.wav")
        let token = await router.securityStore.registerExportDestination(destination)
        let spec: JSONValue = .object(["outputTypes":.array([.string("master")]),"format":.string("wav"),"rate":.integer(48000),"channels":.integer(2),"bitDepth":.integer(24),"destinationToken":.string(token),"filename":.string("automatic.wav"),"collisionPolicy":.string("ask")])
        let metadata: JSONValue = .object(["spec":.object(["projectId":.string("A")]),"versionId":.string("version"),"publication":.string("committed"),"outputRequirements":.object(["enabled":.bool(true),"spec":spec])])
        try await db.execute("INSERT INTO jobs VALUES('job',?,NULL,'completed',0,?)",params:[.text(String(repeating:"a",count:64)),.text(try CanonicalJSON.serialize(metadata.foundation))])
        let coordinator = try ProcessingExportCoordinator(db:db,bridge:AudioEngineBridge(db:db))
        await coordinator.registerHandlers(on:router)
        let job = try await db.renderJob("job")
        let before = try await db.query("SELECT document FROM render_versions WHERE id='version'")
        // This version intentionally has no verified QC/output. Automatic export must fail closed.
        await coordinator.performQueuedAutoExport(job:job,versionID:"version")
        await coordinator.performQueuedAutoExport(job:job,versionID:"version")
        let attempts = try await db.query("SELECT version_id,json_extract(document,'$.state') FROM exports")
        XCTAssertEqual(attempts,[[.text("version"),.text("failed")]])
        let after = try await db.renderJob("job"), version = try await db.query("SELECT document FROM render_versions WHERE id='version'")
        XCTAssertEqual(after.state,"completed");XCTAssertEqual(after.document["outputExport"]?["state"],.string("failed"))
        XCTAssertEqual(version,before);XCTAssertFalse(FileManager.default.fileExists(atPath:destination.path))
        try await coordinator.shutdown()
    }
}

extension AntigravityRemediationTests {
    func testR24RetryKeepsSessionOwnershipAndParentHistory() async throws {
        let (db,router,root,_) = try await exportFixture()
        let token = await router.securityStore.registerExportDestination(root.appendingPathComponent("retry.wav"))
        let spec: JSONValue = .object(["versionId":.string("version"),"outputTypes":.array([.string("master")]),"format":.string("wav"),"rate":.integer(48000),"channels":.integer(2),"bitDepth":.integer(24),"destinationToken":.string(token),"filename":.string("retry.wav"),"collisionPolicy":.string("ask")])
        let parent = IPCRequestEnvelope(sessionId:"custom-session",command:"export.start",projectId:"A",idempotencyKey:"parent",jsonPayload:["versionId":.string("version"),"spec":spec])
        _ = try await db.admitExport(parent,id:"parent-export",versionID:"version",spec:spec)
        _ = try await db.finishExportAttempt(parent,id:"parent-export",error:"export.failed")
        let coordinator = try ProcessingExportCoordinator(db:db,bridge:AudioEngineBridge(db:db));await coordinator.registerHandlers(on:router)
        let response = await router.dispatch(IPCRequestEnvelope(sessionId:"custom-session",command:"export.retry",projectId:"A",idempotencyKey:"retry",jsonPayload:["exportId":.string("parent-export")]))
        XCTAssertFalse(response.ok,"The seeded version has no verified output; retry must fail closed")
        let child = try await db.query("SELECT json_extract(document,'$._operation.session'),json_extract(document,'$.parentExportId') FROM exports WHERE id<>'parent-export'")
        XCTAssertEqual(child,[[.text("custom-session"),.text("parent-export")]])
        try await coordinator.shutdown()
    }
}

extension AntigravityRemediationTests {
    func testFollowupRecoveryMaterializesClaimAndDoesNotRepeatTerminalCancellation() async throws {
        let (db, _, _, _) = try await exportFixture()
        let doc: JSONValue = .object(["spec":.object(["projectId":.string("A")]), "versionId":.string("version"),
            "outputRequirements":.object(["enabled":.bool(true),"spec":.object([:])])])
        try await db.execute("INSERT INTO jobs VALUES('interrupted-auto',?,NULL,'completed',0,?)", params:[.text(String(repeating:"a",count:64)),.text(try CanonicalJSON.serialize(doc.foundation))])
        _ = try await db.claimQueuedAutoExport(jobID:"interrupted-auto",versionID:"version")
        try await db.recoverInterruptedExports()
        let attempt = try await db.exportDocument("auto-interrupted-auto")
        XCTAssertEqual(attempt["state"],.string("failed"))
        XCTAssertEqual(attempt["error"],.string("export.interrupted"))
        let job = try await db.renderJob("interrupted-auto")
        XCTAssertEqual(job.state,"completed")
        XCTAssertEqual(job.document["outputExport"]?["state"],.string("failed"))
        let request = IPCRequestEnvelope(command:"export.start",projectId:"A",idempotencyKey:"terminal-cancel",jsonPayload:["versionId":.string("version"),"spec":.object([:])])
        _ = try await db.admitExport(request,id:"cancelled-once",versionID:"version",spec:.object([:]))
        _ = try await db.cancelExportAttempt(IPCRequestEnvelope(command:"export.cancel",projectId:"A",idempotencyKey:"cancel-it"),id:"cancelled-once")
        _ = try await db.finishExportAttempt(request,id:"cancelled-once",error:"export.cancelled")
        let before = try await db.query("SELECT * FROM request_dedup ORDER BY rowid")
        try await db.recoverInterruptedExports()
        let after = try await db.query("SELECT * FROM request_dedup ORDER BY rowid")
        XCTAssertEqual(before,after)
    }
    func testFollowupQueueCASRejectsStaleReviewWithoutCreatingJobs() async throws {
        let (db,router,root) = try fixture();try await create(router)
        let revision = try await importTrack(db,router,root:root)
        let before = try await db.projectIntent(projectID:"A")
        do {
            _ = try await db.updateRenderQueue(IPCRequestEnvelope(command:"queue.add",projectId:"A",expectedRevision:revision-1,idempotencyKey:"stale-add",jsonPayload:["projectIds":.array([.string("A")]),"intent":before.intent]))
            XCTFail("Stale queue review was accepted")
        } catch { }
        let jobs = try await db.query("SELECT id FROM jobs")
        XCTAssertTrue(jobs.isEmpty)
        let after = try await db.projectIntent(projectID:"A")
        XCTAssertEqual(before.revision,after.revision)
    }
}

extension AntigravityRemediationTests {
    func testFollowupRegionUsesSQLRateAndOffsetWithoutDocumentSampleRate() async throws {
        let (db,router,root) = try fixture();try await create(router)
        let revision = try await importTrack(db,router,root:root)
        try await db.execute("UPDATE projects SET sample_rate=96000,document=json_remove(document,'$.sampleRate') WHERE id='A'")
        let rows = try await db.query("SELECT id FROM tracks WHERE project_id='A'")
        guard case .text(let track) = rows.first?.first else { return XCTFail("Missing track") }
        try await db.execute("UPDATE tracks SET document=json_set(json_remove(document,'$.offsetFrames'),'$.offsetMs',1000) WHERE id=?",params:[.text(track)])
        let result = await router.dispatch(IPCRequestEnvelope(command:"effect.setParams",projectId:"A",expectedRevision:revision,idempotencyKey:"96k-region",jsonPayload:["effectId":.string(track + "::pitch"),"params":.object(["pitch.region":.object(["startFrame":.integer(96000),"endFrame":.integer(110000)])])]))
        XCTAssertTrue(result.ok,"\(String(describing:result.error))")
        let next = try XCTUnwrap(result.result?["revision"].flatMap(Int.init))
        let invalid = await router.dispatch(IPCRequestEnvelope(command:"effect.setParams",projectId:"A",expectedRevision:next,idempotencyKey:"96k-region-invalid",jsonPayload:["effectId":.string(track + "::pitch"),"params":.object(["pitch.region":.object(["startFrame":.integer(0),"endFrame":.integer(1000)])])]))
        XCTAssertFalse(invalid.ok)
        let after = try await db.projectIntent(projectID:"A")
        XCTAssertEqual(after.revision,next)
    }
    func testFollowupPresetImportDropsLegacyAliasesForForeignEffects() async throws {
        let (db,router,_) = try fixture();try await create(router)
        let saved = try await db.performPresetCommand(IPCRequestEnvelope(command:"preset.save",projectId:"A",expectedRevision:0,idempotencyKey:"preset-alias-source",jsonPayload:["name":.string("source")]))
        var imported = try JSONValue.decode(Data(XCTUnwrap(saved.result?["presetJson"]).utf8)).object!
        imported["roleParams"] = .object(["targets":.array([.object(["kind":.string("track"),"role":.string("other"),"name":.string("Foreign"),"effects":.array([.object(["effectId":.string("reference"),"params":.object([:])]),.object(["effectId":.string("external_plugin"),"params":.object([:])]),.object(["effectId":.string("dynamic_eq"),"params":.object(["dynamic_eq.source":.string("foreign-track")])])])])])])
        let clean = try await db.sanitizeImportedPreset(.object(imported))
        let effects = try XCTUnwrap(clean["roleParams"]?["targets"]?.array?.first?["effects"]?.array)
        XCTAssertEqual(effects.count,1)
        XCTAssertEqual(effects.first?["type"],.string("dynamic_eq"))
        XCTAssertNotEqual(effects.first?["params"]?["dynamic_eq.source"],.string("foreign-track"))
        let response = await router.dispatch(IPCRequestEnvelope(command:"preset.save",idempotencyKey:"preset-import-ui-envelope",jsonPayload:["name":.string("Imported"),"intent":clean["intent"] ?? .null,"importedPreset":clean]))
        XCTAssertTrue(response.ok,"\(String(describing:response.error))")
    }
}

extension AntigravityRemediationTests {
    func testFollowupTerminalCancellationsDoNotStarveRecoveryLimit() async throws {
        let (db,_,_,request) = try await exportFixture()
        try await db.execute("""
            WITH RECURSIVE n(x) AS (VALUES(1) UNION ALL SELECT x+1 FROM n WHERE x<1001)
            INSERT INTO exports(id,version_id,document)
            SELECT 'cancelled-'||x,'version',json_object('state','cancelled','_operation',
                json_object('session','bulk','key','key-'||x,'hash','terminal-hash')) FROM n
            """)
        try await db.execute("""
            WITH RECURSIVE n(x) AS (VALUES(1) UNION ALL SELECT x+1 FROM n WHERE x<1001)
            INSERT INTO request_dedup(session_id,idempotency_key,request_hash,response)
            SELECT 'bulk','key-'||x,'terminal-hash','{}' FROM n
            """)
        _ = try await db.admitExport(request,id:"interrupted-after-1001",versionID:"version",spec:.object([:]))
        try await db.recoverInterruptedExports()
        let interrupted = try await db.exportDocument("interrupted-after-1001")
        XCTAssertEqual(interrupted["state"],.string("failed"))
        XCTAssertEqual(interrupted["error"],.string("export.interrupted"))
        let cancelled = try await db.query("SELECT count(*) FROM exports WHERE json_extract(document,'$.state')='cancelled'")
        XCTAssertEqual(cancelled,[[.int(1001)]])
    }
}

extension AntigravityRemediationTests {
    func testLegacyUnfinishedJobsWaitForExplicitResumeAndKeepFrozenInputs() async throws {
        let (db,router,root)=try fixture()
        try await create(router)
        let revision=try await importTrack(db,router,root:root)
        for state in ["paused","failed"] {
          for legacyStamp in ["missing","revision2","revision3"] {
            let admitted=try await db.enqueueRender(IPCRequestEnvelope(command:"processing.start",projectId:"A",expectedRevision:revision,jsonPayload:[:]),intentJSON:nil)
            let id=try XCTUnwrap(admitted.result?["jobId"])
            try await db.execute("UPDATE jobs SET state=?,document=json_remove(document,'$.processingBackend') WHERE id=?",params:[.text(state),.text(id)])
            if legacyStamp != "missing" {
                var stamp=try RuntimeLocator.processingBackend(repoRoot:await db.repoRoot).object!
                stamp["dspRevision"] = .integer(legacyStamp == "revision2" ? 2 : 3)
                try await db.execute("UPDATE jobs SET document=json_set(document,'$.processingBackend',json(?)) WHERE id=?",params:[.text(try CanonicalJSON.serialize(JSONValue.object(stamp).foundation)),.text(id)])
            }
            let old=try await db.renderJob(id)
            _=try await db.reconcileRenderRecords()
            if state == "paused" {
                let held=try await db.renderJob(id);XCTAssertEqual(held.document["recoveryHold"],.bool(true));XCTAssertEqual(held.document["resumeRequested"],.bool(false))
                _=try await db.requestRenderResume(IPCRequestEnvelope(command:"processing.resume",projectId:"A",idempotencyKey:UUID().uuidString,jsonPayload:["jobId":.string(id)]))
                let next=try await db.renderJob(id)
                XCTAssertEqual(next.snapshotHash,old.snapshotHash);XCTAssertEqual(next.document["sources"],old.document["sources"])
                XCTAssertEqual(next.document["processingBackend"]?["dspRevision"],.integer(4));XCTAssertEqual(next.document["resumeRequested"],.bool(true))
            } else {
                let response=try await db.retryRender(IPCRequestEnvelope(command:"processing.retry",projectId:"A",idempotencyKey:UUID().uuidString,jsonPayload:["jobId":.string(id)]))
                let next=try await db.renderJob(try XCTUnwrap(response.result?["jobId"]))
                XCTAssertNotEqual(next.id,id);XCTAssertEqual(next.snapshotHash,old.snapshotHash);XCTAssertEqual(next.document["sources"],old.document["sources"])
                XCTAssertEqual(next.document["processingBackend"]?["dspRevision"],.integer(4));XCTAssertNil(next.document["result"])
            }
          }
        }
    }
}

extension AntigravityRemediationTests {
    func testR1BypassJobStateMatrixKeepsFrozenInputsAndRequiresExplicitAction() async throws {
        let (db, router, root) = try fixture()
        try await create(router)
        let revision = try await importTrack(db, router, root: root)
        let sourceHash = try CanonicalJSON.sha256Hex(fileAt: root.appendingPathComponent("source.wav"))
        let states = ["queued","paused","preflight","running","pausing","cancelling","failed","cancelled","partial","completed"]
        var records: [String: RenderJobRecord] = [:]
        for state in states {
            let admitted = try await db.enqueueRender(.init(command:"processing.start",projectId:"A",expectedRevision:revision,jsonPayload:[:]),intentJSON:nil)
            let id = try XCTUnwrap(admitted.result?["jobId"])
            try await db.execute("UPDATE jobs SET state=?,document=json_set(document,'$.processingBackend.dspRevision',3) WHERE id=?",params:[.text(state),.text(id)])
            records[state] = try await db.renderJob(id)
        }
        _ = try await db.reconcileRenderRecords()
        let claim = try await db.claimNextRenderJob()
        XCTAssertNil(claim)
        for state in states {
            let before = try XCTUnwrap(records[state]), after = try await db.renderJob(before.id)
            let expected = ["preflight":"failed","running":"failed","pausing":"paused","cancelling":"cancelled"][state] ?? state
            XCTAssertEqual(after.state, expected, state)
            XCTAssertEqual(after.snapshotHash, before.snapshotHash)
            XCTAssertEqual(after.document["sources"], before.document["sources"])
            XCTAssertEqual(after.document["processingBackend"]?["dspRevision"], .integer(3))
            if ["queued","paused","preflight","running","pausing","cancelling"].contains(state) {
                XCTAssertEqual(after.document["recoveryHold"], .bool(true))
                XCTAssertEqual(after.document["resumeRequested"], .bool(false))
            } else { XCTAssertEqual(after.document, before.document) }
            if ["preflight","running"].contains(state) { XCTAssertEqual(after.document["lastMessage"], .string("processing.interrupted")) }
            if state == "pausing" { XCTAssertEqual(after.document["lastMessage"], .string("processing.interruptedRestartPhase")) }
        }
        let queued = try XCTUnwrap(records["queued"])
        do {
            _ = try await db.requestRenderResume(.init(command:"processing.resume",projectId:"A",jsonPayload:["jobId":.string(queued.id)]))
            XCTFail("Queued jobs use queue.resume")
        } catch { XCTAssertTrue(error.localizedDescription.contains("processing.notPaused")) }
        let paused = try XCTUnwrap(records["paused"])
        _ = try await db.requestRenderResume(.init(command:"processing.resume",projectId:"A",idempotencyKey:UUID().uuidString,jsonPayload:["jobId":.string(paused.id)]))
        let resumed = try await db.renderJob(paused.id)
        XCTAssertEqual(resumed.document["processingBackend"]?["dspRevision"], .integer(4))
        XCTAssertEqual(resumed.snapshotHash, paused.snapshotHash)
        for state in ["preflight","running","cancelling","failed","cancelled","partial"] {
            let before = try XCTUnwrap(records[state])
            let request = IPCRequestEnvelope(command:"processing.retry",projectId:"A",idempotencyKey:UUID().uuidString,jsonPayload:["jobId":.string(before.id)])
            let response = try await db.retryRender(request), replay = try await db.retryRender(request)
            XCTAssertEqual(response.result, replay.result)
            let next = try await db.renderJob(try XCTUnwrap(response.result?["jobId"]))
            XCTAssertNotEqual(next.id, before.id)
            XCTAssertEqual(next.document["spec"]?["parentJobId"], .string(before.id))
            XCTAssertEqual(next.snapshotHash, before.snapshotHash)
            for key in ["sources","pluginSources","modelSources","outputRequirements"] { XCTAssertEqual(next.document[key],before.document[key]) }
            XCTAssertEqual(next.document["processingBackend"]?["dspRevision"], .integer(4))
            XCTAssertNil(next.document["result"]); XCTAssertNil(next.document["versionId"])
        }
        let completed = try XCTUnwrap(records["completed"])
        do {
            _ = try await db.retryRender(.init(command:"processing.retry",projectId:"A",jsonPayload:["jobId":.string(completed.id)]))
            XCTFail("Completed jobs are not retryable")
        } catch { XCTAssertTrue(error.localizedDescription.contains("processing.notRetryable")) }
        _ = try await db.updateRenderQueue(.init(command:"queue.resume",idempotencyKey:UUID().uuidString,jsonPayload:[:]))
        for state in ["queued","paused","pausing"] {
            let old = try XCTUnwrap(records[state]), current = try await db.renderJob(old.id)
            XCTAssertEqual(current.document["processingBackend"]?["dspRevision"], .integer(4))
            XCTAssertEqual(current.document["recoveryHold"], .bool(false))
            XCTAssertEqual(current.document["resumeRequested"], .bool(true))
            XCTAssertEqual(current.snapshotHash,old.snapshotHash)
        }
        for state in ["preflight","running","cancelling","failed","cancelled","partial"] {
            let old = try XCTUnwrap(records[state]), current = try await db.renderJob(old.id)
            XCTAssertEqual(current.document["processingBackend"]?["dspRevision"],.integer(3),state)
        }
        let finalCompleted = try await db.renderJob(completed.id)
        XCTAssertEqual(finalCompleted.document,completed.document)
        XCTAssertEqual(try CanonicalJSON.sha256Hex(fileAt:root.appendingPathComponent("source.wav")),sourceHash)
        let fk = try await db.query("PRAGMA foreign_key_check"); XCTAssertTrue(fk.isEmpty)
        print("R1_JOB_MATRIX_OK", states)
    }

    func testR1BypassFractionalRoundTripPreservesLinkedData() async throws {
        let (db, router, root) = try fixture()
        try await create(router)
        var revision = try await importTrack(db, router, root:root)
        let trackRows = try await db.query("SELECT id FROM tracks WHERE project_id='A'")
        guard case .text(let track) = trackRows[0][0] else { return XCTFail("Track missing") }
        let sourceHash = try CanonicalJSON.sha256Hex(fileAt:root.appendingPathComponent("source.wav"))
        for (kind,param) in [("noise_reduction","noise_reduction.strength"),("breath","breath.amount")] {
            let id = track+"::"+kind
            for (command,payload) in [
                ("effect.setParams",["effectId":JSONValue.string(id),"params":.object([param:.number(0.05),kind+".region":.null])]),
                ("effect.setMode",["effectId":JSONValue.string(id),"mode":.string("manual")])
            ] {
                let response = await router.dispatch(.init(command:command,projectId:"A",expectedRevision:revision,idempotencyKey:UUID().uuidString,jsonPayload:payload))
                XCTAssertTrue(response.ok,response.error?.messageKey ?? "")
                revision = Int(response.result?["revision"] ?? "") ?? revision
            }
        }
        let point: JSONValue = .object(["frame":.integer(480),"value":.number(0.05),"locked":.bool(true)])
        let edited = await router.dispatchAutomationFromNative(.init(command:"automation.edit",projectId:"A",expectedRevision:revision,idempotencyKey:UUID().uuidString,jsonPayload:["laneId":.string("r1-lane"),"operation":.string("add"),"point":point]),context:.init(projectID:"A",expectedRevision:revision,effectID:track+"::breath",targetParam:"breath.amount"))
        XCTAssertTrue(edited.ok,edited.error?.messageKey ?? "")
        revision = Int(edited.result?["revision"] ?? "") ?? revision
        for (kind,param) in [("noise_reduction","noise_reduction.strength"),("breath","breath.amount")] {
            let locked = await router.dispatch(.init(command:"effect.lock",projectId:"A",expectedRevision:revision,idempotencyKey:UUID().uuidString,jsonPayload:["effectId":.string(track+"::"+kind),"parameterPath":.string(param),"locked":.bool(true)]))
            XCTAssertTrue(locked.ok,locked.error?.messageKey ?? "")
            revision = Int(locked.result?["revision"] ?? "") ?? revision
        }
        let intent = try await db.projectIntent(projectID:"A")
        let saved = await router.dispatch(.init(command:"preset.save",projectId:"A",expectedRevision:revision,idempotencyKey:"r1-preset",jsonPayload:["name":.string("R1 fractional"),"intent":intent.intent]))
        XCTAssertTrue(saved.ok,saved.error?.messageKey ?? "")
        let presetID = try XCTUnwrap(saved.result?["id"])
        let snapshot = try ProjectSnapshot.build(archive:await db.projectArchive(projectID:"A"),intentJSON:nil)
        let before = try JSONValue.decode(Data(snapshot.json.utf8))
        let presetRows = try await db.query("SELECT document FROM presets WHERE id=?",params:[.text(presetID)])
        guard case .text(let presetRaw) = presetRows[0][0] else { return XCTFail("Preset missing") }
        XCTAssertTrue(presetRaw.contains("0.05"))
        let applied = await router.dispatch(.init(command:"preset.apply",projectId:"A",expectedRevision:revision,idempotencyKey:"r1-apply",jsonPayload:["presetId":.string(presetID)]))
        XCTAssertTrue(applied.ok,applied.error?.messageKey ?? "")
        let reopened = try DatabaseStore(dbURL:root.appendingPathComponent("studio.sqlite"))
        let restored = try ProjectSnapshot.build(archive:await reopened.projectArchive(projectID:"A"),intentJSON:nil)
        let after = try JSONValue.decode(Data(restored.json.utf8))
        for key in ["assets","tracks","automation"] { XCTAssertEqual(before[key],after[key],key) }
        for (kind,param) in [("noise_reduction","noise_reduction.strength"),("breath","breath.amount")] {
            let effect = try XCTUnwrap(after["effects"]?.array?.first { $0["id"] == .string(track+"::"+kind) })
            XCTAssertEqual(effect["params"]?[param],.number(0.05))
            XCTAssertEqual(effect["params"]?[kind+".region"],.null)
            XCTAssertTrue(effect["paramLocks"]?.array?.contains(.string(param)) == true)
        }
        XCTAssertEqual(try CanonicalJSON.sha256Hex(fileAt:root.appendingPathComponent("source.wav")),sourceHash)
        let fk = try await reopened.query("PRAGMA foreign_key_check"), integrity = try await reopened.query("PRAGMA integrity_check")
        XCTAssertTrue(fk.isEmpty); XCTAssertEqual(integrity,[[.text("ok")]])
        print("R1_FRACTIONAL_LINKS_OK",root.path)
    }

    func testR1BypassMismatchedWorkerResultCannotPublish() async throws {
        let (db,router,root) = try fixture()
        try await create(router)
        let revision = try await importTrack(db,router,root:root)
        let fakeRoot = root.appendingPathComponent("negative-worker"), package = fakeRoot.appendingPathComponent("AudioEngine")
        let binary = package.appendingPathComponent(".venv/bin/python")
        try FileManager.default.createDirectory(at:binary.deletingLastPathComponent(),withIntermediateDirectories:true)
        let real = try XCTUnwrap(RuntimeLocator.python(repoRoot:RegistryLoader.locateRepoRoot()))
        try FileManager.default.createSymbolicLink(at:binary,withDestinationURL:real.executable)
        try Data().write(to:package.appendingPathComponent("__init__.py"))
        let script = #"""
        import json,sys,struct,pathlib
        while True:
            header=sys.stdin.buffer.read(4)
            if not header: break
            message=json.loads(sys.stdin.buffer.read(struct.unpack('<I',header)[0]))
            response={'ok':True,'version':'6.0','seq':message['seq'],'launchToken':message['launchToken']}
            if message['op']=='processing.render':
                pathlib.Path('received.json').write_text(json.dumps(message['processingBackend']))
                if pathlib.Path('slow').exists():
                    import time
                    time.sleep(30)
                wrong=dict(message['processingBackend']);wrong['dspRevision']=3
                response.update(snapshotHash=message['snapshot']['snapshotHash'],processingBackend=wrong,outputs=[{}],qc={'overall':'PASS'})
            payload=json.dumps(response).encode();sys.stdout.buffer.write(struct.pack('<I',len(payload))+payload);sys.stdout.buffer.flush()
        """#
        try Data(script.utf8).write(to:package.appendingPathComponent("worker_main.py"))
        let coordinator = try ProcessingExportCoordinator(db:db,bridge:AudioEngineBridge(db:db,repoRoot:fakeRoot))
        await coordinator.registerHandlers(on:router)
        let admitted = await router.dispatch(.init(command:"processing.start",projectId:"A",expectedRevision:revision,idempotencyKey:"mismatch",jsonPayload:["intent":try BackendTestFixtures.renderIntent(profile:"balanced")]))
        XCTAssertTrue(admitted.ok,admitted.error?.messageKey ?? "")
        let id = try XCTUnwrap(admitted.result?["jobId"])
        let result = try await coordinator.waitForJob(id,projectID:"A",timeout:10)
        XCTAssertFalse(result.ok)
        let job = try await db.renderJob(id)
        XCTAssertEqual(job.state,"failed")
        XCTAssertEqual(job.document["lastMessage"],.string("processing.invalidWorkerResult"))
        let received = try JSONValue.decode(Data(contentsOf:fakeRoot.appendingPathComponent("received.json")))
        XCTAssertEqual(received["dspRevision"],.integer(4))
        for table in ["render_versions","artifacts","qc_reports"] {
            let rows = try await db.query("SELECT count(*) FROM \(table)"); XCTAssertEqual(rows,[[.int(0)]])
        }
        let oldMarker = try Data(contentsOf:fakeRoot.appendingPathComponent("received.json"))
        let legacy = try await db.enqueueRender(.init(command:"processing.start",projectId:"A",expectedRevision:revision,jsonPayload:[:]),intentJSON:nil)
        let legacyID = try XCTUnwrap(legacy.result?["jobId"])
        try await db.execute("UPDATE jobs SET document=json_set(document,'$.processingBackend.dspRevision',3) WHERE id=?",params:[.text(legacyID)])
        await coordinator.scheduleNextRender()
        _ = try await coordinator.waitForJob(legacyID,projectID:"A",timeout:10)
        let rejected = try await db.renderJob(legacyID)
        XCTAssertEqual(rejected.state,"failed")
        XCTAssertEqual(rejected.document["lastMessage"],.string("processing.backendReviewRequired"))
        XCTAssertEqual(try Data(contentsOf:fakeRoot.appendingPathComponent("received.json")),oldMarker)
        try FileManager.default.removeItem(at:fakeRoot.appendingPathComponent("received.json"))
        try Data().write(to:fakeRoot.appendingPathComponent("slow"))
        let active = try await db.enqueueRender(.init(command:"processing.start",projectId:"A",expectedRevision:revision,jsonPayload:[:]),intentJSON:nil)
        let activeID = try XCTUnwrap(active.result?["jobId"]), frozen = try await db.renderJob(activeID)
        await coordinator.scheduleNextRender()
        let deadline = Date().addingTimeInterval(5)
        while !FileManager.default.fileExists(atPath:fakeRoot.appendingPathComponent("received.json").path), Date() < deadline {
            try await Task.sleep(for:.milliseconds(10))
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath:fakeRoot.appendingPathComponent("received.json").path))
        try await coordinator.shutdown()
        let paused = try await db.renderJob(activeID)
        XCTAssertEqual(paused.state,"paused")
        XCTAssertEqual(paused.document["lastMessage"],.string("processing.pausedRestartPhase"))
        XCTAssertEqual(paused.snapshotHash,frozen.snapshotHash)
        XCTAssertEqual(paused.document["sources"],frozen.document["sources"])
        let restart = try ProcessingExportCoordinator(db:db,bridge:AudioEngineBridge(db:db,repoRoot:fakeRoot))
        await restart.registerHandlers(on:router)
        let held = try await db.renderJob(activeID)
        XCTAssertEqual(held.state,"paused");XCTAssertEqual(held.document["recoveryHold"],.bool(true))
        try await restart.shutdown()
        print("R1_RESULT_MISMATCH_REJECTED", id)
    }
}
