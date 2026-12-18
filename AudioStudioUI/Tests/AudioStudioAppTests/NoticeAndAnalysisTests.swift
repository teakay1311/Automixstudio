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

    func testPickerEntryDoesNotClaimNoticeButRealPayloadAndCancelDo() async throws {
        let (_, _, controller, state) = try await fixture()
        let export = state.beginLiveExport(projectID: "A", versionID: "v", selection: UUID())
        let pending = state.captureToastOperation()
        let pickers: [(String, [String: String])] = [
            ("import.addFile", [:]), ("ui.chooseFile", [:]), ("export.chooseFolder", [:]),
            ("export.start", [:]), ("preset.import", [:]), ("diagnostics.export", [:]), ("qc.exportReport", [:])
        ]
        for (command, payload) in pickers {
            XCTAssertEqual(controller.noticeOwner(for: command, payload: payload, state: state), pending)
            XCTAssertTrue(state.ownsToastOperation(pending))
            XCTAssertEqual(state.liveExportIDs["A"], export.id)
        }
        XCTAssertTrue(state.finishLiveExport(export, outcome: .completed("kept.wav"), selectionIsCurrent: true))
        XCTAssertTrue(state.toastMessage?.contains("kept.wav") == true)
        for (command, payload) in [("export.start", ["destPath": "/qa/out.wav"]), ("diagnostics.export", ["path": "/qa/report.json"]), ("export.cancel", [:])] {
            let before = state.captureToastOperation()
            XCTAssertNotEqual(controller.noticeOwner(for: command, payload: payload, state: state), before)
        }
    }

    func testAnalysisRefreshFailureCannotReportSuccess() async throws {
        let (_, router, controller, state) = try await fixture()
        await router.registerHandler(for: "analysis.run") { request in .success(requestId: request.requestId, result: ["revision": "0"]) }
        await router.registerHandler(for: "project.inspect") { request in .failure(requestId: request.requestId, code: "TEST_READ", messageKey: "analysis.failed") }
        await controller.handleUICommand("analysis.run", state: state)
        XCTAssertTrue(state.modelToastIsError)
        XCTAssertEqual(state.toastMessage, "Không thể phân tích âm thanh.")
    }

    private func stubImport(_ router: IPCCommandRouter, db: DatabaseStore, partial: Bool, analysisFails: Bool, errorKey: String = "asset.import.failed") async {
        await router.registerHandler(for: "asset.import") { request in
            let next = try await db.mutateProject(projectID: "A", expectedRevision: 0, statements: [
                ("INSERT INTO assets SELECT 'asset-new',project_id,sha256,locator_token,document FROM assets WHERE id='asset-A'", []),
                ("INSERT INTO tracks SELECT 'track-new',project_id,'asset-new',bus_id,'{\"name\":\"Imported\"}' FROM tracks WHERE id='track-A'", [])
            ])
            let outcomes = partial ? "[{\"status\":\"imported\"},{\"status\":\"failed\",\"error\":\"\(errorKey)\"}]" : "[{\"status\":\"imported\"}]"
            return .success(requestId: request.requestId, result: ["revision": String(next), "importedCount": "1", "filesJson": outcomes])
        }
        await router.registerHandler(for: "analysis.run") { request in
            analysisFails ? .failure(requestId: request.requestId, code: "TEST_ANALYSIS", messageKey: "analysis.sourceChanged") : .success(requestId: request.requestId, result: ["revision": "1"])
        }
    }

    func testImportSummaryKeepsLinkedSuccessfulFilesAndLocalizedFailures() async throws {
        for (partial, errorKey) in [(false, "asset.import.failed"), (true, "asset.import.failed"), (true, "asset.permissionRequired")] {
            for language in [StudioLanguage.vi, .en] {
                let (db, router, controller, state) = try await fixture()
                state.language = language
                await stubImport(router, db: db, partial: partial, analysisFails: partial, errorKey: errorKey)
                let files = partial ? [URL(fileURLWithPath: "/qa/good.wav"), URL(fileURLWithPath: "/qa/bad.wav")] : [URL(fileURLWithPath: "/qa/good.wav")]
                controller.handleDroppedFiles(files, state: state)
                await controller.waitForPendingMutationsForTesting()
                XCTAssertEqual(Set(state.liveTracks.map(\.id)), ["track-A", "track-new"])
                XCTAssertEqual(state.liveProjectRevision, 1)
                XCTAssertTrue(state.toastMessage?.contains(language == .vi ? "Đã nhập 1 tệp." : "Files imported: 1.") == true)
                XCTAssertEqual(state.modelToastIsError, partial)
                if partial {
                    let message = try XCTUnwrap(state.toastMessage)
                    XCTAssertTrue(message.contains("bad.wav: "))
                    let expected = errorKey == "asset.permissionRequired"
                        ? (language == .vi ? "Không thể đọc tệp âm thanh. Hãy kiểm tra tệp còn tồn tại và quyền truy cập." : "Could not read the audio file. Check that it still exists and that access is allowed.")
                        : (language == .vi ? "Không thể nhập tệp âm thanh." : "Could not import the audio file.")
                    XCTAssertTrue(message.contains(expected))
                    XCTAssertTrue(message.contains(language == .vi ? "Tệp âm thanh nguồn đã thay đổi" : "The source audio file changed"))
                    XCTAssertFalse(message.contains("analysis.sourceChanged")); XCTAssertFalse(message.contains(errorKey))
                    state.expireToast(state.toastID); XCTAssertEqual(state.toastMessage, message)
                }
                let linked = try await db.query("SELECT t.id,a.id,t.project_id,a.project_id,b.project_id FROM tracks t JOIN assets a ON a.id=t.asset_id JOIN buses b ON b.id=t.bus_id ORDER BY t.id")
                XCTAssertEqual(linked, [[.text("track-A"), .text("asset-A"), .text("A"), .text("A"), .text("A")], [.text("track-new"), .text("asset-new"), .text("A"), .text("A"), .text("A")]])
                let assets = try await db.query("SELECT id FROM assets ORDER BY id")
                XCTAssertEqual(assets, [[.text("asset-A")], [.text("asset-new")]])
                let integrity = try await db.query("PRAGMA integrity_check"), foreignKeys = try await db.query("PRAGMA foreign_key_check")
                XCTAssertEqual(integrity, [[.text("ok")]]); XCTAssertTrue(foreignKeys.isEmpty)
            }
        }
    }

    func testImportMissingSourceAndMappedControlKeepReadableErrorsAndData() async throws {
        for mappedControl in [false, true] {
            for language in [StudioLanguage.vi, .en] {
                let (db, router, controller, state) = try await fixture()
                state.language = language
                let before = try await db.projectArchive(projectID: "A").json()
                state.currentRoute = .mixer
                let route = state.currentRoute
                let bridge = AudioEngineBridge(db: db)
                await bridge.registerHandlers(on: router)
                if mappedControl {
                    await router.registerHandler(for: "asset.import") { request in
                        .success(requestId: request.requestId, result: ["revision": "0", "importedCount": "0", "filesJson": "[{\"status\":\"failed\",\"error\":\"asset.import.failed\"}]"])
                    }
                }
                let dbURL = await db.dbURL
                let source = dbURL.deletingLastPathComponent().appendingPathComponent("removed-before-import.wav")
                XCTAssertFalse(FileManager.default.fileExists(atPath: source.path))
                controller.handleDroppedFiles([source], state: state)
                await controller.waitForPendingMutationsForTesting()
                let message = try XCTUnwrap(state.toastMessage)
                let expected = mappedControl
                    ? (language == .vi ? "Không thể nhập tệp âm thanh." : "Could not import the audio file.")
                    : (language == .vi ? "Không thể đọc tệp âm thanh. Hãy kiểm tra tệp còn tồn tại và quyền truy cập." : "Could not read the audio file. Check that it still exists and that access is allowed.")
                let prefix = language == .vi ? "Đã nhập 0 tệp. Lỗi: " : "Files imported: 0. Errors: "
                XCTAssertEqual(message, prefix + "removed-before-import.wav: " + expected)
                XCTAssertTrue(state.modelToastIsError)
                state.expireToast(state.toastID)
                XCTAssertEqual(state.toastMessage, message)
                XCTAssertEqual(state.liveTracks.map(\.id), ["track-A"])
                XCTAssertEqual(state.liveProjectId, "A")
                XCTAssertEqual(state.liveProjectRevision, 0)
                XCTAssertEqual(state.currentRoute, route)
                let after = try await db.projectArchive(projectID: "A").json()
                let intent = try await db.projectIntent(projectID: "A")
                XCTAssertEqual(after, before)
                XCTAssertEqual(intent.revision, 0)
                let integrity = try await db.query("PRAGMA integrity_check"), foreignKeys = try await db.query("PRAGMA foreign_key_check")
                XCTAssertEqual(integrity, [[.text("ok")]]); XCTAssertTrue(foreignKeys.isEmpty)
                print("IMPORT_PERMISSION_CHECK", mappedControl ? "mapped-control" : "real-missing-source", language.rawValue, message, "DB", dbURL.path)
            }
        }
    }

    func testReferenceMissingSourcePreservesIntentAndLocalizesSharedError() async throws {
        let (db, router, _, state) = try await fixture()
        let revision = try await db.mutateProject(projectID: "A", expectedRevision: 0, statements: [
            ("INSERT INTO assets SELECT 'asset-reference',project_id,sha256,locator_token,document FROM assets WHERE id='asset-A'", []),
            ("INSERT INTO effects(id,project_id,target_bus_id,document) SELECT 'reference-A','A',bus_id,'{\"effectType\":\"reference\",\"mode\":\"manual\",\"params\":{\"reference.referenceId\":\"asset-reference\",\"reference.strength\":50,\"reference.preserveDynamics\":true}}' FROM tracks WHERE id='track-A'", []),
            ("UPDATE projects SET document=json_set(document,'$.intent.referenceId','asset-reference') WHERE id='A'", [])
        ])
        let before = try await db.projectArchive(projectID: "A").json()
        let current = try await db.projectIntent(projectID: "A")
        XCTAssertEqual(current.intent["referenceId"], .string("asset-reference"))
        let bridge = AudioEngineBridge(db: db)
        await bridge.registerHandlers(on: router)
        let dbURL = await db.dbURL
        let source = dbURL.deletingLastPathComponent().appendingPathComponent("missing-reference.wav")
        XCTAssertFalse(FileManager.default.fileExists(atPath: source.path))
        let token = await router.securityStore.stageReferenceURL(source)
        let response = await router.dispatchIntentFromNative(
            IPCRequestEnvelope(command: "intent.apply", projectId: "A", expectedRevision: revision, idempotencyKey: "missing-reference", jsonPayload: ["intent": current.intent]),
            edit: .reference(fileToken: token, preserveDynamics: false))
        await router.securityStore.finishReferenceURL(token, committed: response.ok)
        XCTAssertFalse(response.ok)
        let key = try XCTUnwrap(response.error?.messageKey)
        XCTAssertEqual(key, "asset.permissionRequired")
        state.showError(key)
        for language in [StudioLanguage.vi, .en, .vi] {
            state.language = language
            XCTAssertEqual(state.toastMessage, language == .vi ? "Không thể đọc tệp âm thanh. Hãy kiểm tra tệp còn tồn tại và quyền truy cập." : "Could not read the audio file. Check that it still exists and that access is allowed.")
            XCTAssertTrue(state.modelToastIsError)
            XCTAssertEqual(StudioStrings.localizeError("qa.unknownError", language: language), "qa.unknownError")
        }
        let after = try await db.projectArchive(projectID: "A").json()
        let intentAfter = try await db.projectIntent(projectID: "A")
        XCTAssertEqual(after, before)
        XCTAssertEqual(intentAfter.intent, current.intent)
        XCTAssertEqual(intentAfter.revision, revision)
        let integrity = try await db.query("PRAGMA integrity_check"), foreignKeys = try await db.query("PRAGMA foreign_key_check")
        XCTAssertEqual(integrity, [[.text("ok")]]); XCTAssertTrue(foreignKeys.isEmpty)
        print("IMPORT_PERMISSION_CHECK reference-preserved", key, "revision", revision, "DB", dbURL.path)
    }

    func testQueuedImportClaimsAtConfirmationAndCannotOverwriteLaterNotice() async throws {
        let (db, router, controller, state) = try await fixture()
        await stubImport(router, db: db, partial: false, analysisFails: false)
        let release = AsyncStream<Void>.makeStream()
        controller.holdMutationsForTesting(Task { for await _ in release.stream { break } })
        let before = state.captureToastOperation()
        controller.handleDroppedFiles([URL(fileURLWithPath: "/qa/good.wav")], state: state)
        XCTAssertNotEqual(state.captureToastOperation(), before)
        state.showError("operation.failed")
        let later = state.toastMessage, owner = state.captureToastOperation()
        release.continuation.yield(()); release.continuation.finish()
        await controller.waitForPendingMutationsForTesting()
        XCTAssertEqual(state.toastMessage, later); XCTAssertTrue(state.ownsToastOperation(owner))
        XCTAssertEqual(Set(state.liveTracks.map(\.id)), ["track-A", "track-new"])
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
    }
}
#endif
