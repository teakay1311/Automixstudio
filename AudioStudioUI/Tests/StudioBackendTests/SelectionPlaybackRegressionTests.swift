import AVFoundation
import Foundation
import StudioFixtures
import Testing
@testable import StudioBackend

@MainActor struct SelectionPlaybackRegressionTests {
    private func tone(_ url: URL, amplitude: Float, rate: Double = 48000) throws {
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1))
        let count = AVAudioFrameCount(rate)
        let pcm = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: count))
        pcm.frameLength = count
        let data = try #require(pcm.floatChannelData)
        for frame in 0..<Int(count) {
            data[0][frame] = amplitude * sin(Float(frame % 48) * 2 * .pi / 48)
        }
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        try file.write(from: pcm)
    }

    @Test(arguments: ["native", "legacy", "settled", "reverseMatched", "preview", "solo"])
    func abAfterPauseAndResume(_ mode: String) throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let a = dir.appendingPathComponent("A.wav"), b = dir.appendingPathComponent("B.wav")
        try tone(a, amplitude: 0.10)
        try tone(b, amplitude: 0.50)
        let engine = AVAudioEngine(), player = AudioPlayerService(engine: engine)
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2))
        try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 512)
        try player.loadFiles(originalURL: a, processedURL: b)
        defer { player.stop() }

        func peak() throws -> Float {
            let pcm = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 512))
            for _ in 0..<8 { try #require(engine.renderOffline(512, to: pcm) == .success) }
            let ch = try #require(pcm.floatChannelData)
            return (0..<Int(pcm.frameLength)).map { abs(ch[0][$0]) }.max() ?? 0
        }

        if mode == "preview" {
            try player.loadPreview(originalURL: a, processedURL: b, projectID: "P", sampleRate: 48000,
                                   startFrame: 0, endFrame: 48000, originalOffsetFrames: 0)
        }
        let match: Double = mode == "reverseMatched" ? -6 : 0
        player.selectAB(.processed, loudnessMatchDB: match)
        try player.play(fromFrame: 0)
        let bPeak = try peak()
        player.pause()
        player.selectAB(.original)
        try player.play(fromFrame: 0)
        let aPeak = try peak()
        try #require(bPeak > aPeak * 2)
        let target: PlaybackStreamKind = mode == "reverseMatched" ? .original : .processed
        if mode == "reverseMatched" {
            player.pause()
            player.selectAB(.processed, loudnessMatchDB: match)
            try player.play(fromFrame: 0)
            _ = try peak()
        }
        if mode == "solo" { try player.setAuditionSource(a, trackID: "t") }
        if mode == "settled" { player.pause() }
        player.selectAB(target, loudnessMatchDB: match, timeSync: true)
        if mode == "legacy" {
            player.pause()
        } else {
            let request = player.scopePause(IPCRequestEnvelope(command: "playback.pause", jsonPayload: [:])) { true }
            try player.pause(request)
        }
        let position = player.lastMeter.currentFrame
        try #require(player.selectedStream == target && !player.isPlaying)
        try player.play()
        #expect(player.lastMeter.currentFrame == position && player.loudnessMatchGainDB == match && player.timeSyncEnabled)
        if mode == "solo" { #expect(player.auditionTrackID == "t") }
        if mode == "preview" { #expect(player.previewProjectID == "P") }
        let after = try peak()
        let expected = target == .original || mode == "solo" ? aPeak : bPeak
        print("AB_RESUME mode=\(mode) side=\(target.rawValue) frame=\(position) pcm=\(after) expected=\(expected)")
        #expect(abs(after - expected) < 0.0001)
    }

    @Test func playSelectionBeginningAtEnd() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let wav = dir.appendingPathComponent("source.wav")
        try BackendTestFixtures.writeProgram(to: wav, seconds: 8, seed: 491)
        let engine = AVAudioEngine(), player = AudioPlayerService(engine: engine)
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2))
        try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 512)
        try player.loadFiles(originalURL: wav, processedURL: nil)
        defer { player.stop() }
        let db = try DatabaseStore(dbURL: dir.appendingPathComponent("test.sqlite"))
        let router = try IPCCommandRouter(db: db, backupDirectory: dir.appendingPathComponent("bak"))
        let queue = QueueManager(db: db, resourceManager: ResourceManager(), fsm: try StateMachineEngine())
        await queue.registerPlaybackAndQueueHandlers(on: router, player: player)
        let create = await router.dispatch(IPCRequestEnvelope(command: "project.create", idempotencyKey: "postcheck",
            jsonPayload: ["name": .string("Transport QA"), "type": .string("full_song")]))
        let pid = try #require(create.result?["projectId"])
        let hash = try CanonicalJSON.sha256Hex(fileAt: wav)
        let doc = try CanonicalJSON.serialize(["path": wav.path])
        try await db.execute("INSERT INTO assets VALUES('a',?,?,?,?)", params: [.text(pid), .text(hash), .text("loc"), .text(doc)])
        let total = player.lastMeter.totalFrames
        try #require(total == 384000)
        let asset = IPCRequestEnvelope(command: "playback.play", projectId: pid, jsonPayload: ["assetId": .string("a")])
        func request(_ frames: ClosedRange<Int64>, rate: Int = 48000) -> IPCRequestEnvelope {
            player.scopePlay(asset, selection: .init(frames: frames, rate: rate)) { true }
        }
        func assertRejected(_ reply: IPCResponseEnvelope) {
            #expect(!reply.ok && reply.error?.messageKey == "playback.emptySelection")
        }
        let archive = try await db.projectArchive(projectID: pid).json()
        let clip = dir.appendingPathComponent("preview.wav")
        try BackendTestFixtures.writeProgram(to: clip, seconds: 0.5, seed: 492)
        let meter = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 512))
        func peak() throws -> Float {
            for _ in 0..<8 { try #require(engine.renderOffline(512, to: meter) == .success) }
            let ch = try #require(meter.floatChannelData)
            return (0..<Int(meter.frameLength)).map { abs(ch[0][$0]) }.max() ?? 0
        }

        player.setSelectionLoop(0...48000)
        try player.play()
        let before = try peak()
        try #require(before > 0.01 && player.isPlaying)
        let loadedGeneration = player.fileGeneration
        let invalid = AudioPlayerService.PlaybackSelection(frames: total...(total + 48000), rate: 48000)
        #expect(!player.canPlaySelection(invalid))
        assertRejected(await router.dispatch(request(invalid.frames)))
        // Also guard the old/wire IPC route, which only has an explicit start.
        let wire = IPCRequestEnvelope(command: "playback.play", projectId: pid,
            jsonPayload: ["assetId": .string("a"), "fromFrame": .integer(total)])
        assertRejected(await router.dispatch(wire))
        let after = try peak()
        print("EOF_REJECT length=\(total) generationUnchanged=\(player.fileGeneration == loadedGeneration) playing=\(player.isPlaying) pcmBefore=\(before) pcmAfter=\(after)")
        #expect(player.isPlaying && player.fileGeneration == loadedGeneration && after > 0.01)

        try player.loadFiles(originalURL: nil, processedURL: nil)
        let emptyGeneration = player.fileGeneration
        #expect(player.canPlaySelection(invalid)) // Must await actual file metadata.
        assertRejected(await router.dispatch(request(invalid.frames)))
        assertRejected(await router.dispatch(wire))
        #expect(player.fileGeneration == emptyGeneration && player.lastMeter.totalFrames == 0 && !player.isPlaying)
        let one = await router.dispatch(request((total - 1)...(total + 1)))
        print("FALLBACK_ONE_SAMPLE accepted=\(one.ok) start=\(player.lastMeter.currentFrame) end=\(player.lastMeter.totalFrames)")
        #expect(one.ok && player.isPlaying && player.lastMeter.currentFrame == total - 1)

        try player.loadPreview(originalURL: wav, processedURL: clip, projectID: pid,
                               sampleRate: 48000, startFrame: 48000, endFrame: 72000, originalOffsetFrames: 0)
        let existing = await router.dispatch(request(50000...55000))
        try #require(existing.ok)
        player.pause()
        let snapshot = player.lastMeter, previewGeneration = player.fileGeneration
        let oldLoop = player.previewSegment(.processed, at: 2000)?.count
        try #require(oldLoop == 5000)
        assertRejected(await router.dispatch(request(72000...73000)))
        #expect(player.lastMeter == snapshot && player.fileGeneration == previewGeneration
                && player.previewSegment(.processed, at: 2000)?.count == oldLoop)
        // At 24 kHz project rate this selection converts to 70,000...74,000 at 48 kHz.
        let partial = await router.dispatch(request(35000...37000, rate: 24000))
        print("PREVIEW_CLIPPED accepted=\(partial.ok) local=\(player.lastMeter.currentFrame) samples=\(player.previewSegment(.processed, at: 22000)?.count ?? 0)")
        #expect(partial.ok && player.lastMeter.currentFrame == 22000
                && player.previewSegment(.processed, at: 22000)?.count == 2000)

        let shorter = dir.appendingPathComponent("24k.wav")
        try tone(shorter, amplitude: 0.12, rate: 24000)
        try player.loadFiles(originalURL: wav, processedURL: shorter)
        player.selectAB(.processed)
        // Position 47,999 on the 48 kHz clock rounds to EOF on the 24 kHz source.
        #expect(!player.canPlaySelection(.init(frames: 47999...48000, rate: 48000)))
        assertRejected(await router.dispatch(request(47999...48000)))
        // The last real source sample and not a sub-sample interval is valid.
        assertRejected(await router.dispatch(request(47997...47998)))
        let lastSourceSample = await router.dispatch(request(47998...48000))
        print("MIXED_RATE_LAST_SAMPLE accepted=\(lastSourceSample.ok) start=\(player.lastMeter.currentFrame)")
        #expect(lastSourceSample.ok && player.isPlaying && player.lastMeter.currentFrame == 47998)

        #expect(try await db.projectArchive(projectID: pid).json() == archive)
        #expect(try CanonicalJSON.sha256Hex(fileAt: wav) == hash)
    }
}
