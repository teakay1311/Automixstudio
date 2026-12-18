import AVFoundation
import Foundation
import Testing
import StudioFixtures
@testable import StudioBackend

@MainActor
struct PlaybackPairVerificationTests {
    private func fixture() throws -> (URL, URL, URL, AudioPlayerService, AVAudioEngine, PlaybackLoudnessMeasurement) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let a = root.appendingPathComponent("A.wav"), b = root.appendingPathComponent("B.wav")
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2))
        for (url, amplitude) in [(a, Float(0.1)), (b, Float(0.2))] {
            let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 48000))
            buffer.frameLength = 48000
            for c in 0..<2 { for i in 0..<48000 {
                buffer.floatChannelData![c][i] = amplitude * sin(Float(i) * 2 * .pi * 440 / 48000)
            } }
            try AVAudioFile(forWriting: url, settings: format.settings).write(from: buffer)
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_700_000_000)], ofItemAtPath: url.path)
        }
        let engine = AVAudioEngine(), player: AudioPlayerService
        player = AudioPlayerService(engine: engine)
        try player.loadFiles(originalURL: a, processedURL: b)
        player.selectMatchedAB(.processed, enabled: true)
        let measured = PlaybackLoudnessMeasurement(gainA: 0, gainB: -6.0206, reason: nil,
            sourceHashes: try [a,b].map { try CanonicalJSON.sha256Hex(fileAt: $0) })
        player.finishLoudnessMeasurement(try #require(player.beginLoudnessMeasurement()), result: measured)
        try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 1024)
        return (root,a,b,player,engine,measured)
    }

    @Test func playRendersUnityThenVerifiesPinnedHashesAndRejectsSameMetadataReplacement() async throws {
        let (root,_,b,player,engine,measured) = try fixture()
        defer { player.stop(); engine.disableManualRenderingMode(); try? FileManager.default.removeItem(at: root) }
        let db = try DatabaseStore(dbURL: root.appendingPathComponent("test.sqlite")), bridge: AudioEngineBridge
        bridge = AudioEngineBridge(db: db)
        let before = try Data(contentsOf: b)
        try player.play()
        #expect(player.isPlaying && player.matchingGains.b == 0)
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: engine.manualRenderingFormat, frameCapacity: 1024))
        try #require(try engine.renderOffline(1024, to: buffer) == .success)
        let peak = Array(UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength))).map { abs($0) }.max()!
        #expect(abs(peak - 0.2) < 0.0001)
        let verify = try #require(player.beginLoudnessMeasurement())
        #expect(verify.isVerification && verify.cachedMeasurement?.sourceHashes == measured.sourceHashes)
        let result = await bridge.verifyPlaybackPair(verify)
        #expect(result.reason == nil)
        player.pause()
        player.finishLoudnessMeasurement(verify, result: result)
        #expect(!player.isPlaying && player.matchingGains.b < -6)
        // Preserve size/inode/mtime: only the pinned content digest can detect this edit.
        let attrs = try FileManager.default.attributesOfItem(atPath: b.path)
        var changed = before; changed[changed.count - 8] ^= 1
        let handle = try FileHandle(forWritingTo: b)
        try handle.write(contentsOf: changed); try handle.close()
        try FileManager.default.setAttributes([.modificationDate: try #require(attrs[.modificationDate])], ofItemAtPath: b.path)
        #expect(try PlaybackLoudnessRequest.Source.identity(at: b) == verify.sources[1].identity)
        try player.play()
        #expect(player.matchingGains.b == 0)
        let changedRequest = try #require(player.beginLoudnessMeasurement())
        let rejected = await bridge.verifyPlaybackPair(changedRequest)
        #expect(rejected.reason == "changed")
        player.finishLoudnessMeasurement(changedRequest, result: rejected)
        #expect(player.loudnessStatus == "unavailable" && player.matchingGains.b == 0)
        #expect(player.beginLoudnessMeasurement() == nil)
        #expect(try Data(contentsOf: b) == changed)
        print("PAIR_VERIFY_PCM unityPeak", peak, "sameMetadataReplacement", player.loudnessStatus)
        await bridge.stopWorker()
    }

    @Test func timeoutCancellationToggleAndLateResultsNeverRestoreStaleGain() async throws {
        let (root,_,b,player,engine,measured) = try fixture()
        defer { player.stop(); engine.disableManualRenderingMode(); try? FileManager.default.removeItem(at: root) }
        try player.play()
        var expired = try #require(player.beginLoudnessMeasurement())
        expired.deadline = .now.advanced(by: .seconds(-1))
        player.finishLoudnessMeasurement(expired, result: measured)
        #expect(player.loudnessStatus == "verificationFailed" && player.matchingGains.b == 0)
        #expect(player.beginLoudnessMeasurement() == nil) // No background retry loop.
        player.pause(); try player.play()
        let cancelled = try #require(player.beginLoudnessMeasurement())
        player.cancelLoudnessMeasurement(cancelled)
        player.finishLoudnessMeasurement(cancelled, result: measured)
        #expect(player.loudnessStatus == "verificationFailed" && player.matchingGains.b == 0)
        player.pause(); try player.play()
        let retry = try #require(player.beginLoudnessMeasurement())
        let generation = player.fileGeneration
        try player.seek(toFrame: 12000)
        #expect(player.isCurrentLoudnessRequest(retry) && player.fileGeneration == generation)
        player.selectMatchedAB(.processed, enabled: false)
        player.finishLoudnessMeasurement(retry, result: measured)
        #expect(player.matchingGains.b == 0)
        player.selectMatchedAB(.processed, enabled: true)
        let final = try #require(player.beginLoudnessMeasurement())
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(60)], ofItemAtPath: b.path)
        player.finishLoudnessMeasurement(final, result: measured)
        #expect(player.loudnessStatus == "unavailable" && player.matchingGains.b == 0)
        player.selectMatchedAB(.processed, enabled: false)
        player.selectMatchedAB(.processed, enabled: true)
        #expect(player.beginLoudnessMeasurement() == nil)
    }

    @Test func bridgeHonorsExpiredAndCancelledVerificationWithoutWorkerOrMutation() async throws {
        let (root,_,_,player,engine,measured) = try fixture()
        defer { player.stop(); engine.disableManualRenderingMode(); try? FileManager.default.removeItem(at: root) }
        let db = try DatabaseStore(dbURL: root.appendingPathComponent("test.sqlite")), bridge: AudioEngineBridge
        bridge = AudioEngineBridge(db: db)
        try player.play()
        var request = try #require(player.beginLoudnessMeasurement())
        request.deadline = .now.advanced(by: .seconds(-1))
        #expect(await bridge.verifyPlaybackPair(request).reason == "verificationFailed")
        request.deadline = .now.advanced(by: .seconds(10))
        let value = request
        let task = Task { @MainActor in
            withUnsafeCurrentTask { $0?.cancel() }
            return await bridge.verifyPlaybackPair(value)
        }
        #expect(await task.value.reason == "verificationFailed")
        #expect(measured.sourceHashes == request.cachedMeasurement?.sourceHashes)
        #expect(try await db.query("PRAGMA integrity_check") == [[.text("ok")]])
        await bridge.stopWorker()
    }

    @Test func watchdogIncludesLaunchAndCancellationLeavesOtherSessionRunning() async throws {
        let (root,_,_,player,engine,_) = try fixture()
        defer { player.stop(); engine.disableManualRenderingMode(); try? FileManager.default.removeItem(at: root) }
        let db = try DatabaseStore(dbURL: root.appendingPathComponent("test.sqlite"))
        let other = AudioEngineBridge(db: db)
        try await other.ensureWorkerRunning()
        let runtime = try #require(RuntimeLocator.python(repoRoot: RegistryLoader.locateRepoRoot()))
        func fakeRoot(_ name: String, delayHello: Bool) throws -> URL {
            let repo = root.appendingPathComponent(name)
            let bin = repo.appendingPathComponent("AudioEngine/.venv/bin")
            try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
            try FileManager.default.createSymbolicLink(at: bin.appendingPathComponent("python"), withDestinationURL: runtime.executable)
            try Data().write(to: repo.appendingPathComponent("AudioEngine/__init__.py"))
            let script = """
            import json, os, struct, sys, time
            while True:
                header = sys.stdin.buffer.read(4)
                if not header: break
                msg = json.loads(sys.stdin.buffer.read(struct.unpack('<I', header)[0]))
                if msg['op'] == 'hello':
                    time.sleep(10 if \(delayHello ? "True" : "False") else 0)
                else:
                    open('started', 'w').close()
                    time.sleep(10)
                value = dict(ok=True, version='6.0', seq=msg['seq'], launchToken=msg['launchToken'])
                body = json.dumps(value).encode()
                sys.stdout.buffer.write(struct.pack('<I', len(body)) + body)
                sys.stdout.buffer.flush()
            """
            try script.write(to: repo.appendingPathComponent("AudioEngine/worker_main.py"), atomically: true, encoding: .utf8)
            return repo
        }
        try player.play()
        var request = try #require(player.beginLoudnessMeasurement())
        request.deadline = .now.advanced(by: .milliseconds(200))
        let slowLaunch = AudioEngineBridge(db: db, repoRoot: try fakeRoot("slow-launch", delayHello: true))
        let start = ContinuousClock.now
        #expect(await slowLaunch.verifyPlaybackPair(request).reason == "verificationFailed")
        #expect(start.duration(to: .now) < .seconds(2))
        let repo = try fakeRoot("slow-read", delayHello: false)
        let slowRead = AudioEngineBridge(db: db, repoRoot: repo)
        request.deadline = .now.advanced(by: .seconds(10))
        let value = request
        let task = Task { await slowRead.verifyPlaybackPair(value) }
        for _ in 0..<100 {
            if FileManager.default.fileExists(atPath: repo.appendingPathComponent("started").path) { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(FileManager.default.fileExists(atPath: repo.appendingPathComponent("started").path))
        let cancel = ContinuousClock.now
        task.cancel()
        #expect(await task.value.reason == "verificationFailed")
        #expect(cancel.duration(to: .now) < .seconds(2))
        let hello = try await other.callWorkerData(jsonData: Data(#"{"op":"hello"}"#.utf8))
        #expect(try JSONSerialization.jsonObject(with: hello) as? [String: Any] != nil)
        await slowLaunch.stopWorker(); await slowRead.stopWorker(); await other.stopWorker()
        print("PAIR_VERIFY_BOUNDED launch-ms", start.duration(to: .now), "cancel-ms", cancel.duration(to: .now))
    }
}
