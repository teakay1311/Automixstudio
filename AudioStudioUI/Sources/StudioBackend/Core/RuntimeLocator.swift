import Foundation

/// One search order for packaged resources and development builds.
public enum RuntimeLocator {
    public static func python(repoRoot: URL) -> (executable: URL, workingDirectory: URL)? {
        let roots = [Bundle.main.resourceURL?.appendingPathComponent("Runtime"), repoRoot].compactMap { $0 }
        for root in roots {
            let binary = root.appendingPathComponent("AudioEngine/.venv/bin/python")
            if FileManager.default.isExecutableFile(atPath: binary.path) { return (binary, root) }
        }
        return nil
    }

    public static func pluginWorker(repoRoot: URL) -> URL? {
        let packaged = Bundle.main.resourceURL.map { [$0.appendingPathComponent("PluginWorker"), $0.appendingPathComponent("Runtime/PluginWorker")] } ?? []
        let candidates = packaged + ["Release/PluginWorker", "Debug/PluginWorker", "PluginWorker"].map {
            repoRoot.appendingPathComponent("NativeWorkers/build/PluginWorker_artefacts/\($0)")
        } + [repoRoot.appendingPathComponent("NativeWorkers/build/PluginWorker")]
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    public static func verifiesHello(executable: URL, arguments: [String] = [], directory: URL? = nil, version: String) async -> Bool {
        let worker = WorkerSupervisor()
        do {
            try await worker.launch(executableURL: executable, arguments: arguments, workingDirectory: directory)
            let data = try await worker.sendAndReceiveData(jsonData: Data(#"{"op":"hello"}"#.utf8), timeoutSeconds: 5)
            await worker.stop()
            guard let value = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { return false }
            return value["ok"] as? Bool == true && value["version"] as? String == version
        } catch { await worker.stop(); return false }
    }
}

extension RuntimeLocator {
    public static func processingBackend(repoRoot:URL) throws -> JSONValue {
        let candidates=[Bundle.main.resourceURL?.appendingPathComponent("Runtime/PitchTime/bin"),repoRoot.appendingPathComponent("NativeWorkers/build_pitch_time/bin")].compactMap { $0 }
        return try processingBackend(candidates: candidates)
    }

    static func processingBackend(candidates:[URL]) throws -> JSONValue {
        for root in candidates where FileManager.default.fileExists(atPath:root.appendingPathComponent("backend.json").path) {
            do {
                let value=try JSONValue.decode(Data(contentsOf:root.appendingPathComponent("backend.json")))
                guard let id=value["id"]?.string,!id.isEmpty,
                  value["version"] == .string("4.0.0+automix.1"),value["dspRevision"] == .integer(4),
                  value["binarySHA256"]?.string == (try CanonicalJSON.sha256Hex(fileAt:root.appendingPathComponent("rubberband"))),
                  value["librarySHA256"]?.string == (try CanonicalJSON.sha256Hex(fileAt:root.appendingPathComponent("libsndfile.1.dylib"))) else { throw DatabaseError.invalidMutation("processing.pitchBackendMismatch") }
                return .object((value.object ?? [:]).filter { ["id","version","dspRevision","binarySHA256","librarySHA256"].contains($0.key) })
            } catch {
                // File/JSON failures at this pinned-backend boundary are all mismatches.
                throw DatabaseError.invalidMutation("processing.pitchBackendMismatch")
            }
        }
        throw DatabaseError.invalidMutation("processing.pitchBackendUnavailable")
    }
}
