import AVFoundation
import Foundation
import StudioFixtures
import Testing
@testable import StudioBackend

@MainActor
struct TransportIntentTests {
    @Test func delayedTransportDelivery() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let db = try DatabaseStore(dbURL: dir.appendingPathComponent("studio.sqlite"))
        let router = try IPCCommandRouter(db: db, backupDirectory: dir.appendingPathComponent("bak"))
        let engine = AVAudioEngine(), player = AudioPlayerService(engine: engine)
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2))
        try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 512)
        defer { player.stop() }
        let queue = QueueManager(db: db, resourceManager: ResourceManager(), fsm: try StateMachineEngine())
        await queue.registerPlaybackAndQueueHandlers(on: router, player: player)
        let create = await router.dispatch(IPCRequestEnvelope(command: "project.create", idempotencyKey: "transport",
            jsonPayload: ["name": .string("Transport"), "type": .string("full_song")]))
        let pid = try #require(create.result?["projectId"])
        let wav = dir.appendingPathComponent("source.wav")
        try BackendTestFixtures.writeProgram(to: wav, seconds: 4, seed: 491)
        let hash = try CanonicalJSON.sha256Hex(fileAt: wav)
        let document = try CanonicalJSON.serialize(["path": wav.path])
        try await db.execute("INSERT INTO assets VALUES('a',?,?,?,?)",
                             params: [.text(pid), .text(hash), .text("loc"), .text(document)])
        let archive = try await db.projectArchive(projectID: pid).json()
        let state = StudioUIState()
        let region: ClosedRange<Int64> = 48000...96000
        let replacement: ClosedRange<Int64> = 120000...168000
        // Hold the actual scoped request until after a newer action. No sleeps,
        // alternate handlers or synthetic success responses.
        func play(_ frame: Int64, selected: Bool = false) -> IPCRequestEnvelope {
            let version = state.liveSelectedVersionID
            let req = IPCRequestEnvelope(command: "playback.play", projectId: pid,
                jsonPayload: ["assetId": .string("a"), "fromFrame": .integer(frame)])
            return player.scopePlay(req, selectedRegion: selected) { state.liveSelectedVersionID == version }
        }
        func seek(_ frame: JSONValue) -> IPCRequestEnvelope {
            player.scopePlayback(IPCRequestEnvelope(command: "playback.seek", projectId: pid,
                jsonPayload: ["frame": frame]))
        }
        func rejected(_ request: IPCRequestEnvelope) async {
            let before = player.lastMeter, generation = player.fileGeneration
            let result = await router.dispatch(request)
            #expect(!result.ok && result.error?.code == "SCOPE_MISMATCH")
            #expect(player.lastMeter == before && player.fileGeneration == generation)
        }
        let lateLoad = play(6000)
        let initialSeek = await router.dispatch(seek(.integer(21000)))
        #expect(initialSeek.ok)
        await rejected(lateLoad)
        #expect(!player.isPlaying && player.lastMeter.totalFrames == 0)
        let fallback = play(6000)
        let loaded = await router.dispatch(fallback)
        #expect(loaded.ok && player.isCurrentPlayback(fallback) && player.isPlaying)
        #expect(player.lastMeter.totalFrames == 192000 && player.lastMeter.currentFrame == 6000)
        player.pause()
        let pending = play(6000)
        let completed = await router.dispatch(seek(.integer(21000)))
        #expect(completed.ok && player.lastMeter.currentFrame == 21000)
        await rejected(pending)
        #expect(!player.isPlaying && player.lastMeter.currentFrame == 21000)
        print("Seek wins: \(player.lastMeter.currentFrame)/\(player.lastMeter.totalFrames), playing=\(player.isPlaying)")

        for change in ["move", "clear", "changeBack", "clearBack"] {
            player.setSelectionLoop(region)
            let pending = play(region.lowerBound, selected: true)
            player.setSelectionLoop(change.hasPrefix("clear") ? nil : replacement)
            if change.hasSuffix("Back") { player.setSelectionLoop(region) }
            await rejected(pending)
            #expect(!player.isPlaying && player.lastMeter.currentFrame == 21000)
        }
        let unchanged = play(region.lowerBound, selected: true)
        player.setSelectionLoop(region)
        state.currentRoute = .mixer
        let start = await router.dispatch(unchanged)
        #expect(start.ok && player.isPlaying && player.lastMeter.currentFrame == region.lowerBound)
        player.pause()
        let full = play(7000)
        player.setSelectionLoop(replacement)
        player.setSelectionLoop(nil)
        let malformed = await router.dispatch(seek(.string("invalid")))
        let negative = await router.dispatch(seek(.integer(-1)))
        #expect(!malformed.ok && !negative.ok && player.isCurrentPlayback(full))
        let stale = player.scopeSeek(IPCRequestEnvelope(command: "playback.seek", projectId: pid,
            jsonPayload: ["frame": .integer(32000)])) { state.liveSelectedTrackID == nil }
        state.liveSelectedTrackID = "next"
        await rejected(stale)
        let result = await router.dispatch(full)
        #expect(result.ok && player.isPlaying && player.lastMeter.currentFrame == 7000)

        let superseded = play(1000), olderSeek = seek(.integer(3000)), newest = play(15000)
        await rejected(superseded)
        await rejected(olderSeek)
        let accepted = await router.dispatch(newest)
        #expect(accepted.ok && player.isPlaying && player.lastMeter.currentFrame == 15000)
        let beforeVersion = play(19000)
        state.liveSelectedVersionID = "new"
        await rejected(beforeVersion)
        let previous = seek(.integer(1000))
        let latest = seek(.integer(3000))
        await rejected(previous)
        let moved = await router.dispatch(latest)
        #expect(moved.ok && player.isPlaying && player.lastMeter.currentFrame == 3000)
        let wire = try JSONDecoder().decode(IPCRequestEnvelope.self, from: JSONEncoder().encode(latest))
        #expect(wire.nativePlaybackToken == nil && wire.payload == ["frame": "3000"])
        let pauseRequest = IPCRequestEnvelope(command: "playback.pause", jsonPayload: [:])
        func pause() -> IPCRequestEnvelope { player.scopePause(pauseRequest) { true } }

        let startBeforePause = await router.dispatch(play(6000))
        try #require(startBeforePause.ok && player.isPlaying && player.lastMeter.currentFrame == 6000)
        player.setSelectionLoop(region)
        let queuedRegion = play(region.lowerBound, selected: true)
        let pauseBeforeOldPlay = pause()
        await rejected(queuedRegion)  // IPC may not have acknowledged Pause yet.
        let paused = await router.dispatch(pauseBeforeOldPlay)
        #expect(paused.ok && !player.isPlaying && player.lastMeter.currentFrame == 6000)
        print("Pause wins: frame=\(player.lastMeter.currentFrame) playing=\(player.isPlaying)")

        let delayedPause = pause()
        let nextPlay = await router.dispatch(play(6000))
        await rejected(delayedPause)
        #expect(nextPlay.ok && player.isPlaying && player.lastMeter.currentFrame == 6000)

        let pauseBeforeSeek = pause()
        let subsequentSeek = await router.dispatch(seek(.integer(21000)))
        let pauseReply = await router.dispatch(pauseBeforeSeek)
        #expect(pauseReply.ok && subsequentSeek.ok && !player.isPlaying && player.lastMeter.currentFrame == 21000)

        // Exercise the wire/legacy Pause too: it must cancel a scoped Play.
        let lateLegacy = play(48000)
        let legacyPause = await router.dispatch(pauseRequest)
        await rejected(lateLegacy)
        #expect(legacyPause.ok && !player.isPlaying && player.lastMeter.currentFrame == 21000)

        player.setSelectionLoop(nil)
        let clip = dir.appendingPathComponent("preview.wav")
        try BackendTestFixtures.writeProgram(to: clip, seconds: 0.5, seed: 492)
        for preview in [false, true] {
            if preview {
                try player.loadPreview(originalURL: wav, processedURL: clip, projectID: pid,
                                       sampleRate: 48000, startFrame: 48000, endFrame: 72000, originalOffsetFrames: 0)
            }
            let resume = await router.dispatch(play(6000))
            let total = player.lastMeter.totalFrames
            #expect(resume.ok && player.isPlaying && total == (preview ? 24000 : 192000))
            let middle = await router.dispatch(seek(.integer(total / 2)))
            #expect(middle.result?["frame"] == String(total / 2)
                    && player.isPlaying && player.lastMeter.currentFrame == total / 2)

            // Use the same 100% -> frame conversion as the timeline slider.
            state.livePlaybackTotalFrames = total
            var seekFrame: Int64?
            state.liveCommandHandler = { command, body in
                if command == "playback.seek" { seekFrame = body["frame"].flatMap(Int64.init) }
            }
            state.seekPlayback(to: 1)
            state.liveCommandHandler = nil
            let endFrame = try #require(seekFrame)
            #expect(endFrame == total)
            let end = await router.dispatch(seek(.integer(endFrame)))
            #expect(end.ok && end.result?["frame"] == String(total)
                    && player.lastMeter.currentFrame == total && !player.isPlaying)
            print("Seek end preview=\(preview): ipc=\(end.result?["frame"] ?? "?") player=\(player.lastMeter.currentFrame) playing=\(player.isPlaying)")
            let beyond = await router.dispatch(seek(.integer(total + 100)))
            #expect(beyond.result?["frame"] == String(total) && player.lastMeter.currentFrame == total && !player.isPlaying)

            let replay = player.scopePlay(IPCRequestEnvelope(command: "playback.play", projectId: pid,
                jsonPayload: ["assetId": .string("a")])) { true }
            let restarted = await router.dispatch(replay)
            #expect(restarted.ok && player.isPlaying && player.lastMeter.currentFrame == 0)
        }
        #expect(state.liveSelectedVersionID == "new" && state.liveSelectedTrackID == "next")
        player.stop()
        #expect(!player.isPlaying && player.lastMeter.currentFrame == 0)
        let end = try await db.projectArchive(projectID: pid).json()
        #expect(end == archive)
        #expect(try CanonicalJSON.sha256Hex(fileAt: wav) == hash)
    }
}
