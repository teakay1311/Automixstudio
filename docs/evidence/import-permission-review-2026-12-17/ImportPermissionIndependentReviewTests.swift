import Foundation
import XCTest
@testable import AudioStudioApp
import StudioBackend
import StudioFixtures
import StudioDesignSystem

@MainActor
final class ImportPermissionIndependentReviewTests: XCTestCase {
    private func fixture() async throws -> (DatabaseStore, IPCCommandRouter, StudioBackendController, StudioUIState, URL) {
        let root = URL(fileURLWithPath: ProcessInfo.processInfo.environment["AUTOMIX_QA_ROOT"]!)
            .appendingPathComponent("independent-permission-\(UUID().uuidString)")
        let db = try DatabaseStore(dbURL: root.appendingPathComponent("studio.sqlite"))
        let router = try IPCCommandRouter(db: db, backupDirectory: root.appendingPathComponent("backups"))
        let created = await router.dispatch(IPCRequestEnvelope(command: "project.create", projectId: "review", idempotencyKey: "create-review", jsonPayload: ["name": .string("Review"), "type": .string("multitrack")]))
        XCTAssertTrue(created.ok)
        let revision = try await db.mutateProject(projectID: "review", expectedRevision: 0, statements: [
            ("INSERT INTO buses VALUES('review-master','review',NULL,'{\"kind\":\"master\",\"name\":\"Master\"}')", []),
            ("INSERT INTO assets VALUES('retained','review',?,'retained-token','{\"path\":\"/qa/retained.wav\",\"sampleRate\":48000}')", [.text(String(repeating: "b", count: 64))]),
            ("INSERT INTO tracks VALUES('retained-track','review','retained','review-master','{\"name\":\"Retained\"}')", []),
            ("INSERT INTO assets SELECT 'reference-retained',project_id,sha256,locator_token,document FROM assets WHERE id='retained'", []),
            ("INSERT INTO effects(id,project_id,target_bus_id,document) VALUES('reference-retained-effect','review','review-master','{\"effectType\":\"reference\",\"mode\":\"manual\",\"params\":{\"reference.referenceId\":\"reference-retained\",\"reference.strength\":50,\"reference.preserveDynamics\":true}}')", []),
            ("UPDATE projects SET document=json_set(document,'$.intent.referenceId','reference-retained') WHERE id='review'", [])
        ])
        XCTAssertEqual(revision, 1)
        let state = StudioUIState(), controller = StudioBackendController()
        try state.hydrateLiveProject(id: "review", name: "Review", graphJSON: try await db.projectArchive(projectID: "review").json())
        _ = try XCTUnwrap(state.liveTracks.first)
        state.currentRoute = .mixer
        controller.configureForTesting(router: router, db: db, projectID: "review", revision: revision)
        let bridge = AudioEngineBridge(db: db)
        await bridge.registerHandlers(on: router)
        return (db, router, controller, state, root)
    }

    private func expected(_ language: StudioLanguage) -> String {
        language == .vi
            ? "Không thể đọc tệp âm thanh. Hãy kiểm tra tệp còn tồn tại và quyền truy cập."
            : "Could not read the audio file. Check that it still exists and that access is allowed."
    }

    func testReferenceApplyDialogFailureRetainsDraftAndExistingReference() async throws {
        for language in [StudioLanguage.vi, .en] {
            let (db, _, controller, state, root) = try await fixture()
            let before = try await db.projectArchive(projectID: "review").json()
            let path = root.appendingPathComponent("missing-dialog-reference.wav").path
            XCTAssertFalse(FileManager.default.fileExists(atPath: path))
            state.language = language
            state.activeDialog = .a34_reference
            state.liveReferencePath = path
            await controller.handleUICommand("reference.apply", extraPayload: ["projectId": "review", "revision": "1", "path": path, "strength": "72", "preserveDynamics": "false"], state: state)
            XCTAssertEqual(state.toastMessage, expected(language))
            XCTAssertTrue(state.modelToastIsError)
            XCTAssertEqual(state.activeDialog, .a34_reference)
            XCTAssertEqual(state.liveReferencePath, path)
            XCTAssertFalse(state.liveIntentApplying)
            XCTAssertEqual(state.liveProjectRevision, 1)
            XCTAssertEqual(state.currentRoute, .mixer)
            let after = try await db.projectArchive(projectID: "review").json()
            XCTAssertEqual(after, before)
            let intent = try await db.projectIntent(projectID: "review")
            XCTAssertEqual(intent.intent["referenceId"], .string("reference-retained"))
            XCTAssertEqual(intent.intent["referenceStrength"], .integer(50))
            XCTAssertEqual(intent.revision, 1)
            for next in [StudioLanguage.vi, .en, .vi] {
                state.language = next
                XCTAssertEqual(state.toastMessage, expected(next))
            }
            print("INDEPENDENT_PERMISSION reference.apply", language.rawValue, "message", expected(language), "archiveUnchanged", after == before, "DB", root.path)
        }
    }

