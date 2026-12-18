import Foundation
import AVFoundation
import XCTest
import Testing
@testable import AudioStudioApp
import StudioBackend
import StudioFixtures

#if DEBUG
@MainActor
struct RoleConfirmationTests {
    private actor Requests {
        var values: [IPCRequestEnvelope] = []
        func record(_ request: IPCRequestEnvelope) { values.append(request) }
    }

    private func fixture(type: String = "beat_vocal") async throws -> (DatabaseStore, IPCCommandRouter, StudioBackendController, StudioUIState, Requests) {
        let base = ProcessInfo.processInfo.environment["AUTOMIX_QA_ROOT"].map { URL(fileURLWithPath: $0) } ?? FileManager.default.temporaryDirectory
        let root = base.appendingPathComponent("roles-\(UUID().uuidString)")
        let db = try DatabaseStore(dbURL: root.appendingPathComponent("studio.sqlite"))
        let router = try IPCCommandRouter(db: db, backupDirectory: root.appendingPathComponent("backups"))
        let bridge = AudioEngineBridge(db: db)
        await bridge.registerHandlers(on: router)
        let created = await router.dispatch(IPCRequestEnvelope(command: "project.create", projectId: "A", idempotencyKey: "create", jsonPayload: ["name": .string("A"), "type": .string(type)]))
        #expect(created.ok)
        try await db.execute("INSERT INTO buses VALUES('master-A','A',NULL,'{\"name\":\"Master\",\"type\":\"master\"}')")
        try await db.execute("INSERT INTO assets VALUES('asset-A','A',?,'qa-token','{\"path\":\"/qa/source.wav\",\"sampleRate\":48000}')", params: [.text(String(repeating: "a", count: 64))])
        for (id, role, locked) in [("lead", "lead_vocal", false), ("beat", "beat", false), ("backing", "backing_vocal", true)] {
            let document = try CanonicalJSON.serialize(["name": id, "role": role, "roleLocked": locked, "offsetFrames": 64, "gainDb": -3, "pan": 0.2, "analysis": ["role": ["role": role, "confidence": 0.5]]])
            try await db.execute("INSERT INTO tracks VALUES(?,'A','asset-A','master-A',?)", params: [.text(id), .text(document)])
        }
        try await db.executeBatch([
            ("INSERT INTO effects(id,project_id,target_track_id,document) VALUES('gain-A','A','lead',?)", [.text(#"{"effectType":"gain","mode":"manual","locked":true,"params":{"gain.db":-3}}"#)]),
            ("INSERT INTO routing_edges VALUES('route-A','A',?)", [.text(#"{"sourceId":"lead","destId":"master-A","type":"audio","gainDb":0,"prePost":"post","enabled":true}"#)]),
            ("INSERT INTO automation VALUES('lane-A','gain-A',?)", [.text(#"{"targetParam":"gain.db","points":[{"frame":0,"value":-3},{"frame":24000,"value":-3}],"smoothingMs":20}"#)])])
        let state = StudioUIState(), controller = StudioBackendController()
        try state.hydrateLiveProject(id: "A", name: "A", graphJSON: try await db.projectArchive(projectID: "A").json())
        let coordinator = try ProcessingExportCoordinator(db: db, bridge: bridge)
        controller.configureForTesting(router: router, db: db, projectID: "A", revision: 0, processingCoordinator: coordinator)
        let requests = Requests()
        await router.registerHandler(for: "processing.start") { request in
            await requests.record(request)
            // Record admission without running a renderer or creating a fake job.
            return .failure(requestId: request.requestId, code: "QA_STOP", messageKey: "processing.failed")
        }
        return (db, router, controller, state, requests)
    }

    private func intent(_ db: DatabaseStore, task: String = "mix_only") async throws -> JSONValue {
        var value = try await db.projectIntent(projectID: "A").intent.object!
        value["task"] = .string(task); value["intensity"] = .integer(27)
        return .object(value)
    }

    private func confirm(_ controller: StudioBackendController, _ state: StudioUIState, neutral: Bool = false, context: UUID? = nil) async throws {
        let id = try XCTUnwrap(context ?? state.liveRoleContext)
        await controller.handleUICommand("track.setRoles", extraPayload: ["roleConfirmation": id.uuidString,
            "roleConfirmationAttempt": (state.liveRoleAttempt ?? UUID()).uuidString, "neutral": String(neutral)], state: state)
    }

    @Test func testConfirmPreservesGraphAndResumesOnceWithNewRevisionAndOriginalIntent() async throws {
        let (db, _, controller, state, requests) = try await fixture()
        let originalIntent = try await intent(db)
        let before = try await db.projectArchive(projectID: "A")
        #expect(before.tables["effects"]?.count == 1 && before.tables["automation"]?.count == 1 && before.tables["routing_edges"]?.count == 1)
        let opened = try await controller.prepareRoleConfirmation(intent: originalIntent, profile: "balanced", state: state)
        #expect(opened); #expect(state.liveRoleOptions.count == 31)
        let context = try XCTUnwrap(state.liveRoleContext)
        state.liveRoleDraft["lead"] = "harmony"; state.liveRoleEdited.insert("lead")
        try await confirm(controller, state)
        try await confirm(controller, state, context: context)
        let after = try await db.projectArchive(projectID: "A")
        for table in before.tables.keys where table != "projects" && table != "tracks" {
            #expect(after.tables[table] == before.tables[table])
        }
        for row in try XCTUnwrap(after.tables["tracks"]) {
            let old = try XCTUnwrap(before.tables["tracks"]?.first { $0["id"] == row["id"] })
            #expect(row["asset_id"] == old["asset_id"]); #expect(row["bus_id"] == old["bus_id"])
            guard case .text(let raw) = row["document"], case .text(let previous) = old["document"] else { return XCTFail() }
            var doc = try JSONValue.decode(Data(raw.utf8)).object!, prior = try JSONValue.decode(Data(previous.utf8)).object!
            #expect(doc.removeValue(forKey: "roleLocked") == .bool(true))
            _ = prior.removeValue(forKey: "roleLocked"); _ = doc.removeValue(forKey: "role"); _ = prior.removeValue(forKey: "role")
            #expect(doc == prior)
        }
        let saved = try await db.query("SELECT id,json_extract(document,'$.role') FROM tracks ORDER BY id")
        #expect(saved == [[.text("backing"), .text("backing_vocal")], [.text("beat"), .text("beat")], [.text("lead"), .text("harmony")]])
        let calls = await requests.values
        #expect(calls.count == 1); #expect(calls.first?.expectedRevision == 1)
        #expect(calls.first?.jsonPayload?["intent"] == originalIntent)
        #expect(state.liveIntentDraftRevision == 1); #expect(state.activeDialog == nil)
        #expect(try await db.projectIntent(projectID: "A").revision == 1)
        #expect(try await db.query("PRAGMA integrity_check") == [[.text("ok")]])
        #expect(try await db.query("PRAGMA foreign_key_check").isEmpty)
        print("ROLE_LINKS_OK", (await db.dbURL).path, "resumeRevision", calls.first?.expectedRevision ?? -1)
    }

    @Test func testCancelAndNeutralRetainExplicitChoicesAndDoNotAskAgain() async throws {
        let (db, _, controller, state, requests) = try await fixture()
        let value = try await intent(db), before = try await db.projectArchive(projectID: "A").json()
        await controller.runMixAndMaster(state: state, intentJSON: try CanonicalJSON.serialize(value.foundation))
        #expect(state.toastMessage == nil)
        let cancelled = try XCTUnwrap(state.liveRoleContext)
        state.cancelRoleDraft()
        try await confirm(controller, state, context: cancelled)
        #expect(try await db.projectArchive(projectID: "A").json() == before)
        #expect(await requests.values.isEmpty)
        _ = try await controller.prepareRoleConfirmation(intent: value, profile: "balanced", state: state)
        state.liveRoleDraft["lead"] = "lead_vocal"; state.liveRoleEdited.insert("lead")
        try await confirm(controller, state, neutral: true)
        let roles = try await db.query("SELECT id,json_extract(document,'$.role'),json_extract(document,'$.roleLocked') FROM tracks ORDER BY id")
        #expect(roles == [[.text("backing"), .text("backing_vocal"), .int(1)], [.text("beat"), .text("other"), .int(1)], [.text("lead"), .text("lead_vocal"), .int(1)]])
        let reopened = try await controller.prepareRoleConfirmation(intent: value, profile: "balanced", state: state)
        #expect(!(reopened))
    }

    @Test func testStaleDeletedTrackPreservesValidDraftAndRequiresNewConfirmation() async throws {
        let (db, _, controller, state, requests) = try await fixture()
        let value = try await intent(db)
        _ = try await controller.prepareRoleConfirmation(intent: value, profile: "balanced", state: state)
        state.liveRoleDraft["lead"] = "harmony"; state.liveRoleEdited.insert("lead")
        _ = try await db.mutateProject(projectID: "A", expectedRevision: 0, statements: [("DELETE FROM tracks WHERE id='beat'", [])])
        try await confirm(controller, state)
        #expect(state.liveRoleMessage != nil); #expect(state.liveRoleDraft["lead"] == "harmony")
        #expect(state.liveRoleDraft["beat"] == nil); #expect(state.liveRoleRevision == 1)
        #expect(await requests.values.isEmpty)
        let locked = try await db.query("SELECT json_extract(document,'$.roleLocked') FROM tracks WHERE id='lead'")
        #expect(locked == [[.int(0)]])
        try await confirm(controller, state)
        #expect(try await db.projectIntent(projectID: "A").revision == 2)
        #expect(state.liveIntentDraftRevision == 2)
        let calls = await requests.values
        #expect(calls.count == 1); #expect(calls.first?.expectedRevision == 2)
    }

    @Test func testCommittedRefreshFailureRetriesOnlyRead() async throws {
        let (db, router, controller, state, requests) = try await fixture()
        let value = try await intent(db)
        _ = try await controller.prepareRoleConfirmation(intent: value, profile: "balanced", state: state)
        let context = try #require(state.liveRoleContext), stale = try #require(state.liveRoleAttempt)
        await router.registerHandler(for: "project.inspect") { request in .failure(requestId: request.requestId, code: "QA_READ", messageKey: "operation.failed") }
        try await confirm(controller, state)
        #expect(state.liveRoleCommitted); #expect(state.liveRoleMessage != nil)
        #expect(try await db.projectIntent(projectID: "A").revision == 1)
        #expect(await requests.values.isEmpty)
        await controller.handleUICommand("track.setRoles", extraPayload: ["roleConfirmation": context.uuidString,
            "roleConfirmationAttempt": stale.uuidString], state: state)
        #expect(state.liveRoleCommitted)
        #expect(await requests.values.isEmpty)
        await router.registerHandler(for: "project.inspect") { request in
            .success(requestId: request.requestId, result: ["revision": "1", "graphJson": try await db.projectArchive(projectID: "A").json()])
        }
        try await confirm(controller, state)
        #expect(try await db.projectIntent(projectID: "A").revision == 1)
        #expect(await requests.values.count == 1)
    }

    @Test func testConflictRefreshFailureRequiresReadOnlyReloadThenFreshConfirmation() async throws {
        let (db, router, controller, state, requests) = try await fixture()
        _ = try await controller.prepareRoleConfirmation(intent: intent(db), profile: "balanced", state: state)
        state.liveRoleDraft["lead"] = "harmony"; state.liveRoleEdited.insert("lead")
        let context = try #require(state.liveRoleContext), stale = try #require(state.liveRoleAttempt)
        _ = try await db.mutateProject(projectID: "A", expectedRevision: 0, statements: [
            ("UPDATE tracks SET document=json_set(document,'$.gainDb',-2) WHERE id='lead'", [])])
        await router.registerHandler(for: "project.inspect") { request in
            .failure(requestId: request.requestId, code: "QA_READ", messageKey: "operation.failed")
        }
        try await confirm(controller, state)
        #expect(state.liveRoleNeedsReload && !state.liveRoleCommitted)
        #expect(state.liveRoleDraft["lead"] == "harmony")
        await controller.handleUICommand("track.setRoles", extraPayload: ["roleConfirmation": context.uuidString,
            "roleConfirmationAttempt": stale.uuidString], state: state)
        #expect(try await db.projectIntent(projectID: "A").revision == 1)
        await router.registerHandler(for: "project.inspect") { request in
            .success(requestId: request.requestId, result: ["revision": String(try await db.projectIntent(projectID: "A").revision), "graphJson": try await db.projectArchive(projectID: "A").json()])
        }
        try await confirm(controller, state) // Reload is read-only.
        #expect(!state.liveRoleNeedsReload && !state.liveRoleCommitted)
        #expect(try await db.projectIntent(projectID: "A").revision == 1)
        #expect(await requests.values.isEmpty)
        #expect(state.liveRoleDraft["lead"] == "harmony")
        try await confirm(controller, state)
        #expect(try await db.projectIntent(projectID: "A").revision == 2)
        #expect(await requests.values.count == 1)
        #expect(try await db.query("SELECT json_extract(document,'$.gainDb') FROM tracks WHERE id='lead'") == [[.int(-2)]])
    }

    @Test func testTaskProjectAndConfirmedDuetBypassGate() async throws {
        for type in ["beat_vocal", "multitrack", "full_song"] {
            let (db, _, controller, state, _) = try await fixture(type: type)
            for task in ["master_only", "restore_only", "separate_only"] {
                let value = try await intent(db, task: task)
                #expect(!(try await controller.prepareRoleConfirmation(intent: value, profile: "balanced", state: state)))
            }
            if type != "beat_vocal" {
                let value = try await intent(db)
                #expect(!(try await controller.prepareRoleConfirmation(intent: value, profile: "balanced", state: state)))
            }
            try await db.execute("UPDATE tracks SET document=json_set(document,'$.role','lead_vocal','$.roleLocked',json('true'))")
            let value = try await intent(db)
            #expect(!(try await controller.prepareRoleConfirmation(intent: value, profile: "balanced", state: state)))
        }
    }

    @Test func testInvalidBatchIsAtomicAndDoesNotLaunchProcessing() async throws {
        let (db, router, _, _, requests) = try await fixture()
        let before = try await db.projectArchive(projectID: "A").json()
        let valid: JSONValue = .object(["trackId": .string("lead"), "role": .string("harmony")])
        for invalid: JSONValue in [
            .object(["trackId": .string("beat"), "role": .string("invalid")]),
            .object(["trackId": .string("foreign-id"), "role": .string("beat")]), valid
        ] {
            let response = await router.dispatch(IPCRequestEnvelope(command: "track.setRoles", projectId: "A", expectedRevision: 0,
                idempotencyKey: UUID().uuidString, jsonPayload: ["roles": .array([valid, invalid])]))
            #expect(!response.ok)
            #expect(try await db.projectArchive(projectID: "A").json() == before)
        }
        #expect(await requests.values.isEmpty)
    }

    @Test func testReanalysisAndNewSnapshotKeepConfirmedRolesAndFrozenHistory() async throws {
        let (db, router, controller, state, _) = try await fixture()
        let path = (await db.dbURL).deletingLastPathComponent().appendingPathComponent("source.wav")
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 1))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 24000))
        buffer.frameLength = 24000
        for frame in 0..<24000 { buffer.floatChannelData![0][frame] = 0.1 * sin(Float(frame) * 2 * .pi * 440 / 48000) }
        try AVAudioFile(forWriting: path, settings: format.settings).write(from: buffer)
        let sourceHash = try CanonicalJSON.sha256Hex(fileAt: path)
        let asset = try CanonicalJSON.serialize(["path": path.path, "sampleRate": 48000, "channels": 1, "frames": 24000])
        try await db.execute("UPDATE assets SET sha256=?, document=?", params: [.text(sourceHash), .text(asset)])
        let frozen = try ProjectSnapshot.build(archive: await db.projectArchive(projectID: "A"), intentJSON: nil)
        try await db.execute("INSERT INTO snapshots(hash,project_id,revision,document) VALUES(?,'A',0,?)", params: [.text(frozen.hash), .text(frozen.json)])
        let value = try await intent(db)
        _ = try await controller.prepareRoleConfirmation(intent: value, profile: "balanced", state: state)
        state.liveRoleDraft["lead"] = "harmony"; state.liveRoleEdited.insert("lead")
        try await confirm(controller, state, neutral: true)
        let roles = try await db.query("SELECT id,json_extract(document,'$.role'),json_extract(document,'$.roleLocked') FROM tracks ORDER BY id")
        let bridge = AudioEngineBridge(db: db)
        await bridge.registerHandlers(on: router)
        let analyzed = await router.dispatch(IPCRequestEnvelope(command: "analysis.run", projectId: "A", expectedRevision: 1, idempotencyKey: UUID().uuidString))
        #expect(analyzed.ok)
        #expect(try await db.query("SELECT id,json_extract(document,'$.role'),json_extract(document,'$.roleLocked') FROM tracks ORDER BY id") == roles)
        let current = try ProjectSnapshot.build(archive: await db.projectArchive(projectID: "A"), intentJSON: nil)
        let lead = try JSONValue.decode(Data(current.json.utf8))["tracks"]?.array?.first { $0["id"] == .string("lead") }
        #expect(lead?["role"] == .string("harmony") && lead?["roleLocked"] == .bool(true))
        #expect(try await db.query("SELECT document FROM snapshots WHERE hash=?", params: [.text(frozen.hash)]) == [[.text(frozen.json)]])
        #expect(try CanonicalJSON.sha256Hex(fileAt: path) == sourceHash)
        #expect(try await db.query("PRAGMA integrity_check") == [[.text("ok")]])
        #expect(try await db.query("PRAGMA foreign_key_check").isEmpty)
        await bridge.stopWorker()
    }

    @Test func testChangedIntentDoesNotResumeAndProjectSwitchDropsOldAction() async throws {
        let (db, router, controller, state, requests) = try await fixture()
        let value = try await intent(db)
        _ = try await controller.prepareRoleConfirmation(intent: value, profile: "balanced", state: state)
        let oldContext = try XCTUnwrap(state.liveRoleContext)
        _ = try await db.mutateProject(projectID: "A", expectedRevision: 0, statements: [
            ("UPDATE projects SET document=json_set(document,'$.intent.intensity',31) WHERE id='A'", [])])
        try await confirm(controller, state)
        try await confirm(controller, state)
        #expect(state.liveRoleCommitted && state.liveRoleMessage != nil)
        #expect(await requests.values.isEmpty)
        #expect(state.liveRoleDraft["lead"] == "lead_vocal")
        controller.configureForTesting(router: router, db: db, projectID: "B", revision: 0)
        try await confirm(controller, state, context: oldContext)
        #expect(await requests.values.isEmpty)
        #expect(try await db.projectIntent(projectID: "A").revision == 2)
    }
}
#endif
