import AVFoundation
import Darwin
import Foundation
import Testing
import StudioFixtures
@testable import StudioBackend

struct PreviewPairTests {
    private func signal(_ path: URL, rate: Int, channels: Int, duration: Double, marker: Double) throws {
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: Double(rate), channels: AVAudioChannelCount(channels)))
        let count = Int(duration * Double(rate))
        let pcm = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count)))
        pcm.frameLength = pcm.frameCapacity
        for channel in 0..<channels {
            let samples = pcm.floatChannelData![channel]
            samples.initialize(repeating: 0, count: count)
            samples[Int((marker * Double(rate)).rounded())] = 0.25
        }
        let file = try AVAudioFile(forWriting: path, settings: format.settings)
        try file.write(from: pcm)
    }

    @Test func previewBaselineAndMixedSourceAlignment() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let db = try DatabaseStore(dbURL: root.appendingPathComponent("test.sqlite"))
        let router = try IPCCommandRouter(db: db, backupDirectory: root.appendingPathComponent("backups"))
        let bridge = AudioEngineBridge(db: db)
        let proc = try ProcessingExportCoordinator(db: db, bridge: bridge)
        await proc.registerHandlers(on: router)
        let measure = ProcessInfo.processInfo.environment["AUTOMIX_MEASURE_PREVIEW"] == "1"
        let cases = [(48000, 2, false), (48000, 2, true)] + (measure ? [] : [
            (44100, 1, false), (44100, 2, false), (48000, 1, false), (96000, 1, false), (96000, 2, false)])
        for (rate, channels, multi) in cases {
            let pid = "fixture-\(rate)-\(channels)-\(multi)"
            let create = await router.dispatch(IPCRequestEnvelope(command: "project.create", projectId: pid,
                idempotencyKey: UUID().uuidString, jsonPayload: ["name": .string(pid), "type": .string("multitrack")]))
            try #require(create.ok)
            // Same immutable fixture hash in each run, independent of wall time.
            try await db.execute("UPDATE projects SET updated_at='2026-12-13 00:00:00', document=json_set(document,'$.createdAt','2026-12-13 00:00:00') WHERE id=?", params: [.text(pid)])
            let master = pid + "-master"
            try await db.execute("INSERT INTO buses VALUES(?,?,NULL,'{\"kind\":\"master\"}')", params: [.text(master), .text(pid)])
            for index in 0..<(multi ? 2 : 1) {
                let id = "\(pid)-\(index)", early = multi && index == 0
                let source = root.appendingPathComponent(id + ".wav")
                try signal(source, rate: rate, channels: channels, duration: early ? 0.25 : 1.5, marker: early ? 0.1 : 0.75)
                let hash = try CanonicalJSON.sha256Hex(fileAt: source)
                let doc = try CanonicalJSON.serialize(["path": source.path, "channels": channels, "sampleRate": rate,
                    "frames": Int(try AVAudioFile(forReading: source).length)])
                try await db.executeBatch([
                    ("INSERT INTO assets VALUES(?,?,?,?,?)", [.text(id), .text(pid), .text(hash), .text("loc_" + id), .text(doc)]),
                    ("INSERT INTO tracks VALUES(?,?,?,?,?)", [.text("track-" + id), .text(pid), .text(id), .text(master), .text("{\"role\":\"other\",\"gainDb\":0,\"pan\":0}")])])
            }
            var intent = try #require(try await db.projectIntent(projectID: pid).intent.object)
            intent["task"] = .string("mix_only")
            intent["mode"] = .string("fast")
            intent["intensity"] = .integer(0)
            let player = await MainActor.run { AudioPlayerService() }
            for _ in 0..<(measure ? 3 : 1) {
                let req = IPCRequestEnvelope(command: "processing.preview", projectId: pid, expectedRevision: 0,
                    idempotencyKey: UUID().uuidString, jsonPayload: ["intent": .object(intent),
                        "region": .object(["startFrame": .integer(24000), "endFrame": .integer(48000)])])
                let start = DispatchTime.now().uptimeNanoseconds
                let response = await router.dispatch(req)
                try #require(response.ok, "\(String(describing: response.error))")
                let pair = try #require(response.previewPair)
                try await MainActor.run {
                    try player.loadPreview(response: response, projectID: pid, revision: 0, sampleRate: 48000,
                                           startFrame: 24000, endFrame: 48000)
                }
                let elapsed = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
                if measure {
                    var parent = rusage(), child = rusage()
                    _ = getrusage(RUSAGE_SELF, &parent)
                    _ = getrusage(RUSAGE_CHILDREN, &child)
                    print("PreviewReady", pid, response.result?["snapshotHash"] ?? "-", elapsed, parent.ru_maxrss, child.ru_maxrss)
                }
                try await MainActor.run {
                    #expect(player.lastMeter.totalFrames == 24000)
                    try player.seek(toFrame: 12000)
                    for side in [PlaybackStreamKind.original, .processed] {
                        player.selectAB(side)
                        #expect(player.previewSegment(side, at: 12000)?.start == 12000)
                    }
                    let generation = player.fileGeneration
                    #expect(throws: (any Error).self) {
                        try player.loadPreview(response: response, projectID: pid, revision: 0, sampleRate: 48000,
                                               startFrame: 24001, endFrame: 48001)
                    }
                    #expect(throws: (any Error).self) {
                        try player.loadPreview(response: response, projectID: "other", revision: 0, sampleRate: 48000,
                                               startFrame: 24000, endFrame: 48000)
                    }
                    #expect(player.fileGeneration == generation)
                    player.exitPreview()
                }
                var markers: [Int] = []
                for url in [pair.baseline, pair.processed] {
                    let file = try AVAudioFile(forReading: url)
                    #expect(file.length == 24000 && file.processingFormat.sampleRate == 48000)
                    let pcm = try #require(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 24000))
                    try file.read(into: pcm)
                    let samples = UnsafeBufferPointer(start: pcm.floatChannelData![0], count: Int(pcm.frameLength))
                    #expect(samples.allSatisfy { $0.isFinite })
                    let index = try #require(samples.indices.max { abs(samples[$0]) < abs(samples[$1]) })
                    #expect(abs(samples[index]) > 0.001, "Late track must remain audible")
                    #expect(abs(index - 12000) <= 1)
                    markers.append(index)
                }
                #expect(abs(markers[0] - markers[1]) <= 1)
                if !measure {
                    let expectedMarkers = markers
                    try await MainActor.run {
                        let engine = AVAudioEngine()
                        let monitor = AudioPlayerService(engine: engine)
                        try monitor.loadPreview(response: response, projectID: pid, revision: 0,
                                                sampleRate: 48000, startFrame: 24000, endFrame: 48000)
                        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2))
                        try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 512)
                        defer { monitor.stop() }
                        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 512))
                        var heard: [Int] = []
                        var peaks: [Double] = []
                        for (side, gain) in [(PlaybackStreamKind.original, 0.0), (.processed, 0.0), (.processed, -6.0)] {
                            monitor.selectAB(side, loudnessMatchDB: gain)
                            // Measure steady-state monitor gain, not the mixer ramp
                            // in the first milliseconds after switching sides.
                            try monitor.seek(toFrame: 11936 - 4096)
                            try monitor.play()
                            for _ in 0..<8 {
                                let warm = try engine.renderOffline(512, to: buffer)
                                #expect(warm == .success)
                            }
                            let status = try engine.renderOffline(512, to: buffer)
                            #expect(status == .success)
                            let data = UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength))
                            let marker = try #require(data.indices.max { abs(data[$0]) < abs(data[$1]) })
                            heard.append(marker)
                            peaks.append(Double(abs(data[marker])))
                            monitor.pause()
                        }
                        #expect(abs(heard[0] - 64) <= 1 && abs(heard[0] - heard[1]) <= 1)
                        let delta = 20 * log10(peaks[2] / peaks[1])
                        print("PreviewImpulse", pid, expectedMarkers, heard, delta)
                        #expect(abs(delta + 6) < 0.01)
                    }
                    // A valid but unrelated WAV must also fail its saved SHA-256.
                    try Data(contentsOf: root.appendingPathComponent(pid + "-0.wav")).write(to: pair.baseline)
                    await MainActor.run {
                        #expect(throws: (any Error).self) {
                            try player.loadPreview(response: response, projectID: pid, revision: 0, sampleRate: 48000,
                                                   startFrame: 24000, endFrame: 48000)
                        }
                        #expect(player.previewProjectID == nil)
                    }
                }
            }
        }
        try await proc.shutdown()
        await bridge.stopWorker()
    }
}
