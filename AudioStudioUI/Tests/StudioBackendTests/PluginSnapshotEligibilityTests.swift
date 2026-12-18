import Foundation
import XCTest
import StudioFixtures
@testable import StudioBackend

@MainActor
final class PluginSnapshotEligibilityTests: XCTestCase {
    private func fixture(active: Bool = true, environmentMatches: Bool = true, contextRate: Int = 48000) async throws -> (DatabaseStore, URL) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("PluginEligibilityQA-\(UUID().uuidString)")
        let db = try DatabaseStore(dbURL: root.appendingPathComponent("studio.sqlite"))
        let router = try IPCCommandRouter(db: db, backupDirectory: root.appendingPathComponent("backup"))
        let created = await router.dispatch(IPCRequestEnvelope(command: "project.create", projectId: "A", idempotencyKey: UUID().uuidString, jsonPayload: ["name": .string("QA"), "type": .string("beat_vocal")]))
        XCTAssertTrue(created.ok)
        let fingerprint = String(repeating: "c", count: 64), environment = String(repeating: "d", count: 64)
        let state = Data("QA state".utf8), stateHash = CanonicalJSON.sha256Hex(data: Data("QA state".utf8))
        let artifacts = root.appendingPathComponent("artifacts")
        try FileManager.default.createDirectory(at: artifacts, withIntermediateDirectories: true)
        try state.write(to: artifacts.appendingPathComponent("state.bin"))
        var profile: [String: JSONValue] = ["profileId": .string("profile"), "installationId": .string("installation"), "fingerprint": .string(fingerprint), "environmentHash": .string(environment),
            "capabilities": .array([.object(["capabilityId": .string("cap"), "state": .string("verified"), "baseline": .object(["stateArtifactId": .string("state"), "stateHash": .string(stateHash)]),
                "contexts": .array([.object(["sampleRate": .integer(Int64(contextRate)), "channels": .integer(2), "mainInputChannels": .integer(2), "outputChannels": .integer(2), "sidechain": .bool(false), "processingMode": .string("offline")])])])])]
        let profileHash = try CanonicalJSON.sha256Hex(of: JSONValue.object(profile).foundation)
        profile["profileHash"] = .string(profileHash)
        let pin: JSONValue = .object(["pluginId": .string("plugin"), "installationId": .string("installation"), "fingerprint": .string(fingerprint),
            "environmentHash": .string(environmentMatches ? environment : String(repeating: "e", count: 64)), "format": .string("VST3"),
            "profileId": .string("profile"), "profileHash": .string(profileHash), "capabilityId": .string("cap"), "stateArtifactId": .string("state"), "stateHash": .string(stateHash)])
        let effect = try CanonicalJSON.serialize(JSONValue.object(["type": .string("external_plugin"), "mode": .string("auto"), "pluginPin": pin]).foundation)
        try await db.executeBatch([
            ("INSERT INTO buses VALUES('master','A',NULL,'{}')", []),
            ("INSERT INTO assets VALUES('asset','A',?,'qa-source',?)", [.text(String(repeating: "a", count: 64)), .text(#"{"path":"/private/tmp/qa-source.wav","sampleRate":48000,"channels":2,"frames":12000,"durationSec":0.25}"#)]),
            ("INSERT INTO tracks VALUES('track','A','asset','master','{\"role\":\"other\"}')", []),
            ("INSERT INTO effects VALUES('effect','A',NULL,'master',?)", [.text(effect)]),
            ("INSERT INTO artifacts VALUES('state',?,'state.bin','plugin_state',?,'ready')", [.text(stateHash), .int(Int64(state.count))]),
            ("INSERT INTO plugin_catalog VALUES('plugin','qa','VST3','qa','{}')", []),
            ("INSERT INTO plugin_installations VALUES('installation','plugin','qa',?,'present','auto','auto','completed',0,0,'{}')", [.text(fingerprint)]),
            ("INSERT INTO plugin_profiles VALUES('profile','installation',?,?,?,'2026-12-11',?)", [.text(fingerprint), .text(environment), .text(profileHash), .text(try CanonicalJSON.serialize(JSONValue.object(profile).foundation))]),
            ("INSERT INTO plugin_effect_pins VALUES('effect','installation','profile','state','{}')", [])
        ])
        if active { try await db.execute("INSERT INTO plugin_active_profiles VALUES('installation','profile')") }
        return (db, artifacts)
    }

    func testA04AutoSnapshotRequiresCurrentProfileEnvironmentAndProcessingContext() async throws {
        for (active, env, rate) in [(false, true, 48000), (true, false, 48000), (true, true, 44100)] {
            let (db, root) = try await fixture(active: active, environmentMatches: env, contextRate: rate)
            let archive = try await db.projectArchive(projectID: "A")
            let context = try await db.snapshotPluginContextAndModels(projectID: "A").pluginContext
            XCTAssertThrowsError(try ProjectSnapshot.build(archive: archive, intentJSON: nil, pluginContext: context, artifactsRoot: root)) { error in
                guard case DatabaseError.invalidMutation(let key) = error else { return XCTFail("Unexpected failure: \(error)") }
                XCTAssertTrue(["plugin.autoProfileUnavailable", "plugin.contextNotVerified"].contains(key), key)
            }
        }
    }

    func testA04ValidProfileLinksBuildButDisabledAutoDoesNotRequireEligibility() async throws {
        let (db, root) = try await fixture()
        let archive = try await db.projectArchive(projectID: "A")
        let context = try await db.snapshotPluginContextAndModels(projectID: "A").pluginContext
        XCTAssertNoThrow(try ProjectSnapshot.build(archive: archive, intentJSON: nil, pluginContext: context, artifactsRoot: root))
        try await db.execute("DELETE FROM plugin_active_profiles")
        try await db.execute("UPDATE plugin_settings SET document=json_set(document,'$.enabled',json('false')) WHERE key='global'")
        let disabled = try await db.snapshotPluginContextAndModels(projectID: "A").pluginContext
        XCTAssertNoThrow(try ProjectSnapshot.build(archive: archive, intentJSON: nil, pluginContext: disabled, artifactsRoot: root))
    }
}

extension PluginSnapshotEligibilityTests {
    func testR09ReplacementKeepsTypedAndJSONPinsConsistentAndRollsBackInvalidCapability() async throws {
        for capability in ["cap","unverified"] {
            let (db,root) = try await fixture()
            let router = try IPCCommandRouter(db:db,backupDirectory:root.appendingPathComponent("backups"))
            let coordinator = PluginCoordinator(db:db,bridge:AudioEngineBridge(db:db));await coordinator.registerHandlers(on:router)
            let before = try await db.query("SELECT profile_id,state_artifact_id,document FROM plugin_effect_pins WHERE effect_id='effect'")
            let response = await router.dispatch(IPCRequestEnvelope(command:"plugin.replaceEffect",projectId:"A",expectedRevision:0,idempotencyKey:"replace",jsonPayload:["effectId":.string("effect"),"installationId":.string("installation"),"capabilityId":.string(capability),"confirmationToken":.null]))
            let rows = try await db.query("SELECT profile_id,state_artifact_id,document FROM plugin_effect_pins WHERE effect_id='effect'")
            if capability == "unverified" {
                XCTAssertFalse(response.ok);XCTAssertEqual(rows,before)
            } else {
                XCTAssertTrue(response.ok,response.error?.messageKey ?? "")
                XCTAssertEqual(rows[0][0],.text("profile"));XCTAssertEqual(rows[0][1],.text("state"))
                guard case .text(let raw) = rows[0][2] else { return XCTFail("missing pin") }
                let pin = try JSONValue.decode(Data(raw.utf8))
                XCTAssertEqual(pin["profileId"],.string("profile"));XCTAssertEqual(pin["stateArtifactId"],.string("state"));XCTAssertEqual(pin["capabilityId"],.string("cap"))
                let effectRows = try await db.query("SELECT document FROM effects WHERE id='effect'")
                guard case .text(let effect) = effectRows[0][0] else { return XCTFail("missing effect") }
                let effectPin = try JSONValue.decode(Data(effect.utf8))["pluginPin"]
                for key in ["profileId","profileHash","capabilityId","stateArtifactId","stateHash","installationId"] { XCTAssertEqual(effectPin?[key],pin[key]) }
            }
        }
    }
}
