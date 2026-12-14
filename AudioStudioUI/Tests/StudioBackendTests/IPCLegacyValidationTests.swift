import Foundation
import XCTest
import StudioFixtures
@testable import StudioBackend

@MainActor
final class IPCLegacyValidationTests: XCTestCase {
    private func fixture() async throws -> IPCCommandRouter {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("LegacyIPCQA-\(UUID().uuidString)")
        let db = try DatabaseStore(dbURL: root.appendingPathComponent("studio.sqlite"))
        let router = try IPCCommandRouter(db: db, backupDirectory: root.appendingPathComponent("backup"))
        for command in await router.knownCommands {
            await router.registerHandler(for: command) { request in .success(requestId: request.requestId, result: ["handlerCalled": "true"]) }
        }
        return router
    }

    func testAll144LegacyCommandsRejectUnknownPropertiesBeforeCallingHandlers() async throws {
        let router = try await fixture()
        var bypasses: [String] = []
        let commands = await router.knownCommands
        XCTAssertEqual(commands.count, 144)
        for command in commands.sorted() {
            let response = await router.dispatch(IPCRequestEnvelope(command: command, projectId: "QA", expectedRevision: 0, idempotencyKey: "bad-" + command, payload: ["__unknown": "must never reach a handler"]))
            if response.ok || response.result?["handlerCalled"] == "true" { bypasses.append(command) }
        }
        XCTAssertEqual(bypasses, [], "Legacy payload bypasses schema: \(bypasses)")
    }

    func testAllRequiredLegacyCommandsRequireIdempotencyKeys() async throws {
        let router = try await fixture()
        let root = try JSONValue.decode(Data(contentsOf: RegistryLoader.locateRepoRoot().appendingPathComponent("contracts/ipc_commands.json")))
        let commands = (root["commands"]?.object ?? [:]).filter { $0.value["idempotency"] == .string("required") }.keys.sorted()
        XCTAssertEqual(commands.count, 108)
        var bypasses: [String] = []
        for command in commands {
            let response = await router.dispatch(IPCRequestEnvelope(command: command, projectId: "QA", expectedRevision: 0))
            if response.error?.messageKey != "ipc.idempotencyRequired" { bypasses.append(command) }
        }
        XCTAssertEqual(bypasses, [], "Legacy requests missing a required idempotency key: \(bypasses)")
    }

    func testValidStringPayloadStillWorksAndWrongNumericTypeIsRejected() async throws {
        let router = try await fixture()
        let rename = await router.dispatch(IPCRequestEnvelope(command: "project.rename", projectId: "QA", expectedRevision: 0, idempotencyKey: "valid-rename", payload: ["name": "Renamed"]))
        XCTAssertTrue(rename.ok)
        let pause = await router.dispatch(IPCRequestEnvelope(command: "playback.pause"))
        XCTAssertTrue(pause.ok)
        let malformed = await router.dispatch(IPCRequestEnvelope(command: "track.setGain", projectId: "QA", expectedRevision: 0, idempotencyKey: "bad-number", payload: ["trackId": "track", "gainDb": "NaN"]))
        XCTAssertFalse(malformed.ok)
    }
}
