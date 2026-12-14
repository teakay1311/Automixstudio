import Foundation
import Testing
@testable import StudioBackend

struct StemVersionPlaybackTests {
    @Test(arguments: ["neutral", "missing", "changed", "relinked", "ambiguous", "offset", "gain", "mute", "route", "legacy", "wrongHash"])
    func sourceAResolvesFromFrozenTracks(_ scenario: String) async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let db = try DatabaseStore(dbURL: dir.appendingPathComponent("test.sqlite"))
        let router = try IPCCommandRouter(db: db, backupDirectory: dir.appendingPathComponent("backup"))
        let created = await router.dispatch(IPCRequestEnvelope(command: "project.create", idempotencyKey: UUID().uuidString,
            jsonPayload: ["name": .string("Playback QA"), "type": .string("full_song")]))
        let pid = try #require(created.result?["projectId"])
        let root = await db.artifactsRootURL()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let removed = dir.appendingPathComponent("removed.wav")
        let current = dir.appendingPathComponent("active.wav")
        let vocals = root.appendingPathComponent("vocals.wav")
        let instrumental = root.appendingPathComponent("instrumental.wav")
        for (i, url) in [removed, current, vocals, instrumental].enumerated() {
            try BackendTestFixtures.writeProgram(to: url, seconds: 0.25, seed: UInt64(i + 42))
        }
        let track = try CanonicalJSON.serialize(["gainDb": scenario == "gain" ? -3 : 0,
            "offsetFrames": scenario == "offset" ? 4800 : 0, "muted": scenario == "mute"])
        try await db.execute("INSERT INTO buses VALUES('main',?,NULL,'{\"kind\":\"master\"}')", params: [.text(pid)])
        for (id, url) in [("first", removed), ("second", current)] {
            let raw = try CanonicalJSON.serialize(["path": url.path, "sampleRate": 48000, "frames": 12000])
            try await db.execute("INSERT INTO assets VALUES(?,?,?,?,?)", params: [.text(id), .text(pid),
                .text(try CanonicalJSON.sha256Hex(fileAt: url)), .text("loc_" + id), .text(raw)])
        }
        // 'first' was removed from the timeline but remains in the library for history.
        try await db.execute("INSERT INTO tracks(id,project_id,asset_id,bus_id,document) VALUES('t',?,'second','main',?)",
                             params: [.text(pid), .text(track)])
        if scenario == "ambiguous" {
            try await db.execute("INSERT INTO tracks(id,project_id,asset_id,bus_id,document) VALUES('t2',?,'first','main','{}')", params: [.text(pid)])
        }
        if scenario == "route" {
            let edge = try CanonicalJSON.serialize(["sourceId": "t", "destId": "main", "type": "audio", "gainDb": -6, "enabled": true])
            try await db.execute("INSERT INTO routing_edges VALUES('r',?,?)", params: [.text(pid), .text(edge)])
        }
        let snapshot = try ProjectSnapshot.build(archive: await db.projectArchive(projectID: pid),
                                                 intentJSON: #"{"task":"separate_only"}"#)
        let sourceJSON: String
        switch scenario {
        case "legacy": sourceJSON = "{}"
        case "wrongHash": sourceJSON = snapshot.json.replacingOccurrences(of: "Playback QA", with: "Other")
        default: sourceJSON = snapshot.json
        }
        let v = try CanonicalJSON.sha256Hex(fileAt: vocals), i = try CanonicalJSON.sha256Hex(fileAt: instrumental)
        let document = try CanonicalJSON.serialize(["version": ["id": "ver", "projectId": pid,
            "snapshotHash": snapshot.hash, "task": "separate_only", "outputs": [
                ["type": "stem_vocals", "artifactId": "voc", "sha256": v],
                ["type": "stem_instrumental", "artifactId": "inst", "sha256": i]]]])
        try await db.executeBatch([
            ("INSERT INTO snapshots(hash,project_id,revision,document) VALUES(?,?,0,?)", [.text(snapshot.hash), .text(pid), .text(sourceJSON)]),
            ("INSERT INTO render_versions(id,project_id,snapshot_hash,parent_id,document) VALUES('ver',?,?,NULL,?)", [.text(pid), .text(snapshot.hash), .text(document)]),
            ("INSERT INTO artifacts(id,sha256,relative_path,kind,bytes,state) VALUES('voc',?,'vocals.wav','stem_vocals',100,'ready')", [.text(v)]),
            ("INSERT INTO artifacts(id,sha256,relative_path,kind,bytes,state) VALUES('inst',?,'instrumental.wav','stem_instrumental',100,'ready')", [.text(i)]),
            ("INSERT INTO version_artifacts VALUES('ver','voc','stem_vocals')", []),
            ("INSERT INTO version_artifacts VALUES('ver','inst','stem_instrumental')", [])])
        var expected: String?
        switch scenario {
        case "neutral":
            // A later draft now plays the other asset, but the frozen version has not changed.
            try await db.execute("UPDATE tracks SET asset_id='first' WHERE id='t'")
            expected = current.path
        case "missing": try FileManager.default.moveItem(at: current, to: dir.appendingPathComponent("offline.wav"))
        case "changed": try BackendTestFixtures.writeProgram(to: current, seconds: 0.25, seed: 123)
        case "relinked":
            let newURL = dir.appendingPathComponent("moved.wav")
            try FileManager.default.moveItem(at: current, to: newURL)
            try await db.execute("UPDATE assets SET document=json_set(document,'$.path',?) WHERE id='second'", params: [.text(newURL.path)])
            expected = newURL.path
        default: break
        }
        let before = try await db.projectArchive(projectID: pid).json()
        let result = try await db.verifiedVersionAudioOutputs(versionID: "ver", projectID: pid)
        #expect(result.original == expected)
        #expect(result.processed == vocals.path)
        #expect(result.preferredOutput == "stem_vocals")
        let after = try await db.projectArchive(projectID: pid).json()
        #expect(before == after)
    }
}
