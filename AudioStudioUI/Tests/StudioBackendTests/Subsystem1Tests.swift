import XCTest
import Foundation
@testable import StudioBackend
@testable import StudioDesignSystem
@testable import StudioFixtures

final class Subsystem1Tests: XCTestCase {
    private var tempDir: URL!

    override func setUp() async throws {
        try await super.setUp()
        tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("AutoMixBackendTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: tempDir)
        try await super.tearDown()
    }

    func testSQLiteV1ToV2MigrationCASAndTriggers() async throws {
        let dbURL = tempDir.appendingPathComponent("studio.sqlite")
        let db = try DatabaseStore(dbURL: dbURL)
        let ver = try await db.schemaVersion()
        XCTAssertEqual(ver, 2)

        let router = try IPCCommandRouter(db: db, backupDirectory: tempDir.appendingPathComponent("backups"))
        let cmdCount = await router.knownCommands.count
        XCTAssertEqual(cmdCount, 144)

        // Create project + CAS update + CAS conflict
        let createResp = await router.dispatch(IPCRequestEnvelope(command: "project.create", projectId: "proj-1", idempotencyKey: UUID().uuidString, jsonPayload: ["name": .string("Summer Night"), "type": .string("beat_vocal")]))
        XCTAssertTrue(createResp.ok)

        let saveOK = await router.dispatch(IPCRequestEnvelope(command: "project.rename", projectId: "proj-1", expectedRevision: 0, idempotencyKey: UUID().uuidString, jsonPayload: ["name": .string("Summer Night v2")]))
        XCTAssertTrue(saveOK.ok)
        XCTAssertEqual(saveOK.result?["revision"], "1")

        let saveConflict = await router.dispatch(IPCRequestEnvelope(command: "project.rename", projectId: "proj-1", expectedRevision: 0, idempotencyKey: UUID().uuidString, jsonPayload: ["name": .string("Stale")]))
        XCTAssertFalse(saveConflict.ok)

        // Verify V2 trigger blocks fingerprint mismatch on plugin_active_profiles
        let fpA = String(repeating: "a", count: 64)
        let fpB = String(repeating: "b", count: 64)
        let envHash = String(repeating: "c", count: 64)
        let profHash = String(repeating: "d", count: 64)

        try await db.execute("INSERT INTO plugin_catalog VALUES('cat-1','vst3:test','VST3','test','{}');")
        try await db.execute("INSERT INTO plugin_installations VALUES('inst-1','cat-1','tok-1',?,'present','unverified','auto','unscanned',0,0,'{}');", params: [.text(fpA)])
        try await db.execute("INSERT INTO plugin_profiles VALUES('prof-1','inst-1',?,?,?,'2026-12-09T00:00:00Z','{}');", params: [.text(fpB), .text(envHash), .text(profHash)])

        do {
            try await db.execute("INSERT INTO plugin_active_profiles VALUES('inst-1','prof-1');")
            XCTFail("Expected trigger to block mismatched fingerprint")
        } catch {
            // Expected trigger abort
        }
    }

    func testCanonicalJSONMatchesPythonP73() throws {
        let obj: [String: Any] = [
            "b": 1.5,
            "a": -0.0,
            "nested": ["z": "Tiếng Việt", "m": [1, 2, 3]]
        ]
        let swiftJSON = try CanonicalJSON.serialize(obj)
        let swiftHash = try CanonicalJSON.sha256Hex(of: obj)

        let repoRoot = RegistryLoader.locateRepoRoot()
        let pyExe = repoRoot.appendingPathComponent("AudioEngine/.venv/bin/python")
        let proc = Process()
        proc.executableURL = pyExe
        proc.currentDirectoryURL = repoRoot
        proc.arguments = [
            "-c",
            "from AudioEngine.canonical_json import canonical_dumps, canonical_sha256; " +
            "v={'b':1.5,'a':-0.0,'nested':{'z':'Ti\\u1ebfng Vi\\u1ec7t','m':[1,2,3]}}; " +
            "print(canonical_dumps(v)); print(canonical_sha256(v))"
        ]
        let pipe = Pipe()
        proc.standardOutput = pipe
        try proc.run()
        proc.waitUntilExit()
        XCTAssertEqual(proc.terminationStatus, 0)
        let lines = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)!
            .split(separator: "\n").map(String.init)
        XCTAssertEqual(lines.count, 2)
        XCTAssertEqual(swiftJSON, lines[0])
        XCTAssertEqual(swiftHash, lines[1])
    }

