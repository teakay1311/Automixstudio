import AVFoundation
import Foundation
import Testing
@testable import StudioBackend

@MainActor
struct RangeReasonPCMReviewProbe {
    @Test func realRangeRefusalRemainsUnityDuringPlaybackAndMatchingToggle() async throws {
        let base = try #require(ProcessInfo.processInfo.environment["AUTOMIX_QA_ROOT"])
        let root = URL(fileURLWithPath: base).appendingPathComponent("pcm-range")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let a = root.appendingPathComponent("A.wav"), b = root.appendingPathComponent("B.wav")
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2))
        for (url, amplitude) in [(a, Float(0.001)), (b, Float(0.1))] {
            let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 48000))
            buffer.frameLength = 48000
            for c in 0..<2 { for i in 0..<48000 {
                buffer.floatChannelData![c][i] = amplitude * sin(Float(i) * 2 * .pi * 440 / 48000)
            } }
            try AVAudioFile(forWriting: url, settings: format.settings).write(from: buffer)
        }
        let hashes = try [a,b].map { try CanonicalJSON.sha256Hex(fileAt: $0) }
        let snapshot = String(repeating: "a", count: 64)
        var response = IPCResponseEnvelope.success(requestId: "pcm-range", result: ["snapshotHash": snapshot, "previewPath": b.path])
        response.previewPair = .init(project: "P", revision: 0, snapshotHash: snapshot, start: 0,
            frames: 48000, rate: 48000, baseline: a, processed: b, baselineHash: hashes[0], processedHash: hashes[1])
        let engine = AVAudioEngine(), player: AudioPlayerService
        player = AudioPlayerService(engine: engine)
        try player.loadPreview(response: response, projectID: "P", revision: 0, sampleRate: 48000, startFrame: 0, endFrame: 48000)
        player.selectMatchedAB(.processed, enabled: true)
        let request = try #require(player.beginLoudnessMeasurement())
        let db = try DatabaseStore(dbURL: root.appendingPathComponent("studio.sqlite"))
        let bridge = AudioEngineBridge(db: db)
        let result = try await bridge.measurePlaybackPair(request, projectID: "P", versionID: nil)
        await bridge.stopWorker()
        try #require(result.reason == "range")
        player.finishLoudnessMeasurement(request, result: result)
        try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 1024)
        defer { player.stop(); engine.disableManualRenderingMode() }
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1024))
        try player.play()
        var peaks: [Float] = []
        for enabled in [true,false,true] {
            player.selectMatchedAB(.processed, enabled: enabled)
            #expect(player.beginLoudnessMeasurement() == nil)
            #expect(player.loudnessReason == "range" && player.loudnessStatus == "unavailable")
            #expect(player.matchingGains.a == 0 && player.matchingGains.b == 0)
            try #require(try engine.renderOffline(1024, to: buffer) == .success)
            let peak = Array(UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength))).map { abs($0) }.max()!
            #expect(abs(peak - 0.1) < 0.0001)
            peaks.append(peak)
        }
        #expect(try [a,b].map { try CanonicalJSON.sha256Hex(fileAt: $0) } == hashes)
        #expect(try await db.query("PRAGMA integrity_check") == [[.text("ok")]])
        #expect(try await db.query("PRAGMA foreign_key_check").isEmpty)
        print("REVIEW_RANGE_UNITY_PCM measuredReason", result.reason ?? "nil", "playerReason", player.loudnessReason,
              "peaks", peaks, "expected", 0.1, "noNewMeasurement", player.beginLoudnessMeasurement() == nil)
    }
}
