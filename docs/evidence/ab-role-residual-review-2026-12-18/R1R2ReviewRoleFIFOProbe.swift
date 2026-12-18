import Foundation
import AVFoundation
import Testing
@testable import AudioStudioApp
@testable import StudioBackend
import StudioFixtures

@MainActor
struct R1R2ReviewRoleFIFOProbe {
    actor Calls { var count = 0; func record() { count += 1 } }

    @Test func queuedPostcommitClicksDoNotRetryReadOrResumeWithoutNewApproval() async throws {
        let qa = try #require(ProcessInfo.processInfo.environment["AUTOMIX_QA_ROOT"])
        let root = URL(fileURLWithPath: qa).appendingPathComponent("native-app")
        let db = try DatabaseStore(dbURL: root.appendingPathComponent("studio.sqlite"))
        let router = try IPCCommandRouter(db: db, backupDirectory: root.appendingPathComponent("backups"))
        let bridge = AudioEngineBridge(db: db)
        await bridge.registerHandlers(on: router)
        let made = await router.dispatch(IPCRequestEnvelope(command: "project.create", projectId: "Review", idempotencyKey: "review-create", jsonPayload: ["name": .string("Review QA"), "type": .string("beat_vocal")]))
        try #require(made.ok)
        let source = root.appendingPathComponent("source.wav")
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 48000))
        buffer.frameLength = 48000
        for channel in 0..<2 { for i in 0..<48000 { buffer.floatChannelData![channel][i] = 0.1 * sin(Float(i) * 2 * .pi * 440 / 48000) } }
        try AVAudioFile(forWriting: source, settings: format.settings).write(from: buffer)
        let asset = try CanonicalJSON.serialize(["path": source.path, "sampleRate": 48000, "channels": 2, "frames": 48000])
        try await db.executeBatch([
            ("INSERT INTO buses VALUES('review-master','Review',NULL,'{\"kind\":\"master\"}')", []),
            ("INSERT INTO assets VALUES('review-asset','Review',?,'qa',?)", [.text(try CanonicalJSON.sha256Hex(fileAt: source)), .text(asset)]),
            ("INSERT INTO tracks VALUES('review-track','Review','review-asset','review-master','{\"name\":\"Review Vocal\",\"role\":\"lead_vocal\",\"roleLocked\":false}')", [])])
        let state = StudioUIState(), controller = StudioBackendController()
        await controller.start(binding: state) // Installs the production FIFO handler.
        try #require(state.liveCommandHandler != nil && state.liveTracks.count == 1)
        let coordinator = try ProcessingExportCoordinator(db: db, bridge: bridge)
        controller.configureForTesting(router: router, db: db, projectID: "Review", revision: 0, processingCoordinator: coordinator)
        let calls = Calls()
        await router.registerHandler(for: "processing.start") { request in
            await calls.record()
            return .failure(requestId: request.requestId, code: "REVIEW_STOP", messageKey: "processing.failed")
        }
        let intent = try await db.projectIntent(projectID: "Review").intent
        try #require(try await controller.prepareRoleConfirmation(intent: intent, profile: "balanced", state: state))
        let context = try #require(state.liveRoleContext)
        let attempt = try #require(state.liveRoleAttempt)
        await router.registerHandler(for: "project.inspect") { request in
            .failure(requestId: request.requestId, code: "QA_READ", messageKey: "operation.failed")
        }
        let barrier = AsyncStream<Void>.makeStream()
        controller.holdMutationsForTesting(Task.detached { var iterator = barrier.stream.makeAsyncIterator(); _ = await iterator.next() })
        let payload = ["roleConfirmation": context.uuidString, "roleConfirmationAttempt": attempt.uuidString, "neutral": "false"]
        state.dispatchAction("track.setRoles", payload: payload)
        state.dispatchAction("track.setRoles", payload: payload)
        barrier.continuation.yield(())
        barrier.continuation.finish()
        await controller.waitForPendingMutationsForTesting()
        let revision = try await db.projectIntent(projectID: "Review").revision
        let roles = try await db.query("SELECT json_extract(document,'$.roleLocked') FROM tracks")
        let count = await calls.count
        print("REVIEW_FIFO_POSTCOMMIT actualRevision", revision, "expected", 1, "processingStart", count, "roleLocks", roles, "dialog", String(describing: state.activeDialog))
        #expect(revision == 1)
        #expect(state.liveRoleCommitted)
        #expect(count == 0, "A conflict must not resume processing before new confirmation")
        #expect(state.activeDialog == .a31_track_classify)
        #expect(state.liveRoleAttempt != attempt)
        await router.registerHandler(for: "project.inspect") { request in
            .success(requestId: request.requestId, result: ["revision": "1", "graphJson": try await db.projectArchive(projectID: "Review").json()])
        }
        let fresh = try #require(state.liveRoleAttempt)
        state.dispatchAction("track.setRoles", payload: ["roleConfirmation": context.uuidString,
            "roleConfirmationAttempt": fresh.uuidString, "neutral": "false"])
        await controller.waitForPendingMutationsForTesting()
        state.dispatchAction("track.setRoles", payload: payload)
        await controller.waitForPendingMutationsForTesting()
        #expect(try await db.projectIntent(projectID: "Review").revision == 1)
        #expect(await calls.count == 1)

        #expect(try await db.query("PRAGMA integrity_check") == [[.text("ok")]])
        #expect(try await db.query("PRAGMA foreign_key_check").isEmpty)
        try await coordinator.shutdown()
        await bridge.stopWorker()
    }
}
