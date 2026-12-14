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
