import Foundation
import Testing
@testable import StudioBackend
import StudioFixtures

@Suite("Subsystem 5 — PluginWorker, V2 Triggers & 144/144 IPC Commands")
struct Subsystem5Tests {
    @Test func testAll144IPCCommandsRegisteredAndPluginLifecycle() async throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("s5-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let db = try DatabaseStore(dbURL: tmp.appendingPathComponent("studio.sqlite"))
        let router = try IPCCommandRouter(db: db, backupDirectory: tmp.appendingPathComponent("backups"))
        let player = await MainActor.run { AudioPlayerService() }
        let resMgr = ResourceManager()
        let fsm = try StateMachineEngine()
        let queueMgr = QueueManager(db: db, resourceManager: resMgr, fsm: fsm)
        let bridge = AudioEngineBridge(db: db)
        let proc = try ProcessingExportCoordinator(db: db, bridge: bridge)
        let models = ModelManager(db: db, bridge: bridge)
        let plugins = PluginCoordinator(db: db, bridge: bridge)

        await queueMgr.registerPlaybackAndQueueHandlers(on: router, player: player)
        await bridge.registerHandlers(on: router)
        await proc.registerHandlers(on: router)
        await models.registerHandlers(on: router)
        await plugins.registerHandlers(on: router)

        let knownCount = await router.knownCommands.count
        let subCount = await router.registeredSubsystemCommands().count
        #expect(knownCount == 144)
        #expect(subCount == 100) // 13 S2 + 24 S3 + 27 S4 + 36 S5 + 44 core in switch = 144/144

        // Discovery consent + discover + list
        let consent = await router.dispatch(try await BackendTestFixtures.pluginSettingsRequest(router: router, command: "plugin.setDiscoveryConsent", values: ["allowed": .bool(true)]))
        #expect(consent.ok)

        let disc = await router.dispatch(IPCRequestEnvelope(command: "plugin.discover", idempotencyKey: UUID().uuidString, jsonPayload: [:]))
        #expect(disc.ok)

        let list = await router.dispatch(IPCRequestEnvelope(command: "plugin.list", jsonPayload: ["query": .string(""), "filter": .string("all"), "cursor": .null, "limit": .integer(200)]))
        #expect(list.ok)

        // V2 SQLite trigger test: plugin_active_fingerprint_guard rejects mismatched fingerprint
        let fakePluginId = "plg-trigger-test"
        let fakeInstId = "inst-trigger-test"
        let fpA = String(repeating: "a", count: 64)
        let fpB = String(repeating: "b", count: 64)
        let envHash = String(repeating: "e", count: 64)
        let profHash = String(repeating: "p", count: 64)

        try await db.execute(
            "INSERT INTO plugin_catalog(plugin_id, identity_key, format, native_id, document) VALUES (?, ?, 'VST3', '/tmp/a.vst3', '{}')",
            params: [.text(fakePluginId), .text("VST3:trigger")]
        )
        try await db.execute(
            "INSERT INTO plugin_installations(installation_id, plugin_id, locator_token, fingerprint, availability, support, policy, scan_state, quarantined, revision, document) VALUES (?, ?, '/tmp/a.vst3', ?, 'present', 'manual', 'manual_only', 'completed', 0, 0, '{}')",
            params: [.text(fakeInstId), .text(fakePluginId), .text(fpA)]
        )
        try await db.execute(
            "INSERT INTO plugin_profiles(profile_id, installation_id, fingerprint, environment_hash, profile_hash, created_at, document) VALUES ('prof-mismatch', ?, ?, ?, ?, '2026-01-01T00:00:00Z', '{}')",
            params: [.text(fakeInstId), .text(fpB), .text(envHash), .text(profHash)]
        )
        await #expect(throws: Error.self) {
            try await db.execute(
                "INSERT INTO plugin_active_profiles(installation_id, profile_id) VALUES (?, 'prof-mismatch')",
                params: [.text(fakeInstId)]
            )
        }

        await bridge.stopWorker()
    }
}