    func testPresetIsolationBackupRestoreAndCachePins() async throws {
        let dbURL = tempDir.appendingPathComponent("studio.sqlite")
        let db = try DatabaseStore(dbURL: dbURL)
        let router = try IPCCommandRouter(db: db, backupDirectory: tempDir.appendingPathComponent("backups"))

        // Preset conflict & non-inheritance of consent
        let pSave = await router.dispatch(IPCRequestEnvelope(command: "preset.save", idempotencyKey: UUID().uuidString, jsonPayload: ["name": .string("Vocal Clean"), "intent": try BackendTestFixtures.renderIntent()]))
        XCTAssertTrue(pSave.ok)
        let pConflict = await router.dispatch(IPCRequestEnvelope(command: "preset.save", idempotencyKey: UUID().uuidString, jsonPayload: ["name": .string("vocal clean"), "intent": try BackendTestFixtures.renderIntent()]))
        XCTAssertFalse(pConflict.ok)
        let presetProject=await router.dispatch(IPCRequestEnvelope(command: "project.create", projectId: "preset-target", idempotencyKey: UUID().uuidString, jsonPayload: ["name": .string("Preset target"), "type": .string("beat_vocal")]))
        XCTAssertTrue(presetProject.ok)
        let pApply = await router.dispatch(IPCRequestEnvelope(command: "preset.apply", projectId: "preset-target", expectedRevision: 0, idempotencyKey: UUID().uuidString, jsonPayload: ["presetId": .string(try XCTUnwrap(pSave.result?["id"]))]))
        XCTAssertTrue(pApply.ok)
        XCTAssertEqual(pApply.result?["consentInherited"], "false")
        XCTAssertEqual(pApply.result?["revision"],"1")

        // Backup & restore creates new revision
        _ = await router.dispatch(IPCRequestEnvelope(command: "project.create", projectId: "proj-bak", idempotencyKey: UUID().uuidString, jsonPayload: ["name": .string("Original"), "type": .string("beat_vocal")]))
        let bakResp = await router.dispatch(IPCRequestEnvelope(command: "project.backup", projectId: "proj-bak", idempotencyKey: UUID().uuidString, jsonPayload: ["projectId": .string("proj-bak")]))
        XCTAssertTrue(bakResp.ok)
        let bakPath = try XCTUnwrap(bakResp.result?["backupPath"])
        let restoreRequest = try await BackendTestFixtures.reviewedBackupRestore(router: router, projectID: "proj-bak", revision: 0, backupURL: URL(fileURLWithPath: bakPath))
        let restoreResp = await router.dispatch(restoreRequest)
        XCTAssertTrue(restoreResp.ok)
        XCTAssertEqual(restoreResp.result?["revision"], "1")

        // Cache cleanup protects plugin_saved_pins
        try await db.execute("INSERT INTO artifacts VALUES('art-pin','h1','pins/s1.bin','cache',1024,'ready');")
        try await db.execute("INSERT INTO artifacts VALUES('art-tmp','h2','cache/c1.bin','cache',2048,'ready');")
        try await db.execute("INSERT INTO cache_entries VALUES('k-pin','art-pin',datetime('now'),0,'{}');")
        try await db.execute("INSERT INTO cache_entries VALUES('k-tmp','art-tmp',datetime('now'),0,'{}');")
        try await db.execute("INSERT INTO plugin_catalog VALUES('cat-p','vst3:p','VST3','p','{}');")
        let fp = String(repeating: "e", count: 64)
        try await db.execute("INSERT INTO plugin_installations VALUES('inst-p','cat-p','tok-p',?,'present','manual','manual_only','completed',0,0,'{}');", params: [.text(fp)])
        try await db.execute("INSERT INTO plugin_saved_pins VALUES('preset','p1','fx-1','inst-p',NULL,'art-pin','{}');")

        let cacheFile = (await db.dbURL).deletingLastPathComponent().appendingPathComponent("artifacts/cache/c1.bin")
        try FileManager.default.createDirectory(at:cacheFile.deletingLastPathComponent(),withIntermediateDirectories:true)
        try Data(repeating:0,count:2048).write(to:cacheFile)
        let confirmation = await router.securityStore.registerConfirmation(action: "storage.clearCache", entityID: "cache", contentHash: "clearCache")
        let clearResp = await router.dispatch(IPCRequestEnvelope(command: "storage.clearCache", idempotencyKey: UUID().uuidString, jsonPayload: ["confirmationToken": .string(confirmation)]))
        XCTAssertTrue(clearResp.ok)
        XCTAssertEqual(clearResp.result?["removed"], "1")
        XCTAssertEqual(clearResp.result?["freedBytes"], "2048")
    }

    @MainActor
    func testNotificationDedupSeverityAndDiagnosticsRedaction() async throws {
        let engine = NotificationEngine()
        _ = engine.emit(code: "JOB_PROGRESS", scopeKey: "j1", variables: ["percent": "20"])
        _ = engine.emit(code: "JOB_PROGRESS", scopeKey: "j1", variables: ["percent": "60"])
        _ = engine.emit(code: "EXPORT_FAILED", scopeKey: "e1", variables: ["path": "/tmp/x"])
        let toasts = engine.visibleToasts()
        XCTAssertEqual(toasts.count, 2) // JOB_PROGRESS deduplicated
        XCTAssertEqual(toasts.first?.code, "EXPORT_FAILED") // error sorts ahead of info

        let fsm = try StateMachineEngine()
        try fsm.validatePluginJobTransition(from: "queued", to: "running")
        XCTAssertThrowsError(try fsm.validatePluginJobTransition(from: "succeeded", to: "running"))

        let redacted = DiagnosticsExporter.redactPersonalPaths("Error at /Users/sample-user/Music/test.wav")
        XCTAssertFalse(redacted.contains("sample-user"))
        XCTAssertTrue(redacted.contains("/Users/<redacted>/Music/test.wav"))
    }
}