    func testUnresolvedTokenKeepsBackendKeyAndProjectUnchanged() async throws {
        let (db, router, _, state, root) = try await fixture()
        let before = try await db.projectArchive(projectID: "review").json()
        let request = IPCRequestEnvelope(command: "asset.import", projectId: "review", expectedRevision: 1, idempotencyKey: "unknown-import", jsonPayload: ["fileTokens": .array([.string("unresolvable-review-token")]), "policy": .string("same_song"), "duplicatePolicy": .string("skip")])
        let imported = await router.dispatch(request)
        XCTAssertTrue(imported.ok)
        XCTAssertEqual(imported.result?["revision"], "1")
        XCTAssertEqual(imported.result?["importedCount"], "0")
        let raw = try XCTUnwrap(imported.result?["filesJson"])
        let reports = try JSONValue.decode(Data(raw.utf8))
        XCTAssertEqual(reports.array?.first?["status"], .string("failed"))
        XCTAssertEqual(reports.array?.first?["error"], .string("asset.permissionRequired"))
        let intent = try await db.projectIntent(projectID: "review")
        let reference = await router.dispatchIntentFromNative(IPCRequestEnvelope(command: "intent.apply", projectId: "review", expectedRevision: 1, idempotencyKey: "unknown-reference", jsonPayload: ["intent": intent.intent]), edit: .reference(fileToken: "unresolvable-review-token", preserveDynamics: false))
        XCTAssertFalse(reference.ok)
        XCTAssertEqual(reference.error?.messageKey, "asset.permissionRequired")
        state.showError(try XCTUnwrap(reference.error?.messageKey))
        for language in [StudioLanguage.vi, .en] {
            state.language = language
            XCTAssertEqual(state.toastMessage, expected(language))
            XCTAssertEqual(StudioStrings.localizeError("review.unknown", language: language), "review.unknown")
        }
        let after = try await db.projectArchive(projectID: "review").json()
        XCTAssertEqual(after, before)
        print("INDEPENDENT_PERMISSION unresolved-token", raw, "archiveUnchanged", after == before, "DB", root.path)
    }

    func testOrderedMissingImportAndLaterNoticeOwnership() async throws {
        for language in [StudioLanguage.vi, .en] {
            let (db, _, controller, state, root) = try await fixture()
            state.language = language
            let before = try await db.projectArchive(projectID: "review").json()
            let urls = ["first-missing.wav", "tệp thứ hai.wav"].map { root.appendingPathComponent($0) }
            XCTAssertTrue(urls.allSatisfy { !FileManager.default.fileExists(atPath: $0.path) })
            controller.handleDroppedFiles(urls, state: state)
            await controller.waitForPendingMutationsForTesting()
            let prefix = language == .vi ? "Đã nhập 0 tệp. Lỗi: " : "Files imported: 0. Errors: "
            let message = prefix + urls.map { $0.lastPathComponent + ": " + expected(language) }.joined(separator: "; ")
            XCTAssertEqual(state.toastMessage, message)
            XCTAssertTrue(state.modelToastIsError)
            state.expireToast(state.toastID)
            XCTAssertEqual(state.toastMessage, message)
            let release = AsyncStream<Void>.makeStream()
            controller.holdMutationsForTesting(Task { for await _ in release.stream { break } })
            controller.handleDroppedFiles(urls, state: state)
            state.showError("operation.failed")
            let later = state.toastMessage, owner = state.captureToastOperation()
            release.continuation.yield(()); release.continuation.finish()
            await controller.waitForPendingMutationsForTesting()
            XCTAssertEqual(state.toastMessage, later)
            XCTAssertTrue(state.ownsToastOperation(owner))
            XCTAssertEqual(state.liveProjectId, "review")
            XCTAssertEqual(state.liveProjectRevision, 1)
            XCTAssertEqual(state.currentRoute, .mixer)
            let after = try await db.projectArchive(projectID: "review").json()
            XCTAssertEqual(after, before)
            print("INDEPENDENT_PERMISSION ordered-import", language.rawValue, message, "newerNoticePreserved", state.ownsToastOperation(owner), "DB", root.path)
        }
    }
}
