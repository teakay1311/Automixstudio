import AVFoundation
import Foundation
import Testing
import StudioFixtures
@testable import StudioBackend

@MainActor
struct R1R2ReviewRangeProbe {
    @Test func realMeasuredRangeFailureMustReachExistingUserMessage() async throws {
        let base = try #require(ProcessInfo.processInfo.environment["AUTOMIX_QA_ROOT"])
        let root = URL(fileURLWithPath: base).appendingPathComponent("range")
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
        var response = IPCResponseEnvelope.success(requestId: "range", result: ["snapshotHash": snapshot, "previewPath": b.path])
        response.previewPair = .init(project: "P", revision: 0, snapshotHash: snapshot, start: 0,
            frames: 48000, rate: 48000, baseline: a, processed: b, baselineHash: hashes[0], processedHash: hashes[1])
        let player = AudioPlayerService()
        try player.loadPreview(response: response, projectID: "P", revision: 0, sampleRate: 48000, startFrame: 0, endFrame: 48000)
        player.selectMatchedAB(.processed, enabled: true)
        let request = try #require(player.beginLoudnessMeasurement())
        let db = try DatabaseStore(dbURL: root.appendingPathComponent("studio.sqlite"))
        let bridge = AudioEngineBridge(db: db)
        let result = try await bridge.measurePlaybackPair(request, projectID: "P", versionID: nil)
        try #require(result.reason == "range")
        player.finishLoudnessMeasurement(request, result: result)
        let control = ProcessInfo.processInfo.environment["REVIEW_RANGE_CONTROL"] == "1"
        let state = StudioUIState()
        state.liveLoudnessStatus = player.loudnessStatus
        state.liveLoudnessReason = control ? result.reason! : player.loudnessReason
        state.language = .vi
        let vi = state.loudnessStatusText
        state.language = .en
        let en = state.loudnessStatusText
        print("REVIEW_RANGE control", control, "worker", result.reason!, "player", player.loudnessReason,
              "gain", player.matchingGains.b, "VI", vi, "EN", en)
        #expect(player.loudnessStatus == "unavailable" && player.matchingGains.a == 0 && player.matchingGains.b == 0)
        #expect(try [a,b].map { try CanonicalJSON.sha256Hex(fileAt: $0) } == hashes)
        #expect(state.liveLoudnessReason == "range", "Preserve measured safety refusal reason")
        #expect(vi == "Chênh lệch quá lớn để cân độ to an toàn.")
        #expect(en == "The loudness difference exceeds the safe matching range.")
        #expect(try await db.query("PRAGMA integrity_check") == [[.text("ok")]])
        #expect(try await db.query("PRAGMA foreign_key_check").isEmpty)
        await bridge.stopWorker()
    }
}
