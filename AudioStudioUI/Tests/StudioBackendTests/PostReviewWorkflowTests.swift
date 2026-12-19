import Foundation
import AppKit
import SwiftUI
import XCTest
import StudioFixtures
import StudioDesignSystem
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

    func testMixedSourceSavePreservesUntouchedLegacyParameters() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("automix-legacy-save-\(UUID().uuidString)")
        let db = try DatabaseStore(dbURL: root.appendingPathComponent("studio.sqlite"))
        let router = try IPCCommandRouter(db: db, backupDirectory: root.appendingPathComponent("backups"))
        let bridge = AudioEngineBridge(db: db)
        await bridge.registerHandlers(on: router)
        for kind in ["offset_phase", "parallel_compression"] {
            let created = await router.dispatch(IPCRequestEnvelope(command: "project.create", projectId: kind, idempotencyKey: UUID().uuidString, jsonPayload: ["name": .string(kind), "type": .string("multitrack")]))
            XCTAssertTrue(created.ok)
            let master = kind + "-master", target = kind + "-target", source = kind + "-key"
            try await db.execute("INSERT INTO buses VALUES(?,?,NULL,?)", params: [.text(master), .text(kind), .text("{\"kind\":\"master\"}")])
            for id in [target, source] { try await db.execute("INSERT INTO buses VALUES(?,?,?,?)", params: [.text(id), .text(kind), .text(master), .text("{\"kind\":\"group\"}")]) }
            let legacy: [String: Any] = kind == "offset_phase"
                ? [kind + ".source": source, kind + ".autoAlign": true]
                : [kind + ".source": source, kind + ".knee": 4.123456789, kind + ".makeup": 2.3456789]
            let changedKey = kind + (kind == "offset_phase" ? ".offsetFrames" : ".dryWet")
            let baseline: JSONValue = .object(["type": .string(kind), "mode": .string("manual"), "params": .object([changedKey: .number(23.456789)]), "paramsJson": .string(try CanonicalJSON.serialize(legacy))])
            try await db.execute("INSERT INTO effects VALUES(?,?,NULL,?,?)", params: [.text(kind), .text(kind), .text(target), .text(try CanonicalJSON.serialize(baseline.foundation))])
            let response = await router.dispatch(IPCRequestEnvelope(command: "effect.setParams", projectId: kind, expectedRevision: 0, idempotencyKey: UUID().uuidString, jsonPayload: ["effectId": .string(kind), "params": .object([changedKey: .number(35)])]))
            XCTAssertTrue(response.ok, response.error?.messageKey ?? "")
            let rows = try await db.query("SELECT document FROM effects WHERE id=?", params: [.text(kind)])
            guard case .text(let raw) = rows[0][0] else { return XCTFail("Missing effect") }
            let saved = try JSONValue.decode(Data(raw.utf8))
            XCTAssertEqual(saved["params"]?[kind + ".source"], .string(source))
            for (key, value) in try JSONValue.decode(Data(CanonicalJSON.serialize(legacy).utf8)).object! {
                XCTAssertEqual(saved["params"]?[key], value)
            }
            XCTAssertNil(saved["paramsJson"])
        }
    }

    func testSourceNullEditorSaveReopenKeepsSnapshotAndSourceLinks() async throws {
        let old=StudioRenderEnvironment.isSnapshotMode;StudioRenderEnvironment.isSnapshotMode=false
        defer { StudioRenderEnvironment.isSnapshotMode=old }
        let (db,router,root,track,initial)=try await fixture()
        let source=root.appendingPathComponent("source.wav"),checksum=try CanonicalJSON.sha256Hex(fileAt:root.appendingPathComponent("source.wav"))
        _ = try await db.enqueueRender(IPCRequestEnvelope(command:"processing.start",projectId:"A",expectedRevision:initial),intentJSON:nil)
        let frozen=try await db.query("SELECT hash,document FROM snapshots ORDER BY hash")
        let untouched=try await db.projectArchive(projectID:"B")
        var revision=initial
        for (kind,artboard) in [("offset_phase",ArtboardID.a87_phase),("parallel_compression",.a90_parallel)] {
            let set=await router.dispatch(IPCRequestEnvelope(command:"effect.setParams",projectId:"A",expectedRevision:revision,idempotencyKey:UUID().uuidString,
                jsonPayload:["effectId":.string(track+"::"+kind),"params":.object([kind+".source":.null])]))
            XCTAssertTrue(set.ok,"\(String(describing:set.error))")
            revision=try XCTUnwrap(set.result?["revision"].flatMap(Int.init))
            let archive=try await db.projectArchive(projectID:"A")
            let state=StudioUIState()
            try state.hydrateLiveProject(id:"A",name:"QA",graphJSON:archive.json())
            state.liveSelectedTrackID=track;state.liveSelectedEffectID=track+"::"+kind;state.currentRoute = .effectEditor(artboard)
            let calls = try mountedSourceSave(state: state, artboard: artboard, edit: false)
            let payload = (effectID: try XCTUnwrap(calls.first?.1["effectId"]), json: try XCTUnwrap(calls.first?.1["paramsJson"]))
            XCTAssertEqual(try JSONValue.decode(Data(payload.json.utf8)), .object([:]))
            let save=await router.dispatch(IPCRequestEnvelope(command:"effect.setParams",projectId:"A",expectedRevision:revision,idempotencyKey:UUID().uuidString,
                jsonPayload:["effectId":.string(payload.effectID),"params":try JSONValue.decode(Data(payload.json.utf8))]))
            XCTAssertTrue(save.ok,"\(String(describing:save.error))")
            revision=try XCTUnwrap(save.result?["revision"].flatMap(Int.init))
            let reopened=try DatabaseStore(dbURL:root.appendingPathComponent("studio.sqlite"))
            let snapshot=try ProjectSnapshot.build(archive:await reopened.projectArchive(projectID:"A"),intentJSON:nil)
            let effect=try JSONValue.decode(Data(snapshot.json.utf8))["effects"]?.array?.first(where:{$0["type"] == .string(kind)})
            XCTAssertEqual(effect?["params"]?[kind+".source"],.null)
        }
        let frozenAfter=try await db.query("SELECT hash,document FROM snapshots ORDER BY hash")
        XCTAssertEqual(frozenAfter,frozen)
        let other=try await db.projectArchive(projectID:"B");XCTAssertEqual(other.tables,untouched.tables)
        XCTAssertEqual(try CanonicalJSON.sha256Hex(fileAt:source),checksum)
        let integrity=try await db.query("PRAGMA integrity_check"),foreign=try await db.query("PRAGMA foreign_key_check")
        XCTAssertEqual(integrity.first?.first,.text("ok"));XCTAssertTrue(foreign.isEmpty)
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
            } else {
                XCTAssertNoThrow(try NativeParameterSchema.validate(region, definition: definition))
                XCTAssertNoThrow(try NativeParameterSchema.validate(.string("Verse"), definition: definition))
                XCTAssertThrowsError(try NativeParameterSchema.validate(.object(["startFrame": .integer(5), "endFrame": .integer(1)]), definition: definition))
            }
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

