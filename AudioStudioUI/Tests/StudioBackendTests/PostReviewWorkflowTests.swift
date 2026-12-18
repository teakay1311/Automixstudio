import Foundation
import XCTest
import StudioFixtures
@testable import StudioBackend
@testable import StudioScreens

@MainActor
final class PostReviewWorkflowTests: XCTestCase {
    func fixture() async throws -> (DatabaseStore, IPCCommandRouter, URL, String, Int) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("automix-post-review-\(UUID().uuidString)")
        let db = try DatabaseStore(dbURL: root.appendingPathComponent("studio.sqlite"))
        let router = try IPCCommandRouter(db: db, backupDirectory: root.appendingPathComponent("backups"))
        let bridge = AudioEngineBridge(db: db)
        await bridge.registerHandlers(on: router)
        for id in ["A", "B"] {
            let response = await router.dispatch(IPCRequestEnvelope(command: "project.create", projectId: id, idempotencyKey: UUID().uuidString,
                jsonPayload: ["name": .string(id), "type": .string("multitrack")]))
            XCTAssertTrue(response.ok)
        }
        let source = root.appendingPathComponent("source.wav")
        try BackendTestFixtures.writeProgram(to: source, seconds: 0.25, seed: 71)
        let request = await BackendTestFixtures.importRequest(router: router, projectID: "A", revision: 0, path: source.path)
        let imported = await router.dispatch(request)
        await bridge.stopWorker()
        XCTAssertTrue(imported.ok, "\(String(describing: imported.error))")
        let track = try await db.query("SELECT id FROM tracks WHERE project_id='A'")
        guard case .text(let id) = track.first?.first else { throw DatabaseError.integrityCheckFailed("test.trackMissing") }
        return (db, router, root, id, try XCTUnwrap(imported.result?["revision"].flatMap(Int.init)))
    }

    func testStringRegionsSaveSnapshotPresetAndLegacyReadWithoutChangingSources() async throws {
        let (db, router, root, track, initialRevision) = try await fixture()
        let source = root.appendingPathComponent("source.wav")
        let sourceHash = try CanonicalJSON.sha256Hex(fileAt: source)
        let untouched = try await db.projectArchive(projectID: "B")
        _ = try await db.enqueueRender(IPCRequestEnvelope(command: "processing.start", projectId: "A", expectedRevision: initialRevision), intentJSON: nil)
        let frozen = try await db.query("SELECT hash,document FROM snapshots ORDER BY hash")
        var revision = initialRevision
        for kind in ["breath", "noise_reduction"] {
            for value in ["Toàn bộ track", "Vùng đã chọn", "Verse"] {
                let response = await router.dispatch(IPCRequestEnvelope(command: "effect.setParams", projectId: "A", expectedRevision: revision,
                    idempotencyKey: UUID().uuidString, jsonPayload: ["effectId": .string(track + "::" + kind), "params": .object([kind + ".region": .string(value)])]))
                XCTAssertTrue(response.ok, "\(kind): \(String(describing: response.error))")
                guard let next = response.result?["revision"].flatMap(Int.init) else { continue }
                revision = next
                let archive = try await db.projectArchive(projectID: "A")
                let snapshot = try ProjectSnapshot.build(archive: archive, intentJSON: nil)
                let saved = try JSONValue.decode(Data(snapshot.json.utf8))["effects"]?.array?.first { $0["type"] == .string(kind) }
                XCTAssertEqual(saved?["params"]?[kind + ".region"], .string(value))
            }
        }
        let intent = try await db.projectIntent(projectID: "A").intent
        let saved = await router.dispatch(IPCRequestEnvelope(command: "preset.save", projectId: "A", expectedRevision: revision, idempotencyKey: UUID().uuidString,
            jsonPayload: ["name": .string("String region regression"), "intent": intent]))
        XCTAssertTrue(saved.ok, "\(String(describing: saved.error))")
        let presetID = try XCTUnwrap(saved.result?["id"])
        let applied = await router.dispatch(IPCRequestEnvelope(command: "preset.apply", projectId: "A", expectedRevision: revision, idempotencyKey: UUID().uuidString,
            jsonPayload: ["presetId": .string(presetID)]))
        XCTAssertTrue(applied.ok, "\(String(describing: applied.error))")
        let rows = try await db.query("SELECT document FROM presets WHERE id=?", params: [.text(presetID)])
        guard case .text(let raw) = rows.first?.first else { return XCTFail("Missing preset") }
        let imported = try await db.sanitizeImportedPreset(JSONValue.decode(Data(raw.utf8)))
        for target in imported["roleParams"]?["targets"]?.array ?? [] {
            for effect in target["effects"]?.array ?? [] {
                let kind = try XCTUnwrap(effect["type"]?.string)
                XCTAssertEqual(effect["params"]?[kind + ".region"], .null)
            }
        }
        let repo = RegistryLoader.locateRepoRoot()
        for kind in ["breath", "noise_reduction"] {
            let legacy: JSONValue = .object(["type": .string(kind), "paramsJson": .string("{\"\(kind).region\":\"Verse\"}")])
            let read = try NativeEffectState.read(legacy, repoRoot: repo)
            XCTAssertEqual(read["params"]?[kind + ".region"], .string("Verse"))
        }
        XCTAssertEqual(try CanonicalJSON.sha256Hex(fileAt: source), sourceHash)
        let after = try await db.projectArchive(projectID: "B")
        XCTAssertEqual(try after.json(), try untouched.json())
        let frozenAfter = try await db.query("SELECT hash,document FROM snapshots ORDER BY hash")
        XCTAssertEqual(frozenAfter, frozen)
        let integrity = try await db.query("PRAGMA integrity_check")
        let foreignKeys = try await db.query("PRAGMA foreign_key_check")
        XCTAssertEqual(integrity.first?.first, .text("ok")); XCTAssertTrue(foreignKeys.isEmpty)
    }

    func testRegionKindsKeepTheirSchemaNullAndFrameGuards() throws {
        let registry = try JSONValue.decode(Data(contentsOf: RegistryLoader.locateRepoRoot().appendingPathComponent("registries/dsp_parameters.json")))
        for kind in ["breath", "noise_reduction", "pitch", "timing"] {
            let definition = try XCTUnwrap(registry["effects"]?.array?.first { $0["id"] == .string(kind) }?["parameters"]?.array?.first { $0["id"] == .string(kind + ".region") })
            XCTAssertNoThrow(try NativeParameterSchema.validate(.null, definition: definition))
            XCTAssertThrowsError(try NativeParameterSchema.validate(.integer(1), definition: definition))
            let region: JSONValue = .object(["startFrame": .integer(1), "endFrame": .integer(5)])
            if ["pitch", "timing"].contains(kind) {
                XCTAssertNoThrow(try NativeParameterSchema.validate(region, definition: definition))
                for invalid: JSONValue in [.string("Verse"), .object(["startFrame": .integer(5), "endFrame": .integer(1)]),
                                          .object(["startFrame": .integer(1), "endFrame": .integer(1)]),
                                          .object(["startFrame": .integer(-1), "endFrame": .integer(5)]), .object(["startFrame": .integer(1)])] {
                    XCTAssertThrowsError(try NativeParameterSchema.validate(invalid, definition: definition))
                }
            } else { XCTAssertThrowsError(try NativeParameterSchema.validate(region, definition: definition)) }
        }
    }

    func routingFixture() async throws -> (DatabaseStore, IPCCommandRouter, StudioUIState, String, Int) {
        let (db, router, _, track, revision) = try await fixture()
        let parents = try await db.query("SELECT bus_id FROM tracks WHERE id=?", params: [.text(track)])
        guard case .text(let master) = parents.first?.first else { throw DatabaseError.integrityCheckFailed("test.masterMissing") }
        try await db.execute("INSERT INTO buses(id,project_id,parent_id,document) VALUES('group','A',?,'{\"name\":\"Group\",\"type\":\"group\"}')", params: [.text(master)])
        for (id, enabled) in [("old", true), ("new", false)] {
            let edge: JSONValue = .object(["id": .string(id), "sourceId": .string(track), "destId": .string("group"), "type": .string("send"),
                "gainDb": .integer(0), "prePost": .string("post"), "enabled": .bool(enabled)])
            try await db.execute("INSERT INTO routing_edges VALUES(?,'A',?)", params: [.text(id), .text(try CanonicalJSON.serialize(edge.foundation))])
        }
        let state = StudioUIState()
        let archive = try await db.projectArchive(projectID: "A")
        try state.hydrateLiveProject(id: "A", name: "A", graphJSON: archive.json())
        state.liveRoutingDestinations[track] = "group"
        state.liveRoutingEnabled = ["old": false, "new": true]
        return (db, router, state, track, revision)
    }

    func captureSave(_ state: StudioUIState) throws -> LiveRoutingSave {
        var captured: String?
        var count = 0
        state.liveCommandHandler = { command, payload in
            XCTAssertEqual(command, "routing.saveDraft")
            captured = payload["saveJson"]; count += 1
        }
        LiveRoutingRows.save(state)
        LiveRoutingRows.save(state) // A second click must not enqueue another mutation.
        XCTAssertEqual(count, 1)
        return try JSONDecoder().decode(LiveRoutingSave.self, from: Data(try XCTUnwrap(captured).utf8))
    }

    func hydrateRouting(_ state: StudioUIState, db: DatabaseStore) async throws {
        let archive = try await db.projectArchive(projectID: "A")
        try state.hydrateLiveProject(id: "A", name: "A", graphJSON: archive.json(), resetPresentation: false)
    }

    func testActualRoutingUISaveUsesTypedAdapterPersistsReplaysAndUndoRedo() async throws {
        let (db, router, state, track, revision) = try await routingFixture()
        let other = try await db.projectArchive(projectID: "B")
        _ = try await db.enqueueRender(IPCRequestEnvelope(command: "processing.start", projectId: "A", expectedRevision: revision), intentJSON: nil)
        let frozen = try await db.query("SELECT hash,document FROM snapshots ORDER BY hash")
        let draft = try captureSave(state)
        XCTAssertEqual(draft.operations.map(\.command), ["routing.edit", "track.setRouting", "routing.edit"])
        XCTAssertEqual(draft.operations[1].payload["groupBusId"], "group")
        XCTAssertNil(draft.operations[1].payload["busId"])
        let result = await router.saveRoutingDraft(draft)
        XCTAssertNil(result.error); XCTAssertEqual(result.completed, 3); XCTAssertEqual(result.revision, revision + 3)
        state.recordRoutingCompletion(draft, completed: result.completed)
        try await hydrateRouting(state, db: db)
        state.endRoutingSave(draft)
        XCTAssertTrue(state.liveRoutingDestinations.isEmpty); XCTAssertTrue(state.liveRoutingEnabled.isEmpty)
        XCTAssertEqual(state.liveRoutingNodes.first { $0.id == track }?.destination, "group")
        XCTAssertEqual(state.liveRoutingEdges.first { $0.id == "old" }?.enabled, false)
        XCTAssertEqual(state.liveRoutingEdges.first { $0.id == "new" }?.enabled, true)
        let replay = await router.saveRoutingDraft(draft)
        XCTAssertNil(replay.error); XCTAssertEqual(replay.revision, result.revision)
        let current = try await db.projectIntent(projectID: "A")
        XCTAssertEqual(current.revision, result.revision)
        _ = try await db.moveDraftHistory(projectID: "A", expectedRevision: result.revision, redo: false)
        let undone = try await db.query("SELECT json_extract(document,'$.enabled') FROM routing_edges WHERE id='new'")
        XCTAssertEqual(undone.first?.first, .int(0))
        _ = try await db.moveDraftHistory(projectID: "A", expectedRevision: result.revision + 1, redo: true)
        try await hydrateRouting(state, db: db)
        XCTAssertEqual(state.liveRoutingEdges.first { $0.id == "new" }?.enabled, true)
        let dbURL = await db.dbURL
        let reopened = try DatabaseStore(dbURL: dbURL)
        let reopenedArchive = try await reopened.projectArchive(projectID: "A")
        let reopenedState = StudioUIState()
        try reopenedState.hydrateLiveProject(id: "A", name: "A", graphJSON: reopenedArchive.json())
        XCTAssertEqual(reopenedState.liveRoutingNodes.first { $0.id == track }?.destination, "group")
        let otherAfter = try await db.projectArchive(projectID: "B")
        let frozenAfter = try await db.query("SELECT hash,document FROM snapshots ORDER BY hash")
        let foreignKeys = try await db.query("PRAGMA foreign_key_check")
        XCTAssertEqual(try otherAfter.json(), try other.json()); XCTAssertEqual(frozenAfter, frozen); XCTAssertTrue(foreignKeys.isEmpty)
    }

    func testRoutingFailureAtEveryPositionKeepsCommittedPrefixDraftAndRetry() async throws {
        for failureIndex in 0..<3 {
            let (db, router, state, _, revision) = try await routingFixture()
            let dbURL = await db.dbURL
            let second = try DatabaseStore(dbURL: dbURL)
            let draft = try captureSave(state)
            var calls = 0
            let result = await router.saveRoutingDraft(draft, isCurrent: {
                if calls == failureIndex {
                    do { _ = try await second.mutateProject(projectID: "A", expectedRevision: revision + failureIndex, statements: []) }
                    catch { XCTFail("Failed to inject concurrent CAS: \(error)") }
                }
                calls += 1
                return true
            })
            XCTAssertEqual(result.completed, failureIndex); XCTAssertEqual(result.error?.code, "CAS_CONFLICT")
            XCTAssertEqual(calls, failureIndex + 1)
            state.recordRoutingCompletion(draft, completed: result.completed)
            try await hydrateRouting(state, db: db)
            state.endRoutingSave(draft)
            XCTAssertEqual(state.liveRoutingDestinations.count, failureIndex < 2 ? 1 : 0)
            XCTAssertEqual(state.liveRoutingEnabled.count, failureIndex == 0 ? 2 : 1)
            let retry = try captureSave(state)
            XCTAssertNotEqual(retry.id, draft.id)
            XCTAssertEqual(retry.operations.count, 3 - failureIndex)
            let resumed = await router.saveRoutingDraft(retry)
            XCTAssertNil(resumed.error); XCTAssertEqual(resumed.completed, retry.operations.count)
            state.recordRoutingCompletion(retry, completed: resumed.completed)
            try await hydrateRouting(state, db: db); state.endRoutingSave(retry)
            XCTAssertTrue(state.liveRoutingDestinations.isEmpty); XCTAssertTrue(state.liveRoutingEnabled.isEmpty)
            let foreignKeys = try await db.query("PRAGMA foreign_key_check")
            XCTAssertTrue(foreignKeys.isEmpty)
        }
    }

    func testRoutingPreflightsAllPayloadsAndStopsOnSelectionChange() async throws {
        let (db, router, state, _, revision) = try await routingFixture()
        let original = try await db.projectArchive(projectID: "A")
        let draft = try captureSave(state)
        var operations = draft.operations
        operations[2] = .init(command: "routing.edit", payload: ["operation": "update", "edge": "[]"])
        let malformed = LiveRoutingSave(projectID: "A", revision: revision, destinations: draft.destinations, enabled: draft.enabled, operations: operations)
        let rejected = await router.saveRoutingDraft(malformed)
        XCTAssertEqual(rejected.completed, 0); XCTAssertEqual(rejected.error?.messageKey, "routing.invalidDraft")
        let unchanged = try await db.projectArchive(projectID: "A")
        XCTAssertEqual(try unchanged.json(), try original.json())
        var checks = 0
        let stopped = await router.saveRoutingDraft(draft, isCurrent: { checks += 1; return checks == 1 })
        XCTAssertEqual(stopped.completed, 1); XCTAssertEqual(stopped.error?.messageKey, "routing.contextChanged")
        let current = try await db.projectIntent(projectID: "A")
        XCTAssertEqual(current.revision, revision + 1)
        let wrongProject = LiveRoutingSave(projectID: "B", revision: 0, destinations: [:], enabled: [:], operations: [draft.operations[1]])
        let scoped = await router.saveRoutingDraft(wrongProject)
        XCTAssertEqual(scoped.completed, 0); XCTAssertNotNil(scoped.error)
        let other = try await db.projectIntent(projectID: "B")
        XCTAssertEqual(other.revision, 0)
    }
    /// Exercise recovery through the real save function, handlers, SQLite and immutable history.
    func checkRoutingRecoveryAfterRemoval(_ removedKind: String) async throws {
        let (db, router, state, track, revision) = try await routingFixture()
        let parents = try await db.query("SELECT bus_id FROM tracks WHERE id=?", params: [.text(track)])
        guard case .text(let master) = parents.first?.first else { return XCTFail("Missing master") }
        try await db.execute("INSERT INTO tracks(id,project_id,asset_id,bus_id,document) SELECT 'remaining',project_id,asset_id,bus_id,document FROM tracks WHERE id=?", params: [.text(track)])
        for bus in ["alternate", "vanishing"] {
            try await db.execute("INSERT INTO buses(id,project_id,parent_id,document) VALUES(?,'A',?,'{\"name\":\"QA group\",\"type\":\"group\"}')", params: [.text(bus), .text(master)])
        }
        try await hydrateRouting(state, db: db)
        let snapshotArchive = try await db.projectArchive(projectID:"A")
        let snapshot = try ProjectSnapshot.build(archive:snapshotArchive,intentJSON:nil)
        try await db.execute("INSERT INTO snapshots(hash,project_id,revision,document) VALUES(?,'A',?,?)",params:[.text(snapshot.hash),.int(Int64(snapshot.revision)),.text(snapshot.json)])
        let frozen = try await db.query("SELECT hash,document FROM snapshots ORDER BY hash")
        XCTAssertFalse(frozen.isEmpty)
        let snapshotHash = try XCTUnwrap(frozen.first?.first)
        try await db.execute("INSERT INTO render_versions(id,project_id,snapshot_hash,document) VALUES('history','A',?,'{}')",params:[snapshotHash])
        let versions = try await db.query("SELECT * FROM render_versions ORDER BY id")
        let untouched = try await db.projectArchive(projectID:"B")
        let assets = try await db.query("SELECT document FROM assets WHERE project_id='A'")
        guard case .text(let rawAsset) = assets.first?.first,
              let source = try JSONValue.decode(Data(rawAsset.utf8))["path"]?.string else { return XCTFail("Missing source") }
        let sourceHash = try CanonicalJSON.sha256Hex(fileAt:URL(fileURLWithPath:source))
        state.liveRoutingDestinations = [track:"group", "remaining":removedKind == "bus" ? "vanishing" : "alternate"]
        state.liveRoutingEnabled = ["old":false,"new":true]
        let original = try captureSave(state)
        let originalSnapshot = original
        var calls = 0
        let failed = await router.saveRoutingDraft(original,isCurrent:{
            if calls == 1 {
                do { _ = try await db.mutateProject(projectID:"A",expectedRevision:revision+1,statements:[]) }
                catch { XCTFail("CAS injection: \(error)") }
            }
            calls += 1; return true
        })
        XCTAssertEqual(failed.completed,1);XCTAssertEqual(failed.error?.code,"CAS_CONFLICT")
        state.recordRoutingCompletion(original,completed:failed.completed)
        state.endRoutingSave(original)
        var currentRevision = revision+2
        if removedKind == "track" {
            let hash=try await db.assetRemovalConfirmationHash(projectID:"A",trackID:track,expectedRevision:currentRevision)
            let token=await router.securityStore.registerConfirmation(action:"asset.remove",entityID:track,contentHash:hash)
            let response=await router.dispatch(IPCRequestEnvelope(command:"asset.remove",projectId:"A",expectedRevision:currentRevision,idempotencyKey:UUID().uuidString,
                jsonPayload:["trackId":.string(track),"confirmationToken":.string(token)]))
            XCTAssertTrue(response.ok,"\(String(describing:response.error))")
            currentRevision=try XCTUnwrap(response.result?["revision"].flatMap(Int.init))
        } else if removedKind == "edge" {
            let response=await router.dispatch(IPCRequestEnvelope(command:"routing.edit",projectId:"A",expectedRevision:currentRevision,idempotencyKey:UUID().uuidString,
                jsonPayload:["operation":.string("remove"),"edge":.object(["id":.string("new"),"sourceId":.string(track),"destId":.string("group"),"type":.string("send"),"gainDb":.integer(0),"prePost":.string("post"),"enabled":.bool(false)])]))
            XCTAssertTrue(response.ok,"\(String(describing:response.error))")
            currentRevision=try XCTUnwrap(response.result?["revision"].flatMap(Int.init))
        } else {
            // An unused bus disappears from a newer persisted graph; no new product bus-delete command.
            currentRevision=try await db.mutateProject(projectID:"A",expectedRevision:currentRevision,statements:[("DELETE FROM buses WHERE id='vanishing' AND project_id='A'",[])])
        }
        let beforeHydration=try await db.projectArchive(projectID:"A")
        state.toastMessage="Newer unrelated notice"
        try await hydrateRouting(state,db:db)
        XCTAssertEqual(state.liveRoutingSave,nil);XCTAssertNotNil(state.liveRoutingDraftWarning)
        XCTAssertEqual(state.toastMessage,"Newer unrelated notice")
        XCTAssertEqual(state.liveProjectRevision,currentRevision)
        XCTAssertNil(state.liveRoutingEnabled["old"],"Committed prefix must not replay")
        if removedKind == "track" { XCTAssertNil(state.liveRoutingDestinations[track]);XCTAssertNil(state.liveRoutingEnabled["new"]) }
        if removedKind == "edge" { XCTAssertNil(state.liveRoutingEnabled["new"]) }
        if removedKind == "bus" { XCTAssertNil(state.liveRoutingDestinations["remaining"]) }
        let afterHydration=try await db.projectArchive(projectID:"A")
        XCTAssertEqual(try beforeHydration.json(),try afterHydration.json(),"Reconciliation must not write DB")
        state.clearLiveProject()
        let reopened=try await db.projectArchive(projectID:"A")
        try state.hydrateLiveProject(id:"A",name:"A",graphJSON:reopened.json())
        XCTAssertNotNil(state.liveRoutingDraftWarning)
        let retry=try captureSave(state)
        XCTAssertNotEqual(retry.id,original.id);XCTAssertEqual(retry.revision,currentRevision)
        let expected = removedKind == "track" ? 1 : 2
        XCTAssertEqual(retry.operations.count,expected)
        XCTAssertEqual(original,originalSnapshot,"Active batch snapshot must stay immutable")
        let recovered=await router.saveRoutingDraft(retry)
        XCTAssertNil(recovered.error);XCTAssertEqual(recovered.completed,expected)
        XCTAssertEqual(recovered.revision,currentRevision+expected)
        state.recordRoutingCompletion(retry,completed:recovered.completed)
        try await hydrateRouting(state,db:db);state.endRoutingSave(retry)
        XCTAssertTrue(state.liveRoutingDestinations.isEmpty);XCTAssertTrue(state.liveRoutingEnabled.isEmpty)
        XCTAssertNil(state.liveRoutingDraftWarning)
        let trackRows=try await db.query("SELECT id,bus_id FROM tracks WHERE project_id='A'")
        XCTAssertTrue(trackRows.contains([.text("remaining"),.text(removedKind == "bus" ? master : "alternate")]))
        if removedKind != "track" { XCTAssertTrue(trackRows.contains([.text(track),.text("group")])) }
        _ = try await db.moveDraftHistory(projectID:"A",expectedRevision:recovered.revision,redo:false)
        _ = try await db.moveDraftHistory(projectID:"A",expectedRevision:recovered.revision+1,redo:true)
        let frozenAfter=try await db.query("SELECT hash,document FROM snapshots ORDER BY hash")
        let versionsAfter=try await db.query("SELECT * FROM render_versions ORDER BY id")
        let otherAfter=try await db.projectArchive(projectID:"B")
        let integrity=try await db.query("PRAGMA integrity_check"), fk=try await db.query("PRAGMA foreign_key_check")
        XCTAssertEqual(frozenAfter,frozen);XCTAssertEqual(versionsAfter,versions)
        XCTAssertEqual(try otherAfter.json(),try untouched.json())
        XCTAssertEqual(try CanonicalJSON.sha256Hex(fileAt:URL(fileURLWithPath:source)),sourceHash)
        XCTAssertEqual(integrity,[[.text("ok")]]);XCTAssertTrue(fk.isEmpty)
        print("ROUTING_RECOVERY kind=\(removedKind) prefix=1 retryCommands=\(expected) revision=\(currentRevision)->\(recovered.revision) snapshot/version/source/otherProject=unchanged integrity=ok db=\(await db.dbURL.path)")
    }

    func testRoutingRecoveryAfterDeletedTrackPersistsSurvivingEditsAndHistory() async throws {
        try await checkRoutingRecoveryAfterRemoval("track")
    }
    func testRoutingRecoveryAfterDeletedEdgePersistsSurvivingEditsAndHistory() async throws {
        try await checkRoutingRecoveryAfterRemoval("edge")
    }
    func testRoutingRecoveryAfterDeletedBusKeepsActualBusAndOtherEdits() async throws {
        try await checkRoutingRecoveryAfterRemoval("bus")
    }

    func testRoutingAllPrunedDraftAcknowledgesWithoutDatabaseMutation() async throws {
        let (db,router,state,_,_) = try await routingFixture()
        let original=try captureSave(state)
        state.recordRoutingCompletion(original,completed:0);state.endRoutingSave(original)
        // A newer graph no longer contains any draft targets; retain no unrelated pending values.
        state.liveRoutingDestinations=["gone":"missing"];state.liveRoutingEnabled=["gone":true]
        let changed=LiveRoutingSave(id:original.id,projectID:"A",revision:original.revision,
            destinations:state.liveRoutingDestinations,enabled:state.liveRoutingEnabled,operations:original.operations)
        XCTAssertTrue(state.beginRoutingSave(changed))
        state.recordRoutingCompletion(changed,completed:0);state.endRoutingSave(changed)
        let before=try await db.projectArchive(projectID:"A")
        try await hydrateRouting(state,db:db)
        XCTAssertNotNil(state.liveRoutingDraftWarning);XCTAssertTrue(state.liveRoutingDestinations.isEmpty);XCTAssertTrue(state.liveRoutingEnabled.isEmpty)
        let empty=try captureSave(state)
        XCTAssertTrue(empty.operations.isEmpty)
        let result=await router.saveRoutingDraft(empty)
        XCTAssertNil(result.error);XCTAssertEqual(result.completed,0);XCTAssertEqual(result.revision,empty.revision)
        state.recordRoutingCompletion(empty,completed:0);state.endRoutingSave(empty)
        let after=try await db.projectArchive(projectID:"A")
        let history=await db.draftHistory(projectID:"A")
        XCTAssertEqual(try after.json(),try before.json())
        XCTAssertTrue(history.undo.isEmpty);XCTAssertTrue(history.redo.isEmpty)
        XCTAssertNil(state.liveRoutingDraftWarning)
        print("ROUTING_ZERO_COMMAND_ACK revision=\(empty.revision) database=unchanged history=empty")
    }

}
