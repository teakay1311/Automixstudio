import Foundation
import XCTest
@testable import AudioStudioApp
import StudioBackend
import StudioFixtures
import StudioDesignSystem

@MainActor
final class ResidualImportReviewTests: XCTestCase {
    private func exercise(language: StudioLanguage, mappedControl: Bool) async throws {
        let base = URL(fileURLWithPath: ProcessInfo.processInfo.environment["AUTOMIX_QA_ROOT"]!)
        let root = base.appendingPathComponent("import-review-\(UUID().uuidString)")
        let db = try DatabaseStore(dbURL: root.appendingPathComponent("studio.sqlite"))
        let router = try IPCCommandRouter(db: db, backupDirectory: root.appendingPathComponent("backups"))
        let created = await router.dispatch(IPCRequestEnvelope(command: "project.create", projectId: "A", idempotencyKey: "create", jsonPayload: ["name": .string("A"), "type": .string("multitrack")]))
        XCTAssertTrue(created.ok)
        try await db.execute("INSERT INTO buses VALUES('master-A','A',NULL,'{\"name\":\"Master\",\"kind\":\"master\"}')")
        try await db.execute("INSERT INTO assets VALUES('asset-A','A',?,'qa-token',?)", params: [.text(String(repeating: "a", count: 64)), .text("{\"path\":\"/qa/retained.wav\",\"sampleRate\":48000}")])
        try await db.execute("INSERT INTO tracks VALUES('track-A','A','asset-A','master-A','{\"name\":\"Retained\"}')")
        let state = StudioUIState(), controller = StudioBackendController()
        let graph = try await db.projectArchive(projectID: "A").json()
        try state.hydrateLiveProject(id: "A", name: "A", graphJSON: graph)
        _ = try XCTUnwrap(state.liveTracks.first)
        state.language = language
        controller.configureForTesting(router: router, db: db, projectID: "A", revision: 0)
        let bridge = AudioEngineBridge(db: db)
        await bridge.registerHandlers(on: router)
        if mappedControl {
            await router.registerHandler(for: "asset.import") { request in
                .success(requestId: request.requestId, result: ["revision": "0", "importedCount": "0", "filesJson": "[{\"status\":\"failed\",\"error\":\"asset.import.failed\"}]"])
            }
        }
        let source = root.appendingPathComponent("removed-before-import.wav")
        XCTAssertFalse(FileManager.default.fileExists(atPath: source.path))
        controller.handleDroppedFiles([source], state: state)
        await controller.waitForPendingMutationsForTesting()
        let actual = try XCTUnwrap(state.toastMessage)
        print("REVIEW_IMPORT_ERROR", mappedControl ? "MAPPED_CONTROL" : "REAL_MISSING_SOURCE", language.rawValue, "MESSAGE", actual, "DB_PATH", root.path)
        XCTAssertTrue(state.modelToastIsError)
        XCTAssertTrue(actual.contains("removed-before-import.wav"))
        XCTAssertFalse(actual.contains("asset.permissionRequired"), "The real backend permission/source error must be human-readable in the import summary")
        if mappedControl { XCTAssertFalse(actual.contains("asset.import.failed")) }
        XCTAssertEqual(state.liveTracks.map(\.id), ["track-A"])
        let after = try await db.projectArchive(projectID: "A").json()
        XCTAssertEqual(after, graph)
        let integrity = try await db.query("PRAGMA integrity_check"), fk = try await db.query("PRAGMA foreign_key_check")
        XCTAssertEqual(integrity, [[.text("ok")]]); XCTAssertTrue(fk.isEmpty)
    }

    func testRealImportMissingSourceDoesNotExposeRawKey() async throws {
        for language in [StudioLanguage.vi, .en] { try await exercise(language: language, mappedControl: false) }
    }
    func testMappedFallbackControlRetainsReadableErrorAndLinkedData() async throws {
        for language in [StudioLanguage.vi, .en] { try await exercise(language: language, mappedControl: true) }
    }
}
