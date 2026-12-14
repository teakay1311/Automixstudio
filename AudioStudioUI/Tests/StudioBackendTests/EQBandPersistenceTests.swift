import Foundation
import XCTest
@testable import StudioBackend

@MainActor
final class EQBandPersistenceTests: XCTestCase {
    private func fixture(locked: Bool = false) async throws -> (DatabaseStore, IPCCommandRouter) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("EQBandQA-\(UUID().uuidString)")
        let db = try DatabaseStore(dbURL: root.appendingPathComponent("studio.sqlite"))
        let router = try IPCCommandRouter(db: db, backupDirectory: root.appendingPathComponent("backup"))
        let created = await router.dispatch(IPCRequestEnvelope(command: "project.create", projectId: "A", idempotencyKey: UUID().uuidString, jsonPayload: ["name": .string("QA"), "type": .string("beat_vocal")]))
        XCTAssertTrue(created.ok)
        try await db.execute("INSERT INTO buses VALUES('master','A',NULL,'{}')")
        let doc = #"{"type":"parametric_eq","mode":"manual","params":{"parametric_eq.gain":0},"bands":[{"id":"one","locked":LOCKED,"params":{"parametric_eq.frequency":320,"parametric_eq.gain":-2}},{"id":"two","params":{"parametric_eq.frequency":2000,"parametric_eq.gain":1}}]}"#.replacingOccurrences(of: "LOCKED", with: locked ? "true" : "false")
        try await db.execute("INSERT INTO effects VALUES('eq','A',NULL,'master',?)", params: [.text(doc)])
        await AudioEngineBridge(db: db).registerHandlers(on: router)
        return (db, router)
    }

    func testD23SavingBandChangesOnlyItsStableIDAndReplays() async throws {
        let (db, router) = try await fixture()
        let request = IPCRequestEnvelope(command: "effect.setParams", projectId: "A", expectedRevision: 0, idempotencyKey: "save-band", jsonPayload: ["effectId": .string("eq"), "bandId": .string("one"), "params": .object(["parametric_eq.frequency": .integer(800)])])
        let result = await router.dispatch(request)
        XCTAssertTrue(result.ok, result.error?.messageKey ?? "")
        let replay = await router.dispatch(request)
        XCTAssertTrue(replay.ok)
        let values = try await db.query("SELECT json_extract(document,'$.bands[0].params.\"parametric_eq.frequency\"'),json_extract(document,'$.bands[1].params.\"parametric_eq.frequency\"'),json_extract(document,'$.params.\"parametric_eq.gain\"') FROM effects WHERE id='eq'")
        XCTAssertEqual(values.first, [.int(800), .int(2000), .int(0)])
        let revisions = try await db.query("SELECT revision,json_extract(document,'$.renderStale') FROM projects WHERE id='A'")
        XCTAssertEqual(revisions.first, [.int(1), .int(1)])
    }

    func testD23MissingOrLockedBandCannotChangeGlobalEQ() async throws {
        for (locked, id) in [(true, "one"), (false, "deleted")] {
            let (db, router) = try await fixture(locked: locked)
            let result = await router.dispatch(IPCRequestEnvelope(command: "effect.setParams", projectId: "A", expectedRevision: 0, idempotencyKey: "blocked-band", jsonPayload: ["effectId": .string("eq"), "bandId": .string(id), "params": .object(["parametric_eq.gain": .integer(-10)])]))
            XCTAssertFalse(result.ok)
            let revision = try await db.query("SELECT revision FROM projects WHERE id='A'")
            XCTAssertEqual(revision.first, [.int(0)])
        }
    }
}
