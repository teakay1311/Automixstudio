import AVFoundation
import Foundation
import Testing
import StudioFixtures
@testable import StudioBackend

@MainActor
struct QuickPreviewClockTests {
    @Test func offlineABReadsTheSameImpulseAcrossBothClocks() throws {
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temp) }
        let a = temp.appendingPathComponent("A.wav"), b = temp.appendingPathComponent("B.wav")
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2))
        for (url, length, marker) in [(a, 72000, 36064), (b, 24000, 12064)] {
            let pcm = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(length)))
            pcm.frameLength = pcm.frameCapacity
            for channel in 0..<2 {
                pcm.floatChannelData![channel].initialize(repeating: 0, count: length)
                pcm.floatChannelData![channel][marker] = 0.4
            }
            let file = try AVAudioFile(forWriting: url, settings: format.settings)
            try file.write(from: pcm)
        }
        let engine = AVAudioEngine()
        let player = AudioPlayerService(engine: engine)
        try player.loadPreview(originalURL: a, processedURL: b, projectID: "P", sampleRate: 48000,
                               startFrame: 24000, endFrame: 48000, originalOffsetFrames: 0)
        try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 1024)
        defer { player.stop() }
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1024))
        for side in [PlaybackStreamKind.original, .processed] {
            player.selectAB(side)
            try player.seek(toFrame: 12000)
            try player.play()
            let status = try engine.renderOffline(1024, to: buffer)
            #expect(status == .success)
            let peak = (0..<Int(buffer.frameLength)).first { abs(buffer.floatChannelData![0][$0]) > 0.01 }
            #expect(peak == 64)
            player.pause()
            #expect(player.lastMeter.currentFrame > 12000 && player.lastMeter.currentFrame <= 13024)
        }
    }

    @Test func previewUsesLocalClockAndRestoresFullSong() throws {
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temp) }
        let a = temp.appendingPathComponent("A.wav"), b = temp.appendingPathComponent("B.wav")
        try BackendTestFixtures.writeProgram(to: a, seconds: 1.5, seed: 42)
        try BackendTestFixtures.writeProgram(to: b, seconds: 0.5, seed: 123)
        let player = AudioPlayerService()
        try player.loadFiles(originalURL: a, processedURL: nil)
        #expect(player.lastMeter.totalFrames == 72000)
        try player.loadPreview(originalURL: a, processedURL: b, projectID: "P", sampleRate: 48000,
                               startFrame: 24000, endFrame: 48000, originalOffsetFrames: 0)
        #expect(player.lastMeter.totalFrames == 24000)
        let state = StudioUIState()
        state.livePlaybackTotalFrames = player.lastMeter.totalFrames
        var seek = "-1"
        state.liveCommandHandler = { command, body in
            if command == "playback.seek" { seek = body["frame"] ?? "-1" }
        }
        state.seekPlayback(to: 0.5)
        try player.seek(toFrame: Int64(seek) ?? -1)
        #expect(player.lastMeter.currentFrame == 12000)
        for side in [PlaybackStreamKind.original, .processed, .original] {
            player.selectAB(side)
            #expect(player.lastMeter.currentFrame == 12000)
            let segment = try #require(player.previewSegment(side, at: player.lastMeter.currentFrame))
            #expect(segment.start == (side == .original ? 36000 : 12000))
            #expect(segment.count == 12000 && segment.delay == 0)
        }
        #expect(player.setSelectionLoop(24000...48000) == 0)
        #expect(player.setSelectionLoop(30000...42000) == 6000)
        #expect(player.previewSegment(.original, at: 6000)?.count == 12000)
        #expect(player.previewSegment(.processed, at: 18000) == nil)
        player.setSelectionLoop(nil)
        try player.seek(toFrame: 36000)
        #expect(player.lastMeter.currentFrame == 24000 && !player.isPlaying)
        #expect(player.previewSegment(.processed, at: 24000) == nil)
        let generation = player.fileGeneration
        player.exitPreview()
        #expect(player.fileGeneration != generation && player.previewProjectID == nil)
        #expect(player.lastMeter.totalFrames == 72000 && player.lastMeter.currentFrame == 0)
        try player.seek(toFrame: 36000)
        #expect(player.lastMeter.currentFrame == 36000)
        for offset: Int64 in [-4800, 4800] {
            try player.loadPreview(originalURL: a, processedURL: b, projectID: "P", sampleRate: 48000,
                                   startFrame: 24000, endFrame: 48000, originalOffsetFrames: offset)
            #expect(player.previewSegment(.original, at: 12000)?.start == 36000 - offset)
            #expect(player.previewSegment(.processed, at: 12000)?.start == 12000)
        }
        try player.loadPreview(originalURL: a, processedURL: b, projectID: "P", sampleRate: 48000,
                               startFrame: 0, endFrame: nil, originalOffsetFrames: 4800)
        #expect(player.previewSegment(.original, at: 0)?.delay == 4800)
        #expect(player.previewSegment(.original, at: 0)?.count == 19200)
        #expect(player.previewSegment(.processed, at: 0)?.count == 24000)
        let before = player.fileGeneration
        #expect(throws: (any Error).self) {
            try player.loadPreview(originalURL: a, processedURL: b, projectID: "P", sampleRate: 48000,
                                   startFrame: 0, endFrame: 23999, originalOffsetFrames: 0)
        }
        #expect(player.fileGeneration == before)
        try player.loadFiles(originalURL: nil, processedURL: nil)
        #expect(player.lastMeter.totalFrames == 0 && player.previewProjectID == nil)
        #expect(player.exitPreview() == nil)
        try player.loadFiles(originalURL: a, processedURL: b)
        #expect(player.lastMeter.totalFrames == 72000)
    }
}
