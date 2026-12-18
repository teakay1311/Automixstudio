import Foundation
import AVFoundation
import Testing
@testable import AudioStudioApp
@testable import StudioBackend
import StudioFixtures

@MainActor
struct ABRoleReviewProbes {
    actor Calls { var count = 0; func record() { count += 1 } }

    @Test func queuedDoubleConfirmationMustNotAutoRetryAfterConflict() async throws {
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
        _ = try await db.mutateProject(projectID: "Review", expectedRevision: 0, statements: [
            ("UPDATE tracks SET document=json_set(document,'$.gainDb',-2) WHERE id='review-track'", [])])
        let barrier = AsyncStream<Void>.makeStream()
        controller.holdMutationsForTesting(Task.detached { var iterator = barrier.stream.makeAsyncIterator(); _ = await iterator.next() })
        let payload = ["roleConfirmation": context.uuidString, "neutral": "false"]
        state.dispatchAction("track.setRoles", payload: payload)
        if ProcessInfo.processInfo.environment["REVIEW_CONTROL"] != "1" { state.dispatchAction("track.setRoles", payload: payload) }
        barrier.continuation.yield(())
        barrier.continuation.finish()
        await controller.waitForPendingMutationsForTesting()
        let revision = try await db.projectIntent(projectID: "Review").revision
        let roles = try await db.query("SELECT json_extract(document,'$.roleLocked') FROM tracks")
        let count = await calls.count
        print("REVIEW_FIFO_CONFLICT actualRevision", revision, "expected", 1, "processingStart", count, "roleLocks", roles, "dialog", String(describing: state.activeDialog))
        #expect(revision == 1, "A queued second click must not retry a stale batch without review")
        #expect(count == 0, "A conflict must not resume processing before new confirmation")
        #expect(state.activeDialog == .a31_track_classify)
        try await coordinator.shutdown()
        await bridge.stopWorker()
    }
    @Test func changedPairMustNotKeepMatchedGainOnPlay() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let a = root.appendingPathComponent("A.wav"), b = root.appendingPathComponent("B.wav")
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2))
        func write(_ url: URL, amplitude: Float) throws {
            let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 48000))
            buffer.frameLength = 48000
            for channel in 0..<2 { for i in 0..<48000 { buffer.floatChannelData![channel][i] = amplitude * sin(Float(i) * 2 * .pi * 440 / 48000) } }
            try AVAudioFile(forWriting: url, settings: format.settings).write(from: buffer)
        }
        try write(a, amplitude: 0.1); try write(b, amplitude: 0.2)
        let db = try DatabaseStore(dbURL: root.appendingPathComponent("test.sqlite"))
        let bridge = AudioEngineBridge(db: db)
        let engine = AVAudioEngine()
        // Install the same native verified preview descriptor used by production.
        let monitor = AudioPlayerService(engine: engine)
        let hashA = try CanonicalJSON.sha256Hex(fileAt: a), hashB = try CanonicalJSON.sha256Hex(fileAt: b)
        let snapshot = String(repeating: "b", count: 64)
        var response = IPCResponseEnvelope.success(requestId: "review", result: ["snapshotHash": snapshot, "previewPath": b.path])
        response.previewPair = .init(project: "Review", revision: 0, snapshotHash: snapshot, start: 0, frames: 48000,
            rate: 48000, baseline: a, processed: b, baselineHash: hashA, processedHash: hashB)
        try monitor.loadPreview(response: response, projectID: "Review", revision: 0, sampleRate: 48000, startFrame: 0, endFrame: 48000)
        monitor.selectMatchedAB(.processed, enabled: true)
        let request = try #require(monitor.beginLoudnessMeasurement())
        let measurement = try await bridge.measurePlaybackPair(request, projectID: "Review", versionID: nil)
        monitor.finishLoudnessMeasurement(request, result: measurement)
        try #require(monitor.loudnessStatus == "ready" && monitor.matchingGains.b < -6)
        try write(b, amplitude: 0.1)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(5)], ofItemAtPath: b.path)
        if ProcessInfo.processInfo.environment["REVIEW_CONTROL"] == "1" { _ = monitor.beginLoudnessMeasurement() }
        try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 1024)
        defer { monitor.stop() }
        try monitor.play()
        let pcm = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1024))
        try #require(try engine.renderOffline(1024, to: pcm) == .success)
        let peak = (0..<Int(pcm.frameLength)).map { abs(pcm.floatChannelData![0][$0]) }.max() ?? 0
        let status = monitor.loudnessStatus, gain = monitor.matchingGains.b
        print("REVIEW_CHANGED_PAIR actualStatus", status, "actualGainB", gain, "hashChanged", try CanonicalJSON.sha256Hex(fileAt: b) != hashB, "renderedPeak", peak, "unityExpectedPeak", 0.1)
        #expect(status == "unavailable", "Changed PCM must not retain a ready label")
        #expect(gain == 0, "Changed pair must fall back to unity before playback")
        await bridge.stopWorker()
    }

}
