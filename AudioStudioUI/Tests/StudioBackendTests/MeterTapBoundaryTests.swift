import AVFoundation
import Foundation
import Testing
import os
@testable import StudioBackend

struct MeterTapBoundaryTests {
    private struct Reading: Sendable {
        let offMain: Bool
        let peak: Double
        let rms: Double
    }

    private static func signal(_ format: AVAudioFormat, level: Float) throws -> AVAudioPCMBuffer {
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 48000))
        buffer.frameLength = buffer.frameCapacity
        buffer.floatChannelData![0].initialize(repeating: level, count: Int(buffer.frameLength))
        buffer.floatChannelData![1].initialize(repeating: -level / 2, count: Int(buffer.frameLength))
        return buffer
    }

    private static func check(_ reading: Reading, level: Double) {
        #expect(reading.offMain)
        #expect(abs(reading.peak - 20 * log10(level)) < 0.00001)
        #expect(abs(reading.rms - 20 * log10(level * sqrt(0.625))) < 0.00001)
    }

    @Test func offMainCallbackReadsOnlyValidPCM() async throws {
        let readings = OSAllocatedUnfairLock(initialState: [Reading]())
        let tap = AudioPlayerService.meterTap { _, peak, rms in
            let reading = Reading(offMain: !Thread.isMainThread, peak: peak, rms: rms)
            readings.withLock { $0.append(reading) }
        }
        try await Task.detached {
            let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2))
            let buffer = try Self.signal(format, level: 0.5)
            let time = AVAudioTime(sampleTime: 0, atRate: 48000)
            buffer.frameLength = 0
            tap(buffer, time)
            buffer.frameLength = 512
            tap(buffer, time)
            tap(try Self.signal(format, level: 0), time)
        }.value
        let values = readings.withLock { $0 }
        try #require(values.count == 2)
        Self.check(values[0], level: 0.5)
        #expect(values[1].offMain && values[1].peak == -120 && values[1].rms == -120)
    }

    @MainActor @Test func manualRenderDeliversRealTapWithoutChangingPCM() async throws {
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2))
        let readings = OSAllocatedUnfairLock(initialState: [Reading]())
        func render(tapped: Bool) async throws -> [Float] {
            let engine = AVAudioEngine(), node = AVAudioPlayerNode()
            engine.attach(node)
            engine.connect(node, to: engine.mainMixerNode, format: format)
            try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 512)
            try #require(engine.isInManualRenderingMode)
            try engine.start()
            if tapped {
                let tap = AudioPlayerService.meterTap { _, peak, rms in
                    let reading = Reading(offMain: !Thread.isMainThread, peak: peak, rms: rms)
                    readings.withLock { $0.append(reading) }
                }
                engine.mainMixerNode.installTap(onBus: 0, bufferSize: 512, format: format, block: tap)
            }
            defer {
                node.stop()
                if tapped { engine.mainMixerNode.removeTap(onBus: 0) }
                engine.stop()
            }
            // Waiting for playback completion before renderOffline would deadlock.
            func schedule() throws { node.scheduleBuffer(try Self.signal(format, level: 0.25)) }
            try schedule()
            node.play()
            let pcm = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 512))
            var samples = [Float]()
            for _ in 0..<24 {
                try #require(try engine.renderOffline(512, to: pcm) == .success)
                for channel in 0..<2 {
                    samples.append(contentsOf: UnsafeBufferPointer(start: pcm.floatChannelData![channel], count: Int(pcm.frameLength)))
                }
            }
            if tapped {
                for _ in 0..<100 where readings.withLock({ $0.isEmpty }) { try await Task.sleep(for: .milliseconds(5)) }
            }
            return samples
        }
        let reference = try await render(tapped: false)
        let monitored = try await render(tapped: true)
        let readingsReceived = readings.withLock { $0 }
        try #require(!readingsReceived.isEmpty && monitored.count == 24576 && reference.count == monitored.count)
        for reading in readingsReceived { Self.check(reading, level: 0.25) }
        let delta = zip(monitored, reference).map { abs($0 - $1) }.max()
        #expect(delta == 0)
        print("Real tap: \(readingsReceived.count) callbacks, off-main \(readingsReceived.filter(\.offMain).count), peak \(readingsReceived[0].peak), RMS \(readingsReceived[0].rms), PCM delta \(delta ?? -1)")
    }

    @MainActor @Test func queuedLevelsCannotCrossSourceOrStop() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2))
        func write(_ name: String, level: Float) throws -> URL {
            let url = root.appendingPathComponent(name + ".wav")
            let file = try AVAudioFile(forWriting: url, settings: format.settings)
            try file.write(from: Self.signal(format, level: level))
            return url
        }
        let a = try write("A", level: 0.5), b = try write("B", level: 0.25)
        let engine = AVAudioEngine(), player = AudioPlayerService(engine: engine)
        try player.loadFiles(originalURL: a, processedURL: nil)
        try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 512)
        try #require(engine.isInManualRenderingMode)
        defer { player.stop() }
        let pcm = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 512))
        func pump() throws {
            for _ in 0..<24 { try #require(try engine.renderOffline(512, to: pcm) == .success) }
        }
        try player.play()
        try pump()
        // Do not yield MainActor until B is playing: any pending A readings are stale.
        try player.loadFiles(originalURL: nil, processedURL: b)
        try player.play()
        try await Task.sleep(for: .milliseconds(15))
        #expect(player.lastMeter.peakDB == -120 && player.isPlaying)
        try pump()
        for _ in 0..<100 where player.lastMeter.peakDB == -120 { try await Task.sleep(for: .milliseconds(5)) }
        let delivered = player.lastMeter
        #expect(abs(delivered.peakDB - 20 * log10(0.25)) < 0.00001)
        #expect(abs(delivered.rmsDB - 20 * log10(0.25 * sqrt(0.625))) < 0.00001)
        try pump()
        player.stop()
        try await Task.sleep(for: .milliseconds(30))
        #expect(!player.isPlaying && player.lastMeter.peakDB == -120 && player.lastMeter.currentFrame == 0)
        print("Player: new source peak \(delivered.peakDB), RMS \(delivered.rmsDB), stopped \(player.lastMeter.peakDB)")
    }
}
