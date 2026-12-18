import Foundation
import XCTest
@testable import AudioStudioApp
import StudioBackend
import StudioFixtures
import StudioDesignSystem

#if DEBUG
@MainActor
final class NoticeAndAnalysisTests: XCTestCase {
    private func fixture() async throws -> (DatabaseStore, IPCCommandRouter, StudioBackendController, StudioUIState) {
        let base = ProcessInfo.processInfo.environment["AUTOMIX_QA_ROOT"].map { URL(fileURLWithPath: $0) } ?? FileManager.default.temporaryDirectory
        let root = base.appendingPathComponent("notice-analysis-\(UUID().uuidString)")
        let db = try DatabaseStore(dbURL: root.appendingPathComponent("studio.sqlite"))
        let router = try IPCCommandRouter(db: db, backupDirectory: root.appendingPathComponent("backups"))
        let created = await router.dispatch(IPCRequestEnvelope(command: "project.create", projectId: "A", idempotencyKey: "create", jsonPayload: ["name": .string("A"), "type": .string("multitrack")]))
        XCTAssertTrue(created.ok)
        try await db.execute("INSERT INTO buses VALUES('master-A','A',NULL,'{\"name\":\"Master\",\"type\":\"master\"}')")
        try await db.execute("INSERT INTO assets VALUES('asset-A','A',?,'qa-token',?)", params: [.text(String(repeating: "a", count: 64)), .text("{\"path\":\"/qa/retained.wav\",\"sampleRate\":48000}")])
        try await db.execute("INSERT INTO tracks SELECT 'track-A','A','asset-A',id,'{\"name\":\"Retained\"}' FROM buses WHERE project_id='A' AND parent_id IS NULL LIMIT 1")
        let state = StudioUIState(), controller = StudioBackendController()
        let archive = try await db.projectArchive(projectID: "A")
        try state.hydrateLiveProject(id: "A", name: "A", graphJSON: archive.json())
        XCTAssertEqual(state.liveTracks.count, 1)
        _ = try XCTUnwrap(state.liveTracks.first, "Fixture must bind a real asset/track/master-bus graph before exercising the controller")
        controller.configureForTesting(router: router, db: db, projectID: "A", revision: 0)
        return (db, router, controller, state)
    }

    func testLocalPluginActionsPreservePendingNoticeThroughController() async throws {
        let (_, _, controller, state) = try await fixture()
        for command in ["plugin.ui.closeDetail", "plugin.ui.selectRows", "plugin.ui.copyLog"] {
            let pending = state.beginToastOperation()
            await controller.handleUICommand(command, state: state)
            XCTAssertTrue(state.ownsToastOperation(pending), command)
            state.showError("operation.failed", owner: pending)
            XCTAssertTrue(state.modelToastIsError)
        }
    }

    func testAnalysisErrorIsLocalizedPersistentAndKeepsProjectData() async throws {
        for language in [StudioLanguage.vi, .en] {
            let (db, router, controller, state) = try await fixture()
            state.language = language
            let before = try await db.projectArchive(projectID: "A").json()
            await router.registerHandler(for: "analysis.run") { request in
                .failure(requestId: request.requestId, code: "TEST_FAILURE", messageKey: "analysis.sourceChanged")
            }
            await controller.handleUICommand("analysis.run", state: state)
            XCTAssertEqual(state.toastMessage, language == .vi ? "Tệp âm thanh nguồn đã thay đổi; hãy kiểm tra lại tệp." : "The source audio file changed. Check the file and try again.")
            XCTAssertTrue(state.modelToastIsError)
            let message = state.toastMessage
            state.expireToast(state.toastID)
            XCTAssertEqual(state.toastMessage, message)
            let after = try await db.projectArchive(projectID: "A").json()
            XCTAssertEqual(after, before)
        }
    }

    func testAnalysisCompletionCannotOverwriteNewNotice() async throws {
        for failure in [false, true] {
            let (_, router, controller, state) = try await fixture()
            await router.registerHandler(for: "analysis.run") { request in
                await MainActor.run { state.showError("operation.failed") }
                return failure
                    ? .failure(requestId: request.requestId, code: "TEST_FAILURE", messageKey: "analysis.failed")
                    : .success(requestId: request.requestId, result: ["revision": "0"])
            }
            await controller.handleUICommand("analysis.run", state: state)
            XCTAssertEqual(state.toastMessage, state.t("Không thể hoàn tất thao tác. Hãy xem Chẩn đoán để biết chi tiết."))
            XCTAssertTrue(state.modelToastIsError)
        }
    }

    func testAnalysisRefreshCannotPublishNoticeIntoDifferentSelection() async throws {
        let (db, router, controller, state) = try await fixture()
        await router.registerHandler(for: "analysis.run") { request in
            .success(requestId: request.requestId, result: ["revision": "0"])
        }
        await router.registerHandler(for: "project.inspect") { request in
            await MainActor.run {
                controller.configureForTesting(router: router, db: db, projectID: "B", revision: 0)
                state.liveProjectId = "B"; state.currentRoute = .mixer; state.toastMessage = "Project B"
            }
            return .success(requestId: request.requestId, result: ["revision": "0", "graphJson": "{}"])
        }
        await controller.handleUICommand("analysis.run", state: state)
        XCTAssertEqual(state.liveProjectId, "B"); XCTAssertEqual(state.currentRoute, .mixer)
        XCTAssertEqual(state.toastMessage, "Project B")
    }

    func testEmptyFallbackUsesKnownTranslationAndPreservesBackendKey() async throws {
        let cases: [(String, String, [String: String], String)] = [
            ("plugin.ui.jobPause", "plugin.jobPause", ["jobId": "job"], "operation.failed"),
            ("processing.reviewStems", "processing.reviewStems", ["jobId": "job"], "processing.failed"),
            ("plugin.ui.setParams", "plugin.setParams", ["effectId": "effect-A", "valuesJson": "{\"0\":0.2}"], "operation.failed"),
            ("effect.setMode", "effect.setMode", ["trackId": "track-A", "effectType": "gain", "mode": "manual"], "operation.failed")
        ]
        for (command, backend, payload, fallback) in cases {
            for key in ["", "analysis.sourceChanged"] {
                let (_, router, controller, state) = try await fixture()
                state.language = .en
                await router.registerHandler(for: backend) { request in
                    .failure(requestId: request.requestId, code: "TEST_FAILURE", messageKey: key)
                }
                await controller.handleUICommand(command, extraPayload: payload, state: state)
                XCTAssertEqual(state.toastMessage, StudioStrings.localizeError(key.isEmpty ? fallback : key, language: .en), command)
                XCTAssertTrue(state.modelToastIsError)
            }
        }
    }}
#endif
