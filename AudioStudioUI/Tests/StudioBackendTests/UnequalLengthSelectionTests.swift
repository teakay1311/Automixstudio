import AVFoundation
import Foundation
import Testing
@testable import StudioBackend

@MainActor struct UnequalLengthSelectionTests {
    private func setup(_ d: URL) async throws -> (DatabaseStore, IPCCommandRouter, AVAudioEngine, AudioPlayerService, AVAudioFormat, String, URL, URL) {
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        let a = d.appendingPathComponent("A.wav")
        let b = d.appendingPathComponent("B.wav")
        try BackendTestFixtures.writeProgram(to: a, seconds: 2, seed: 391)
        try BackendTestFixtures.writeProgram(to: b, seconds: 1, seed: 491)
        let engine = AVAudioEngine(), player = AudioPlayerService(engine: engine)
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2))
        try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 512)
        try player.loadFiles(originalURL: a, processedURL: b)
        let db = try DatabaseStore(dbURL: d.appendingPathComponent("qa.sqlite"))
        let router = try IPCCommandRouter(db: db, backupDirectory: d.appendingPathComponent("bak"))
        let queue = QueueManager(db: db, resourceManager: ResourceManager(), fsm: try StateMachineEngine())
        await queue.registerPlaybackAndQueueHandlers(on: router, player: player)
        let project = await router.dispatch(IPCRequestEnvelope(command: "project.create", idempotencyKey: "postcheck",
            jsonPayload: ["name": .string("Selection QA"), "type": .string("full_song")]))
        let pid = try #require(project.result?["projectId"])
        let hash = try CanonicalJSON.sha256Hex(fileAt: a)
        let doc = try CanonicalJSON.serialize(["path": a.path])
        try await db.execute("INSERT INTO assets VALUES('a',?,?,?,?)", params: [.text(pid), .text(hash), .text("loc"), .text(doc)])
        return (db, router, engine, player, format, pid, a, b)
    }

    @Test(arguments: ["current", "liveSyncOn", "liveSyncOff"])
    func selectionSurvivesSwitchToLongerSide(_ mode: String) async throws {
        let d = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: d) }
        let (db, router, engine, player, format, pid, a, b) = try await setup(d)
        defer { player.stop() }
        let archive = try await db.projectArchive(projectID: pid).json()
        let sourceHashes = try [a,b].map { try CanonicalJSON.sha256Hex(fileAt: $0) }
        let range: ClosedRange<Int64> = 0...72000
        player.setSelectionLoop(range) // Already selected in the timeline.
        let req = player.scopePlay(IPCRequestEnvelope(command: "playback.play", projectId: pid,
            jsonPayload: ["assetId": .string("a")]), selection: .init(frames: range, rate: 48000)) { true }
        let started = await router.dispatch(req)
        try #require(started.ok && player.isPlaying && player.selectedStream == .processed)
        if mode == "current" {
            player.pause()
            player.selectAB(.original)
            try player.play(fromFrame: 0)
        } else {
            player.selectAB(.original, timeSync: mode == "liveSyncOn")
            try await Task.sleep(for: .milliseconds(35))
        }
        try #require(player.selectedStream == .original && player.isPlaying)
        let pcm = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 512))
        var early: Float = 0, later: Float = 0
        // Render in one main-actor turn to measure the scheduled PCM before any
        // asynchronous meter-driven loop restart can mask a shortened segment.
        for index in 0..<132 {
            try #require(engine.renderOffline(512, to: pcm) == .success)
            let ch = try #require(pcm.floatChannelData)
            let peak = (0..<Int(pcm.frameLength)).map { abs(ch[0][$0]) }.max() ?? 0
            if (30...40).contains(index) { early = max(early, peak) }
            if (110...125).contains(index) { later = max(later, peak) }
        }
        print("AUDIT_AB_WINDOW mode=\(mode) selected=0...72000 BFrames=48000 AFrames=96000 AearlyPeak=\(early) AlaterPeak=\(later)")
        #expect(early > 0.01 && later > 0.01)
        player.pause()
        player.selectAB(.processed)
        try player.play(fromFrame: 0)
        var shortTail: Float = 0
        for i in 0..<125 {
            try #require(engine.renderOffline(512, to: pcm) == .success)
            if i > 110, let ch = pcm.floatChannelData {
                shortTail = max(shortTail, (0..<Int(pcm.frameLength)).map { abs(ch[0][$0]) }.max() ?? 0)
            }
        }
        print("B_RETURN mode=\(mode) tailPCM=\(shortTail)")
        #expect(shortTail == 0)
        if mode == "current" {
            try player.loadPreview(originalURL: a, processedURL: b, projectID: pid, sampleRate: 48000,
                                   startFrame: 36000, endFrame: 84000, originalOffsetFrames: 0)
            #expect(player.previewSegment(.processed, at: 0)?.count == 36000)
            player.exitPreview()
            player.selectAB(.original)
            try player.play(fromFrame: 0)
            var restoredTail: Float = 0
            for i in 0..<125 {
                try #require(engine.renderOffline(512, to: pcm) == .success)
                if i > 110, let ch = pcm.floatChannelData {
                    restoredTail = max(restoredTail, (0..<Int(pcm.frameLength)).map { abs(ch[0][$0]) }.max() ?? 0)
                }
            }
            print("A_AFTER_PREVIEW tailPCM=\(restoredTail)")
            #expect(restoredTail > 0.01)
        }
        #expect(try await db.projectArchive(projectID: pid).json() == archive)
        #expect(try [a,b].map { try CanonicalJSON.sha256Hex(fileAt: $0) } == sourceHashes)
    }

    @Test func delayedSelectionCannotReinstateOldRegion() async throws {
        let d = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: d) }
        let (_, router, _, player, _, pid, _, _) = try await setup(d)
        defer { player.stop() }
        let old: ClosedRange<Int64> = 0...24000
        player.setSelectionLoop(old)
        let req = IPCRequestEnvelope(command: "playback.play", projectId: pid, jsonPayload: ["assetId": .string("a")])
        let stale = player.scopePlay(req, selection: .init(frames: old, rate: 48000)) { true }
        let fresh: ClosedRange<Int64> = 24000...48000
        player.setSelectionLoop(fresh)
        let replaced = await router.dispatch(stale)
        #expect(!replaced.ok && replaced.error?.code == "SCOPE_MISMATCH" && !player.isPlaying)
        let accepted = await router.dispatch(player.scopePlay(req, selection: .init(frames: fresh, rate: 48000)) { true })
        #expect(accepted.ok && player.isPlaying && player.lastMeter.currentFrame == 24000)
        print("AUDIT_REGION_ORDER stale=\(replaced.error?.code ?? "?") freshFrame=\(player.lastMeter.currentFrame)")
    }
}