extension PostReviewWorkflowTests {
    func testPresetRemapsDSPSourceByExistingTargetMappingAndRejectsMissingSourceAtomically() async throws {
        let (db,router,_,track,revision)=try await fixture()
        let parent=try await db.query("SELECT bus_id,asset_id FROM tracks WHERE id=?",params:[.text(track)])
        guard case .text(let bus)=parent[0][0],case .text(let asset)=parent[0][1] else { return XCTFail("Fixture missing") }
        try await db.execute("INSERT INTO tracks VALUES('detector','A',?,?,'{\"role\":\"backing_vocal\",\"name\":\"Detector\"}')",params:[.text(asset),.text(bus)])
        let effect:JSONValue = .object(["type":.string("parallel_compression"),"mode":.string("manual"),"params":.object(["parallel_compression.source":.string("detector")])])
        try await db.execute("INSERT INTO effects VALUES('parallel','A',?,NULL,?)",params:[.text(track),.text(try CanonicalJSON.serialize(effect.foundation))])
        let intent=try await db.projectIntent(projectID:"A").intent
        let save=await router.dispatch(IPCRequestEnvelope(command:"preset.save",projectId:"A",expectedRevision:revision,idempotencyKey:UUID().uuidString,jsonPayload:["name":.string("linked"),"intent":intent]))
        XCTAssertTrue(save.ok,save.error?.messageKey ?? "")
        let preset=try XCTUnwrap(save.result?["id"])
        let old=try await db.query("SELECT document FROM presets WHERE id=?",params:[.text(preset)])
        guard case .text(let raw)=old[0][0],var document=try JSONValue.decode(Data(raw.utf8)).object,var role=document["roleParams"]?.object else { return XCTFail("Preset missing") }
        // Emulate applying to a different project layout: source IDs change but role mapping stays unique.
        role["sourceProjectId"] = .string("other");document["roleParams"] = .object(role)
        try await db.execute("UPDATE presets SET document=? WHERE id=?",params:[.text(try CanonicalJSON.serialize(JSONValue.object(document).foundation)),.text(preset)])
        try await db.execute("UPDATE tracks SET id='detector-new' WHERE id='detector'")
        let apply=await router.dispatch(IPCRequestEnvelope(command:"preset.apply",projectId:"A",expectedRevision:revision,idempotencyKey:UUID().uuidString,jsonPayload:["presetId":.string(preset)]))
        XCTAssertTrue(apply.ok,apply.error?.messageKey ?? "")
        let effects=try await db.query("SELECT document FROM effects WHERE id='parallel'")
        guard case .text(let changed)=effects[0][0] else { return XCTFail("Effect missing") }
        XCTAssertEqual(try JSONValue.decode(Data(changed.utf8))["params"]?["parallel_compression.source"],.string("detector-new"))
        let current=try await db.projectArchive(projectID:"A").json()
        let remove=IPCRequestEnvelope(command:"asset.remove",projectId:"A",expectedRevision:revision+1,idempotencyKey:UUID().uuidString,jsonPayload:["trackId":.string("detector-new"),"confirmationToken":.string("qa")])
        let confirmation=try await db.assetRemovalConfirmationHash(projectID:"A",trackID:"detector-new",expectedRevision:revision+1)
        do { _=try await db.mutateAsset(remove,confirmedHash:confirmation);XCTFail("Active DSP source removed") } catch {}
        let retained=try await db.projectArchive(projectID:"A").json();XCTAssertEqual(retained,current)
        try await db.execute("UPDATE tracks SET document=json_set(document,'$.role','other') WHERE id='detector-new'")
        let before=try await db.projectArchive(projectID:"A").json()
        let rejected=await router.dispatch(IPCRequestEnvelope(command:"preset.apply",projectId:"A",expectedRevision:revision+1,idempotencyKey:UUID().uuidString,jsonPayload:["presetId":.string(preset)]))
        XCTAssertFalse(rejected.ok)
        let after=try await db.projectArchive(projectID:"A").json();XCTAssertEqual(after,before);XCTAssertNotEqual(current,before)
    }
}

