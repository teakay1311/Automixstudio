import AVFoundation
import Foundation
import StudioFixtures
import Testing
@testable import StudioBackend

@MainActor
struct PlaybackLayerTests {
    private func files(in root: URL) throws -> [URL] {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return try [("a", 1.0), ("b", 1.5), ("solo", 0.75), ("preview", 0.5)].enumerated().map { index, row in
            let url = root.appendingPathComponent(row.0 + ".wav")
            try BackendTestFixtures.writeProgram(to: url, seconds: row.1, seed: UInt64(85 + index))
            return url
        }
    }

    @Test(arguments: [true, false])
    func bOnlyAndNestedPreview(normalFirst: Bool) throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let urls = try files(in: root)
        let engine = AVAudioEngine(), player = AudioPlayerService(engine: engine)
        try player.loadFiles(originalURL: nil, processedURL: urls[1])
        player.selectAB(.processed, loudnessMatchDB: -6, timeSync: false)
        let stereo = try #require(AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2))
        try engine.enableManualRenderingMode(.offline, format: stereo, maximumFrameCount: 512)
        defer { player.stop() }
        func hear() throws -> [Float] {
            let pcm = try #require(AVAudioPCMBuffer(pcmFormat: stereo, frameCapacity: 512))
            try player.play(fromFrame: 0)
            for _ in 0..<8 {
                let status = try engine.renderOffline(512, to: pcm)
                #expect(status == .success)
            }
            player.pause()
            return Array(UnsafeBufferPointer(start: pcm.floatChannelData![0], count: Int(pcm.frameLength)))
        }
        let reference = try hear()
        #expect(reference.contains { abs($0) > 0.01 })
        try player.setAuditionSource(urls[2], trackID: "t")
        #expect(!player.hasOriginal && player.hasProcessed && player.lastMeter.totalFrames == 36000)
        func preview(_ end: Int64) throws {
            try player.loadPreview(originalURL: urls[0], processedURL: urls[3], projectID: "P", sampleRate: 48000,
                                   startFrame: 0, endFrame: end, originalOffsetFrames: 0)
        }
        try preview(24000)
        player.selectAB(.original)
        try preview(24000)
        player.selectAB(.original)
        try player.seek(toFrame: 7000)
        let generation = player.fileGeneration
        #expect(throws: (any Error).self) { try preview(23000) }
        #expect(player.selectedStream == .original && player.fileGeneration == generation)
        if normalFirst {
            try player.setAuditionSource(nil)
            #expect(player.previewProjectID == "P" && player.lastMeter.currentFrame == 7000)
            #expect(player.fileGeneration == generation && player.selectedStream == .original)
            player.exitPreview()
        } else {
            player.exitPreview()
            #expect(player.auditionTrackID == "t" && player.lastMeter.totalFrames == 36000)
            #expect(!player.hasOriginal && player.selectedStream == .processed)
            try player.setAuditionSource(nil)
        }
        #expect(player.previewProjectID == nil && player.auditionTrackID == nil)
        #expect(!player.hasOriginal && player.hasProcessed && player.lastMeter.totalFrames == 72000)
        #expect(player.selectedStream == .processed && !player.isPlaying)
        #expect(player.loudnessMatchGainDB == -6 && !player.timeSyncEnabled)
        let restored = try hear()
        let delta = zip(reference, restored).map { abs($0 - $1) }.max()
        print("Restored B: normalFirst=\(normalFirst), maxPCMDelta=\(delta ?? -1)")
        #expect((delta ?? 1) < 0.00001)
    }

    @Test func previewFirstAndExplicitPreferences() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let urls = try files(in: root)
        let player = AudioPlayerService()
        try player.loadFiles(originalURL: urls[0], processedURL: urls[1])
        player.selectAB(.original, loudnessMatchDB: -6, timeSync: false)
        try player.loadPreview(originalURL: urls[0], processedURL: urls[3], projectID: "P", sampleRate: 48000,
                               startFrame: 0, endFrame: 24000, originalOffsetFrames: 0)
        try player.seek(toFrame: 1234)
        try player.setAuditionSource(urls[2], trackID: "t")
        #expect(player.selectedStream == .processed && player.lastMeter.currentFrame == 1234)
        #expect(player.exitPreview() == .original)
        #expect(player.lastMeter.totalFrames == 36000 && !player.isPlaying)
        #expect(player.loudnessMatchGainDB == -6 && !player.timeSyncEnabled)
        player.selectAB(.processed, loudnessMatchDB: -2, timeSync: true)
        #expect(player.lastMeter.totalFrames == 36000)
        try player.setAuditionSource(nil)
        #expect(player.lastMeter.totalFrames == 72000 && player.selectedStream == .processed)
        #expect(player.loudnessMatchGainDB == -2 && player.timeSyncEnabled)
        let ui = StudioUIState()
        ui.liveMixResult = LiveMixResultItem(versionId: "v", mixPath: "", masterPath: "b", achievedLUFS: -8,
                                             truePeakDBTP: nil, qcOverall: "PASS", profile: "")
        // A master-only LUFS value is not a measured A/B pair, regardless of the -14 target.
        #expect(ui.playbackMatchDB == 0 && ui.liveLoudnessStatus == "unavailable")
        ui.isLoudnessMatched = false
        #expect(ui.playbackMatchDB == 0)
    }

    @Test func staleNativeCommandsCannotReinstallOldAudio() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let urls = try files(in: root)
        let db = try DatabaseStore(dbURL: root.appendingPathComponent("test.sqlite"))
        let router = try IPCCommandRouter(db: db, backupDirectory: root.appendingPathComponent("bak"))
        let engine = AVAudioEngine(), player = AudioPlayerService(engine: engine)
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2))
        try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 512)
        defer { player.stop() }
        let queue = QueueManager(db: db, resourceManager: ResourceManager(), fsm: try StateMachineEngine())
        await queue.registerPlaybackAndQueueHandlers(on: router, player: player)
        let created = await router.dispatch(IPCRequestEnvelope(command: "project.create", idempotencyKey: "create",
            jsonPayload: ["name": .string("Layers"), "type": .string("full_song")]))
        let pid = try #require(created.result?["projectId"])
        let doc = try CanonicalJSON.serialize(["path": urls[2].path])
        try await db.executeBatch([
            ("INSERT INTO buses VALUES('main',?,NULL,'{\"kind\":\"master\"}')", [.text(pid)]),
            ("INSERT INTO assets VALUES('asset',?,?,?,?)", [.text(pid), .text(try CanonicalJSON.sha256Hex(fileAt: urls[2])), .text("token"), .text(doc)]),
            ("INSERT INTO tracks VALUES('t',?,'asset','main','{}')", [.text(pid)])])
        func solo() -> IPCRequestEnvelope {
            player.scopePlayback(IPCRequestEnvelope(command: "playback.setAudition", projectId: pid,
                jsonPayload: ["targetId": .string("t"), "mode": .string("solo")]))
        }
        try player.loadFiles(originalURL: nil, processedURL: urls[1])
        let stale = solo()
        let fresh = solo()
        let superseded = await router.dispatch(stale)
        #expect(!superseded.ok && player.auditionTrackID == nil)
        let active = await router.dispatch(fresh)
        #expect(active.ok && player.auditionTrackID == "t")
        try player.loadPreview(originalURL: urls[0], processedURL: urls[3], projectID: pid, sampleRate: 48000,
                               startFrame: 0, endFrame: 24000, originalOffsetFrames: 0)
        let previous = solo()
        let lateAB = player.scopePlayback(IPCRequestEnvelope(command: "playback.selectAB", projectId: pid,
            jsonPayload: ["side": .string("A")]))
        try player.loadFiles(originalURL: urls[0], processedURL: urls[1])
        player.selectAB(.processed, loudnessMatchDB: -6, timeSync: false)
        let oldSolo = await router.dispatch(previous)
        let oldSide = await router.dispatch(lateAB)
        #expect(!oldSolo.ok && !oldSide.ok)
        #expect(player.exitPreview() == nil && player.auditionTrackID == nil)
        #expect(player.selectedStream == .processed && player.lastMeter.totalFrames == 72000)
        let side = await router.dispatch(player.scopePlayback(IPCRequestEnvelope(command: "playback.selectAB",
            projectId: pid, jsonPayload: ["side": .string("A")])))
        #expect(side.ok && player.selectedStream == .original)
        #expect(player.loudnessMatchGainDB == -6 && !player.timeSyncEnabled)
        func scopedPlay() -> IPCRequestEnvelope {
            player.scopePlayback(IPCRequestEnvelope(command: "playback.play", projectId: pid,
                jsonPayload: ["assetId": .string("asset"), "fromFrame": .integer(2000)]))
        }
        // Deliver after the switch: never populate the empty project with the old asset.
        let oldPlay = scopedPlay()
        try player.loadFiles(originalURL: nil, processedURL: nil)
        try player.setAuditionSource(nil)
        let rejected = await router.dispatch(oldPlay)
        #expect(!rejected.ok && player.lastMeter.totalFrames == 0 && !player.isPlaying)

        let initial = scopedPlay()
        let started = await router.dispatch(initial)
        #expect(started.ok && player.isCurrentPlayback(initial) && player.isPlaying)
        #expect(player.lastMeter.totalFrames == 36000 && player.lastMeter.currentFrame == 2000)
        let oldStart = scopedPlay()
        try player.loadFiles(originalURL: nil, processedURL: urls[1])
        try player.play(fromFrame: 9000)
        let delayed = await router.dispatch(oldStart)
        #expect(!delayed.ok && player.isPlaying && player.lastMeter.currentFrame == 9000)
        #expect(player.lastMeter.totalFrames == 72000)
        let current = await router.dispatch(scopedPlay())
        #expect(current.ok && player.isPlaying && player.lastMeter.currentFrame == 2000)
        #expect(player.lastMeter.totalFrames == 72000 && !player.hasOriginal)
    }
}
