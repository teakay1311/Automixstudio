import Foundation
import Testing
@testable import StudioBackend
import StudioFixtures

@Suite("Subsystem 3 — AudioEngineBridge & Python Worker")
struct Subsystem3Tests {
    @Test func testBridgeAssetImportAnalysisAndIntent() async throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("s3-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let dbURL = tmp.appendingPathComponent("studio.sqlite")
        let db = try DatabaseStore(dbURL: dbURL)
        let router = try IPCCommandRouter(db: db, backupDirectory: tmp.appendingPathComponent("backups"))
        let bridge = AudioEngineBridge(db: db)
        await bridge.registerHandlers(on: router)

        // Create project
        let createResp = await router.dispatch(IPCRequestEnvelope(command: "project.create", idempotencyKey: UUID().uuidString, jsonPayload: ["name": .string("S3 Test"), "type": .string("beat_vocal")]))
        #expect(createResp.ok)
        let pid = try #require(createResp.result?["projectId"])

        // Create a real 16-bit PCM WAV file (0.5s 440Hz sine @ 48kHz)
        let wavURL = tmp.appendingPathComponent("Lead_Vocal_Test.wav")
        try writeSineWav(to: wavURL, sampleRate: 48000, durationSec: 0.5, freq: 440.0)
        let originalHash = try CanonicalJSON.sha256Hex(fileAt: wavURL)

        // asset.import
        let imp = await router.dispatch(await BackendTestFixtures.importRequest(router: router, projectID: pid, revision: 0, path: wavURL.path, key: UUID().uuidString))
        #expect(imp.ok)
        let importedRate = try await db.query("SELECT json_extract(document,'$.sampleRate') FROM assets WHERE project_id=?", params: [.text(pid)])
        #expect(importedRate.first?.first == .int(48000))
        let waveformRows = try await db.query("SELECT json_array_length(document,'$.waveformPeaks'),json_extract(document,'$.waveformPeaks[0]') FROM assets WHERE project_id=?", params: [.text(pid)])
        #expect(waveformRows.first?.first == .int(64))
        if let value = waveformRows.first?[1], case .double(let peak) = value { #expect(peak > 0) }
        else { Issue.record("Imported waveform must contain measured nonzero peaks") }
        #expect(try CanonicalJSON.sha256Hex(fileAt: wavURL) == originalHash)

        // analysis.run
        let ana = await router.dispatch(IPCRequestEnvelope(command: "analysis.run", projectId: pid, expectedRevision: 1, idempotencyKey: UUID().uuidString, jsonPayload: ["force": .bool(true)]))
        #expect(ana.ok)
        #expect(ana.result?["role"] == "lead_vocal")

        // intent.parse (VI)
        let intent = await router.dispatch(IPCRequestEnvelope(command: "intent.parse", projectId: pid, jsonPayload: ["text": .string("Vocal rõ hơn nhưng không tăng bass"), "locale": .string("vi")]))
        #expect(intent.ok)
        #expect(intent.result?["status"] == "INTENT_OK")

        // Effect edits now persist to a scoped target rather than masquerading as a preview.
        let trackID = try #require(BackendTestFixtures.importedID(imp, field: "trackId"))
        let fx = await router.dispatch(IPCRequestEnvelope(command: "effect.setParams", projectId: pid, expectedRevision: 2, idempotencyKey: UUID().uuidString, jsonPayload: ["effectId": .string(BackendTestFixtures.effectID("gain", target: trackID)), "params": try JSONValue.decode(Data(("{\"gain.db\":-3.0}").utf8))]))
        #expect(fx.ok)
        #expect(fx.result?["revision"] == "3")
        let persisted = try await db.query("SELECT json_extract(document,'$.params.\"gain.db\"') FROM effects WHERE target_track_id=?", params: [.text(trackID)])
        #expect(persisted.first?.first == .double(-3.0) || persisted.first?.first == .int(-3))

        await bridge.stopWorker()
    }

    private func writeSineWav(to url: URL, sampleRate: Int, durationSec: Double, freq: Double) throws {
        let frames = Int(Double(sampleRate) * durationSec)
        let dataBytes = frames * 2 // mono 16-bit
        var data = Data()
        data.append(contentsOf: "RIFF".utf8)
        var chunkSize = UInt32(36 + dataBytes).littleEndian
        data.append(Data(bytes: &chunkSize, count: 4))
        data.append(contentsOf: "WAVEfmt ".utf8)
        var fmtSize = UInt32(16).littleEndian
        data.append(Data(bytes: &fmtSize, count: 4))
        var audioFmt = UInt16(1).littleEndian
        data.append(Data(bytes: &audioFmt, count: 2))
        var channels = UInt16(1).littleEndian
        data.append(Data(bytes: &channels, count: 2))
        var sr = UInt32(sampleRate).littleEndian
        data.append(Data(bytes: &sr, count: 4))
        var byteRate = UInt32(sampleRate * 2).littleEndian
        data.append(Data(bytes: &byteRate, count: 4))
        var blockAlign = UInt16(2).littleEndian
        data.append(Data(bytes: &blockAlign, count: 2))
        var bitsPerSample = UInt16(16).littleEndian
        data.append(Data(bytes: &bitsPerSample, count: 2))
        data.append(contentsOf: "data".utf8)
        var subchunk2 = UInt32(dataBytes).littleEndian
        data.append(Data(bytes: &subchunk2, count: 4))

        for i in 0..<frames {
            let sample = sin(2.0 * .pi * freq * Double(i) / Double(sampleRate)) * 0.5
            var int16 = Int16(max(-32767.0, min(32767.0, sample * 32767.0))).littleEndian
            data.append(Data(bytes: &int16, count: 2))
        }
        try data.write(to: url)
    }
}