extension PostReviewWorkflowTests {
    private func mountedSourceSave(state: StudioUIState, artboard: ArtboardID, edit: Bool) throws -> [(String, [String: String])] {
        let spec = try XCTUnwrap(EffectFixtures.byID[artboard])
        var captured: EffectEditorView?
        var editor = EffectEditorView(state: state, spec: spec)
        editor.onHydrateForTesting = { captured = $0 }
        let hosting = NSHostingView(rootView: editor.frame(width: 1440, height: 900))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1440, height: 900), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false; window.contentView = hosting; window.orderBack(nil)
        defer { window.close() }
        hosting.layoutSubtreeIfNeeded(); RunLoop.current.run(until: Date().addingTimeInterval(0.08))
        let mounted = try XCTUnwrap(captured)
        if edit {
            if artboard == .a87_phase {
                mounted.setControlToggle(true, for: try XCTUnwrap(spec.controls.first { $0.label == "Tự căn phase" }))
            } else {
                mounted.setControlProgress(0.54, for: try XCTUnwrap(spec.controls.first { $0.label == "Threshold" }))
            }
        }
        var calls: [(String, [String: String])] = []
        state.liveCommandHandler = { calls.append(($0, $1)) }
        mounted.saveParameters()
        if edit, let qaRoot = ProcessInfo.processInfo.environment["AUTOMIX_QA_ROOT"] {
            let directory = URL(fileURLWithPath: qaRoot).appendingPathComponent("source-editor-smoke")
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            hosting.layoutSubtreeIfNeeded()
            let bitmap = try XCTUnwrap(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
            hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
            try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: directory.appendingPathComponent(artboard.rawValue + ".png"))
        }
        return calls
    }

    func testMountedLegacyMixedModernSaveReopenSnapshotAndHistory() async throws {
        let old = StudioRenderEnvironment.isSnapshotMode; StudioRenderEnvironment.isSnapshotMode = false
        defer { StudioRenderEnvironment.isSnapshotMode = old }
        let (db, router, root, track, initial) = try await fixture()
        let sourceHash = try CanonicalJSON.sha256Hex(fileAt: root.appendingPathComponent("source.wav"))
        let parent = try await db.query("SELECT bus_id,asset_id FROM tracks WHERE id=?", params: [.text(track)])
        guard case .text(let bus) = parent[0][0], case .text(let asset) = parent[0][1] else { return XCTFail("Fixture missing") }
        try await db.execute("INSERT INTO tracks VALUES('legacy-detector','A',?,?,'{\"role\":\"backing_vocal\",\"name\":\"Detector\"}')", params: [.text(asset), .text(bus)])
        _ = try await db.enqueueRender(IPCRequestEnvelope(command: "processing.start", projectId: "A", expectedRevision: initial), intentJSON: nil)
        let frozen = try await db.query("SELECT hash,document FROM snapshots ORDER BY hash")
        let otherProject = try await db.projectArchive(projectID: "B")
        var revision = initial
        var observations: [[String: Any]] = []
        for (kind, artboard) in [("offset_phase", ArtboardID.a87_phase), ("parallel_compression", .a90_parallel)] {
            let id = "legacy-" + kind, key = kind + ".source"
            let baseline: [String: JSONValue] = kind == "offset_phase"
                ? [key: .string("legacy-detector"), kind + ".offsetFrames": .number(23.456789), kind + ".polarity": .string("invert_left")]
                : [key: .string("legacy-detector"), kind + ".threshold": .number(-23.456789), kind + ".attack": .number(13.23456789), kind + ".knee": .number(4.123456789), kind + ".makeup": .number(2.3456789)]
            for storage in ["legacy", "mixed", "modern"] {
                var document: [String: JSONValue] = ["id": .string(id), "type": .string(kind), "mode": .string("manual"), "locked": .string("false"), "locks": .object([key: .bool(true)]), "paramLocks": .array([.string(key)])]
                if storage == "modern" { document["params"] = .object(baseline) }
                else {
                    document["paramsJson"] = .string(try CanonicalJSON.serialize(JSONValue.object(baseline).foundation))
                    if storage == "mixed" {
                        let modernKey = kind == "offset_phase" ? kind + ".offsetFrames" : kind + ".attack"
                        document["params"] = .object([modernKey: baseline[modernKey]!])
                    }
                }
                try await db.execute("DELETE FROM effects WHERE id=?", params: [.text(id)])
                let raw = try CanonicalJSON.serialize(JSONValue.object(document).foundation)
                try await db.execute("INSERT INTO effects VALUES(?,'A',?,NULL,?)", params: [.text(id), .text(track), .text(raw)])
                let before = try await db.projectArchive(projectID: "A")
                try RoutingGraph.validateDSPBindings(archive: before)
                let state = StudioUIState()
                try state.hydrateLiveProject(id: "A", name: "QA", graphJSON: before.json())
                state.liveSelectedTrackID = track; state.liveSelectedEffectID = id; state.currentRoute = .effectEditor(artboard)
                XCTAssertEqual(state.liveEffects.first(where: { $0.id == id })?.params[key], "legacy-detector")
                let calls = try mountedSourceSave(state: state, artboard: artboard, edit: true)
                XCTAssertEqual(calls.count, 1); XCTAssertEqual(calls.first?.0, "effect.setParams")
                let patch = try JSONValue.decode(Data(XCTUnwrap(calls.first?.1["paramsJson"]).utf8))
                XCTAssertNil(patch[key], "Untouched source must stay out of the PATCH")
                XCTAssertEqual(patch.object?.count, 1)
                let save = await router.dispatch(IPCRequestEnvelope(command: "effect.setParams", projectId: "A", expectedRevision: revision, idempotencyKey: UUID().uuidString, jsonPayload: ["effectId": .string(id), "params": patch]))
                XCTAssertTrue(save.ok, save.error?.messageKey ?? "")
                revision = try XCTUnwrap(save.result?["revision"].flatMap(Int.init))
                let reopened = try DatabaseStore(dbURL: root.appendingPathComponent("studio.sqlite"))
                let rows = try await reopened.query("SELECT document FROM effects WHERE id=?", params: [.text(id)])
                guard case .text(let savedRaw) = rows[0][0] else { return XCTFail("Effect missing") }
                let saved = try JSONValue.decode(Data(savedRaw.utf8))
                var expected = baseline; expected.merge(patch.object!) { _, patch in patch }
                XCTAssertEqual(saved["params"], .object(expected)); XCTAssertNil(saved["paramsJson"])
                for field in ["id", "type", "mode", "locked", "locks", "paramLocks"] { XCTAssertEqual(saved[field], document[field]) }
                let archive = try await reopened.projectArchive(projectID: "A")
                let snapshot = try ProjectSnapshot.build(archive: archive, intentJSON: nil)
                let effect = try JSONValue.decode(Data(snapshot.json.utf8))["effects"]?.array?.first { $0["id"] == .string(id) }
                XCTAssertEqual(effect?["params"], .object(expected))
                let presetIntent = try await db.projectIntent(projectID: "A").intent
                let preset = await router.dispatch(IPCRequestEnvelope(command: "preset.save", projectId: "A", expectedRevision: revision, idempotencyKey: UUID().uuidString, jsonPayload: ["name": .string("legacy-" + kind + "-" + storage), "intent": presetIntent]))
                XCTAssertTrue(preset.ok, preset.error?.messageKey ?? "")
                let presetRows = try await db.query("SELECT document FROM presets WHERE id=?", params: [.text(try XCTUnwrap(preset.result?["id"]))])
                guard case .text(let presetRaw) = presetRows[0][0] else { return XCTFail("Preset missing") }
                let presetEffect = try JSONValue.decode(Data(presetRaw.utf8))["roleParams"]?["targets"]?.array?.flatMap { $0["effects"]?.array ?? [] }.first { $0["id"] == .string(id) }
                XCTAssertEqual(presetEffect?["params"], .object(expected))
                try state.hydrateLiveProject(id: "A", name: "QA", graphJSON: archive.json())
                XCTAssertEqual(state.liveEffects.first(where: { $0.id == id })?.params[key], "legacy-detector")
                let noOp = try mountedSourceSave(state: state, artboard: artboard, edit: false)
                XCTAssertEqual(noOp.first?.1["paramsJson"], "{}")
                // Undo restores the exact legacy/mixed raw document; redo restores all merged values.
                _ = try await db.moveDraftHistory(projectID: "A", expectedRevision: revision, redo: false); revision += 1
                let undo = try await db.query("SELECT document FROM effects WHERE id=?", params: [.text(id)])
                XCTAssertEqual(undo.first?.first, .text(raw))
                _ = try await db.moveDraftHistory(projectID: "A", expectedRevision: revision, redo: true); revision += 1
                let redo = try await db.query("SELECT document FROM effects WHERE id=?", params: [.text(id)])
                XCTAssertEqual(redo, rows)
                observations.append(["storage": storage, "kind": kind, "source": "legacy-detector", "patch": patch.foundation, "preservedKeys": expected.keys.sorted(), "saveReopenSnapshotPresetUndoRedo": true])
            }
        }
        let frozenAfter = try await db.query("SELECT hash,document FROM snapshots ORDER BY hash")
        XCTAssertEqual(frozenAfter, frozen)
        let otherAfter = try await db.projectArchive(projectID: "B"); XCTAssertEqual(otherAfter.tables, otherProject.tables)
        XCTAssertEqual(try CanonicalJSON.sha256Hex(fileAt: root.appendingPathComponent("source.wav")), sourceHash)
        let integrity = try await db.query("PRAGMA integrity_check"), foreignKeys = try await db.query("PRAGMA foreign_key_check")
        XCTAssertEqual(integrity, [[.text("ok")]]); XCTAssertTrue(foreignKeys.isEmpty)
        let evidence = URL(fileURLWithPath: ProcessInfo.processInfo.environment["AUTOMIX_QA_ROOT"] ?? root.path).appendingPathComponent("legacy-save-matrix.json")
        try FileManager.default.createDirectory(at: evidence.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: ["cases": observations, "sourceHash": sourceHash, "qaDatabase": root.appendingPathComponent("studio.sqlite").path, "integrity": "ok", "foreignKeyCount": foreignKeys.count], options: [.sortedKeys, .prettyPrinted]).write(to: evidence)
        print("LEGACY_SAVE_MATRIX 6/6 Save/reopen/snapshot/preset/undo/redo sourceHash=unchanged integrity=ok foreignKeys=0")
    }

    func testSourceSaveRejectsMalformedLegacyLocksConflictsAndCyclesAtomically() async throws {
        let (db, router, _, track, initial) = try await fixture()
        let busRows = try await db.query("SELECT bus_id FROM tracks WHERE id=?", params: [.text(track)])
        guard case .text(let bus) = busRows[0][0] else { return XCTFail("Bus missing") }
        try await db.execute("INSERT INTO buses VALUES('null','A',?,'{\"kind\":\"group\"}')", params: [.text(bus)])
        var revision = initial
        for kind in ["offset_phase", "parallel_compression"] {
            let id = "guard-" + kind, key = kind + ".source"
            let valid: [String: JSONValue] = ["type": .string(kind), "mode": .string("manual"), "paramsJson": .string(try CanonicalJSON.serialize([key: NSNull()])), "locks": .object([key: .bool(true)]), "paramLocks": .array([.string(key)])]
            func seed(_ fields: [String: JSONValue]) async throws {
                try await db.execute("DELETE FROM effects WHERE id=?", params: [.text(id)])
                try await db.execute("INSERT INTO effects VALUES(?,'A',?,NULL,?)", params: [.text(id), .text(track), .text(try CanonicalJSON.serialize(JSONValue.object(fields).foundation))])
            }
            func request(_ patch: [String: JSONValue], expected: Int? = nil) -> IPCRequestEnvelope {
                IPCRequestEnvelope(command: "effect.setParams", projectId: "A", expectedRevision: expected ?? revision, idempotencyKey: UUID().uuidString, jsonPayload: ["effectId": .string(id), "params": .object(patch)])
            }
            for modernSource in [JSONValue.null, .string("null")] {
                var mixed = valid
                mixed["paramsJson"] = .string(try CanonicalJSON.serialize([key: (modernSource == .null ? JSONValue.string("null") : .null).foundation]))
                mixed["params"] = .object([key: modernSource])
                try await seed(mixed)
                let save = await router.dispatch(request([:]))
                XCTAssertTrue(save.ok, save.error?.messageKey ?? "")
                revision = try XCTUnwrap(save.result?["revision"].flatMap(Int.init))
                let rows = try await db.query("SELECT document FROM effects WHERE id=?", params: [.text(id)])
                guard case .text(let raw) = rows[0][0] else { return XCTFail("Effect missing") }
                XCTAssertEqual(try JSONValue.decode(Data(raw.utf8))["params"]?[key], modernSource)
            }
            var badDocuments: [[String: JSONValue]] = []
            for legacy in [JSONValue.string("null"), .string("[]"), .string("3"), .string("true"), .string(""), .string(" "), .string("{"), .object([:]), .bool(false)] {
                var fields = valid; fields["paramsJson"] = legacy; fields["params"] = .object([key: .null]); badDocuments.append(fields)
            }
            for modern in [JSONValue.null, .array([]), .string("{}"), .bool(false)] {
                var fields = valid; fields["params"] = modern; badDocuments.append(fields)
            }
            for fields in badDocuments {
                try await seed(fields)
                let before = try await db.projectArchive(projectID: "A").json(), history = await db.draftHistory(projectID: "A")
                let result = await router.dispatch(request([:]))
                XCTAssertFalse(result.ok); XCTAssertEqual(result.error?.messageKey, "effect.invalidParameters")
                let after = try await db.projectArchive(projectID: "A").json(), afterHistory = await db.draftHistory(projectID: "A")
                XCTAssertEqual(after, before); XCTAssertEqual(afterHistory.undo, history.undo); XCTAssertEqual(afterHistory.redo, history.redo)
            }
            try await seed(valid)
            let same = await router.dispatch(request([key: .null]))
            XCTAssertTrue(same.ok, same.error?.messageKey ?? ""); revision = try XCTUnwrap(same.result?["revision"].flatMap(Int.init))
            let before = try await db.projectArchive(projectID: "A").json(), history = await db.draftHistory(projectID: "A")
            let locked = await router.dispatch(request([key: .string("missing")]))
            XCTAssertFalse(locked.ok); XCTAssertEqual(locked.error?.messageKey, "effect.parameterLocked")
            let conflict = await router.dispatch(request([:], expected: revision - 1))
            XCTAssertFalse(conflict.ok)
            let after = try await db.projectArchive(projectID: "A").json(), afterHistory = await db.draftHistory(projectID: "A")
            XCTAssertEqual(after, before); XCTAssertEqual(afterHistory.undo, history.undo); XCTAssertEqual(afterHistory.redo, history.redo)
            var unlocked = valid; unlocked.removeValue(forKey: "locks"); unlocked.removeValue(forKey: "paramLocks")
            try await seed(unlocked)
            for source in ["missing", track, bus] {
                let before = try await db.projectArchive(projectID: "A").json(), history = await db.draftHistory(projectID: "A")
                let result = await router.dispatch(request([key: .string(source)]))
                XCTAssertFalse(result.ok, "Deleted, self, downstream source must be rejected")
                let after = try await db.projectArchive(projectID: "A").json(), afterHistory = await db.draftHistory(projectID: "A")
                XCTAssertEqual(after, before); XCTAssertEqual(afterHistory.undo, history.undo); XCTAssertEqual(afterHistory.redo, history.redo)
            }
        }
        print("LEGACY_SAVE_GUARDS malformed=26 locked=2 conflict=2 sourceOrCycle=6 allAtomic=true")
    }
}
