import Foundation

/// Exports diagnostics & redacts personal user paths (`/Users/<user>` -> `/Users/<redacted>`).
public enum DiagnosticsExporter {
    public static func redactPersonalPaths(_ text: String) -> String {
        var result = text
        if let regex = try? NSRegularExpression(pattern: "/Users/[^/\\s\"']+"),
           let homeRegex = try? NSRegularExpression(pattern: "\\\\Users\\\\[^\\\\\\s\"']+") {
            let r1 = NSRange(result.startIndex..<result.endIndex, in: result)
            result = regex.stringByReplacingMatches(in: result, range: r1, withTemplate: "/Users/<redacted>")
            let r2 = NSRange(result.startIndex..<result.endIndex, in: result)
            result = homeRegex.stringByReplacingMatches(in: result, range: r2, withTemplate: "\\\\Users\\\\<redacted>")
        }
        for pattern in [#"(?im)(Authorization:\s*)[^\r\n]+"#,
                        #"(?i)([\"']?(?:launchToken|access_token|api_key|apiKey|token|password|secret)[\"']?\s*[:=]\s*)(?:\"[^\"]*\"|'[^']*'|[^\s,;}]+)"#] {
            if let regex = try? NSRegularExpression(pattern: pattern) {
                result = regex.stringByReplacingMatches(in: result, range: NSRange(result.startIndex..<result.endIndex, in: result), withTemplate: "$1<redacted>")
            }
        }
        return result
    }

    public static func inspect(db: DatabaseStore, redacted: Bool = true) async throws -> String {
        let version = try await db.schemaVersion()
        let projCountRows = try await db.query("SELECT COUNT(*) FROM projects;")
        let jobCountRows = try await db.query("SELECT COUNT(*) FROM jobs;")
        let pluginCountRows = try await db.query("SELECT COUNT(*) FROM plugin_installations;")

        let projCount = if case .int(let c) = projCountRows.first?.first { c } else { Int64(0) }
        let jobCount = if case .int(let c) = jobCountRows.first?.first { c } else { Int64(0) }
        let pluginCount = if case .int(let c) = pluginCountRows.first?.first { c } else { Int64(0) }

        let report = """
        AudioStudio Diagnostics (Redacted)
        SchemaVersion: \(version)
        DBPath: \(db.dbURL.path)
        Projects: \(projCount)
        Jobs: \(jobCount)
        PluginInstallations: \(pluginCount)
        OS: \(ProcessInfo.processInfo.operatingSystemVersionString)
        MemoryBytes: \(ProcessInfo.processInfo.physicalMemory)
        """
        return redacted ? redactPersonalPaths(report) : report
    }

    public static func export(db: DatabaseStore, to destinationURL: URL, redacted: Bool = true) async throws -> URL {
        let content = try await inspect(db: db, redacted: redacted)
        try FileManager.default.createDirectory(at: destinationURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(content.utf8).write(to: destinationURL, options: .withoutOverwriting)
        return destinationURL
    }

    public static func exportQC(db: DatabaseStore, projectID: String, versionID: String, to destination: URL) async throws -> URL {
        let rows = try await db.query("SELECT v.snapshot_hash,v.document,q.id,q.document FROM render_versions v JOIN qc_reports q ON q.version_id=v.id WHERE v.id=? AND v.project_id=?", params: [.text(versionID), .text(projectID)])
        guard rows.count == 1, let row = rows.first, case .text(let hash) = row[0], case .text(let rawVersion) = row[1], case .text(let qcID) = row[2], case .text(let rawQC) = row[3] else { throw DatabaseError.scopeMismatch }
        let version = try JSONValue.decode(Data(rawVersion.utf8)), qc = try JSONValue.decode(Data(rawQC.utf8))
        guard version["version"]?["id"] == .string(versionID), version["version"]?["projectId"] == .string(projectID),
              version["version"]?["snapshotHash"] == .string(hash), version["version"]?["qcReportId"] == .string(qcID), version["renderResult"]?["qc"] == qc else { throw DatabaseError.integrityCheckFailed("qc.versionReportMismatch") }
        let report: JSONValue = .object(["projectId": .string(projectID), "versionId": .string(versionID), "snapshotHash": .string(hash), "qc": qc])
        let data = Data(try CanonicalJSON.serialize(report.foundation).utf8)
        try data.write(to: destination, options: .withoutOverwriting)
        return destination
    }
}
