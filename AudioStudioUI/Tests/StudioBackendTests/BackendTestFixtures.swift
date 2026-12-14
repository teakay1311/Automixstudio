import AVFoundation
import Foundation
import StudioFixtures
@testable import StudioBackend

enum BackendTestFixtures {
    static func renderIntent(profile: String = "balanced") throws -> JSONValue {
        let example = try JSONValue.decode(Data(contentsOf: RegistryLoader.locateRepoRoot().appendingPathComponent("contracts/snapshot.example.json")))
        guard var intent = example["intent"]?.object else { throw DatabaseError.integrityCheckFailed("Missing fixture intent") }
        intent["styleTarget"] = .string(profile)
        return .object(intent)
    }

    static func importRequest(router: IPCCommandRouter, projectID: String, revision: Int, path: String, key: String = UUID().uuidString) async -> IPCRequestEnvelope {
        let token = await router.securityStore.registerURL(URL(fileURLWithPath: path))
        return IPCRequestEnvelope(command: "asset.import", projectId: projectID, expectedRevision: revision, idempotencyKey: key,
            jsonPayload: ["fileTokens": .array([.string(token)]), "policy": .string("same_song"), "duplicatePolicy": .string("copy")])
    }

    static func importedID(_ response: IPCResponseEnvelope, field: String) -> String? {
        if let value = response.result?[field] { return value }
        guard let raw = response.result?["filesJson"], let files = try? JSONValue.decode(Data(raw.utf8)).array else { return nil }
        return files.first?[field]?.string
    }

    static func effectID(_ id: String, target: String) -> String {
        let types = (try? RegistryLoader.loadDSPRegistry().effects.map(\.id)) ?? []
        return types.contains(id) ? target + "::" + id : id
    }

    static func routingRequest(projectID: String, revision: Int, source: String, destination: String, operation: String = "add") -> IPCRequestEnvelope {
        IPCRequestEnvelope(command: "routing.edit", projectId: projectID, expectedRevision: revision, idempotencyKey: UUID().uuidString,
            jsonPayload: ["operation": .string(operation), "edge": .object(["id": .string(source + "->" + destination), "sourceId": .string(source), "destId": .string(destination),
                "type": .string("audio"), "gainDb": .integer(0), "prePost": .string("post"), "enabled": .bool(true)])])
    }

    static func pluginSettingsRequest(router: IPCCommandRouter, command: String, values: [String: JSONValue]) async throws -> IPCRequestEnvelope {
        let current = await router.dispatch(IPCRequestEnvelope(command: "plugin.settingsGet", jsonPayload: [:]))
        guard current.ok, let revision = current.result?["revision"].flatMap(Int64.init) else { throw DatabaseError.integrityCheckFailed("Missing plugin settings revision") }
        var body = values; body["expectedRevision"] = .integer(revision)
        return IPCRequestEnvelope(command: command, idempotencyKey: UUID().uuidString, jsonPayload: body)
    }
    static func reviewedBackupRestore(router: IPCCommandRouter, projectID: String, revision: Int, backupURL: URL) async throws -> IPCRequestEnvelope {
        let id = backupURL.lastPathComponent
        let hash = try await router.backupManager.restoreConfirmationHash(projectID: projectID, backupID: id, expectedRevision: revision)
        let token = await router.securityStore.registerConfirmation(action: "project.restoreBackup", entityID: projectID, contentHash: hash)
        return IPCRequestEnvelope(command: "project.restoreBackup", projectId: projectID, expectedRevision: revision, idempotencyKey: UUID().uuidString,
            jsonPayload: ["projectId": .string(projectID), "backupId": .string(id), "confirmationToken": .string(token)])
    }
    /// Deterministic broadband PCM for a valid render/export path. Tones and
    /// antiphase inputs remain in the separate hard-QC rejection regressions.
    static func writeProgram(to url: URL, seconds: Double, seed: UInt64) throws {
        let format = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 1)!
        let count = AVAudioFrameCount(seconds * 48000)
        let pcm = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: count)!
        pcm.frameLength = count
        var state = seed
        func uniform() -> Double {
            state = state &* 6364136223846793005 &+ 1
            return (Double(state >> 11) + 0.5) / 9007199254740992
        }
        for index in 0..<Int(count) {
            pcm.floatChannelData![0][index] = Float(0.06 * sqrt(-2 * log(uniform())) * cos(2 * .pi * uniform()))
        }
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        try file.write(from: pcm)
    }

    static func reviewedExport(router: IPCCommandRouter, db: DatabaseStore, projectID: String,
                               versionID: String, destination: URL) async throws -> IPCRequestEnvelope {
        let rows = try await db.query("SELECT v.snapshot_hash,q.document FROM render_versions v JOIN qc_reports q ON q.version_id=v.id WHERE v.id=? AND v.project_id=?", params: [.text(versionID), .text(projectID)])
        guard let row = rows.first, case .text(let hash) = row[0], case .text(let raw) = row[1] else { throw DatabaseError.integrityCheckFailed("Missing measured QC") }
        let qc = try JSONValue.decode(Data(raw.utf8))
        guard ["PASS", "WARN"].contains(qc["overall"]?.string ?? "") else { throw DatabaseError.invalidMutation("Test fixture has hard QC failure: \(raw)") }
        let token = await router.securityStore.registerExportDestination(destination)
        var payload: [String: JSONValue] = ["versionId": .string(versionID), "spec": .object([
            "versionId": .string(versionID), "outputTypes": .array([.string("master")]),
            "format": .string("mp3"), "rate": .integer(48000), "channels": .integer(2), "bitrateKbps": .integer(320),
            "destinationToken": .string(token), "filename": .string(destination.lastPathComponent), "collisionPolicy": .string("ask")])]
        if qc["overall"] == .string("WARN") {
            payload["confirmationToken"] = .string(await router.securityStore.registerExportReview(versionID: versionID, snapshotHash: hash, qcHash: try CanonicalJSON.sha256Hex(of: qc.foundation)))
        }
        return IPCRequestEnvelope(command: "export.start", projectId: projectID, idempotencyKey: UUID().uuidString, jsonPayload: payload)
    }
}
