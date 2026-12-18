import Foundation
import XCTest
import StudioFixtures
import SQLite3
@testable import StudioBackend

private extension WorkerSupervisor {
    // Deliberately keep cancellation and relaunch in the same actor turn.
    func replaceAfterCancelling(_ request: Task<Data, Error>, executable: URL) throws {
        request.cancel()
        try launch(executableURL: executable, arguments: [])
    }
}

@MainActor
final class WorkerOwnershipRegressionTests: XCTestCase {
    func testA17MigrationPreservesAnEarlierRecoveryBackup() async throws {
        let root = try root(), path = root.appendingPathComponent("studio.sqlite")
        defer { try? FileManager.default.removeItem(at: root) }
        var handle: OpaquePointer?
        XCTAssertEqual(sqlite3_open(path.path, &handle), SQLITE_OK)
        let schema = try String(contentsOf: RegistryLoader.locateRepoRoot().appendingPathComponent("contracts/database_v1.sql"), encoding: .utf8)
        XCTAssertEqual(sqlite3_exec(handle, schema, nil, nil, nil), SQLITE_OK)
        sqlite3_close(handle)
        let oldBackup = root.appendingPathComponent("studio.v1.bak.sqlite")
        let preserved = Data("prior recovery evidence".utf8)
        try preserved.write(to: oldBackup)
        let db = try DatabaseStore(dbURL: path)
        let version = try await db.schemaVersion()
        XCTAssertEqual(version, 2)
        XCTAssertEqual(try Data(contentsOf: oldBackup), preserved)
        let backups = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.contains(".v1.") && $0.pathExtension == "sqlite" && $0.lastPathComponent != oldBackup.lastPathComponent }
        XCTAssertEqual(backups.count, 1, "Migration must retain a fresh V1 snapshot without replacing older evidence")
        if let fresh = backups.first {
            // SQLite backup preserves WAL mode; inspect this offline snapshot without creating WAL companions.
            XCTAssertEqual(sqlite3_open_v2(fresh.absoluteString + "?immutable=1", &handle, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, nil), SQLITE_OK)
            defer { sqlite3_close(handle) }
            var statement: OpaquePointer?
            let prepared = sqlite3_prepare_v2(handle, "SELECT MAX(version) FROM schema_migrations", -1, &statement, nil)
            XCTAssertEqual(prepared, SQLITE_OK, "\(fresh.path): \(String(cString: sqlite3_errmsg(handle)))")
            guard prepared == SQLITE_OK else { return }
            defer { sqlite3_finalize(statement) }
            XCTAssertEqual(sqlite3_step(statement), SQLITE_ROW)
            XCTAssertEqual(sqlite3_column_int(statement, 0), 1)
        }
    }

    private func root() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("WorkerOwnershipQA-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    private func executable(_ root: URL) throws -> URL {
        let path = root.appendingPathComponent("AudioEngine/.venv/bin/python")
        try FileManager.default.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
        let script = """
        #!/usr/bin/env python3
        import json,os,struct,sys,time
        from pathlib import Path
        if os.getpgrp()!=os.getpid():os.setpgid(0,0)
        while True:
            header=sys.stdin.buffer.read(4)
            if not header:break
            request=json.loads(sys.stdin.buffer.read(struct.unpack('<I',header)[0]))
            if request['op'] in ('slow','plugin.discover'):
                Path('\(root.appendingPathComponent("started").path)').write_text('started')
                time.sleep(30 if request['op']=='slow' else 0.3)
            reply={'ok':True,'plugins':[],'version':'6.0','seq':request.get('seq'),'launchToken':os.environ['AUDIOSTUDIO_LAUNCH_TOKEN']}
            raw=json.dumps(reply).encode()
            sys.stdout.buffer.write(struct.pack('<I',len(raw))+raw)
            sys.stdout.buffer.flush()
        """
        try script.write(to: path, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: path.path)
        return path
    }

    private func waitForStart(_ root: URL) async throws {
        let deadline = Date().addingTimeInterval(3)
        while !FileManager.default.fileExists(atPath: root.appendingPathComponent("started").path), Date() < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent("started").path))
    }

    func testB30LateCancellationCannotStopReplacementWorker() async throws {
        let root = try root(), worker = WorkerSupervisor()
        defer { try? FileManager.default.removeItem(at: root) }
        let binary = try executable(root)
        try await worker.launch(executableURL: binary, arguments: [])
        let request = Task { try await worker.sendAndReceiveData(jsonData: Data(#"{"op":"slow"}"#.utf8)) }
        try await waitForStart(root)
        try await worker.replaceAfterCancelling(request, executable: binary)
        _ = try? await request.value
        do {
            let reply = try await worker.sendAndReceiveData(jsonData: Data(#"{"op":"hello"}"#.utf8))
            XCTAssertEqual(try JSONValue.decode(reply)["ok"]?.bool, true)
        } catch { XCTFail("Old request cancellation stopped replacement worker: \(error)") }
        await worker.stop()
    }

    func testB30PluginDiscoveryOwnsASeparateWorkerSession() async throws {
        let root = try root()
        defer { try? FileManager.default.removeItem(at: root) }
        _ = try executable(root)
        let db = try DatabaseStore(dbURL: root.appendingPathComponent("studio.sqlite"))
        let router = try IPCCommandRouter(db: db, backupDirectory: root.appendingPathComponent("backup"))
        try await db.execute("UPDATE plugin_settings SET document=json_set(document,'$.discoveryConsent',json('true')) WHERE key='global'")
        let interactive = AudioEngineBridge(db: db, repoRoot: root)
        let plugins = PluginCoordinator(db: db, bridge: interactive, repoRoot: root)
        await plugins.registerHandlers(on: router)
        let discovery = Task { await router.dispatch(IPCRequestEnvelope(command: "plugin.discover", idempotencyKey: "discover", jsonPayload: [:])) }
        try await waitForStart(root)
        await interactive.stopWorker()
        let result = await discovery.value
        XCTAssertTrue(result.ok, result.error?.messageKey ?? "")
    }

    func testA17ConcurrentDatabaseOpenMigratesExactlyOnce() async throws {
        let root = try root(), path = root.appendingPathComponent("studio.sqlite")
        defer { try? FileManager.default.removeItem(at: root) }
        let failures = await withTaskGroup(of: String?.self, returning: [String].self) { group in
            for _ in 0..<12 {
                group.addTask {
                    do {
                        let db = try DatabaseStore(dbURL: path)
                        let version = try await db.schemaVersion()
                        return version == 2 ? nil : "Unexpected version \(version)"
                    } catch { return String(describing: error) }
                }
            }
            var errors: [String] = []
            for await error in group { if let error { errors.append(error) } }
            return errors
        }
        XCTAssertEqual(failures, [], "Every connection must observe the committed migration")
        let db = try DatabaseStore(dbURL: path)
        let checks = try await db.query("PRAGMA foreign_key_check")
        XCTAssertEqual(checks, [])
    }
}

extension WorkerOwnershipRegressionTests {
    func testR35StopDuringHelloKeepsReplacementLaunchOwned() async throws {
        let root = try root()
        defer { try? FileManager.default.removeItem(at:root) }
        let binary = try executable(root)
        let launches = root.appendingPathComponent("launches").path
        let marker = root.appendingPathComponent("hello-started")
        var script = try String(contentsOf:binary,encoding:.utf8)
        script = script.replacingOccurrences(of:"while True:\n",with:"with open('\(launches)','a') as f:f.write('launch\\n')\nwhile True:\n")
        // Hold both hellos so concurrent ensure calls must share the pending launch.
        script = script.replacingOccurrences(of:"if request['op'] in ('slow','plugin.discover'):",with:"if request['op']=='hello':\n        Path('\(marker.path)').write_text('hello')\n        time.sleep(.2)\n    if request['op'] in ('slow','plugin.discover'):")
        try script.write(to:binary,atomically:true,encoding:.utf8)
        let db = try DatabaseStore(dbURL:root.appendingPathComponent("studio.sqlite")), bridge = AudioEngineBridge(db:db,repoRoot:root)
        let old = Task { try await bridge.ensureWorkerRunning() }
        for _ in 0..<100 where !FileManager.default.fileExists(atPath:marker.path) { try await Task.sleep(for:.milliseconds(5)) }
        XCTAssertTrue(FileManager.default.fileExists(atPath:marker.path))
        await bridge.stopWorker()
        let replacement = Task { try await bridge.ensureWorkerRunning() }
        let joined = Task { try await bridge.ensureWorkerRunning() }
        _ = try? await old.value
        try await replacement.value;try await joined.value
        let count = try String(contentsOf:root.appendingPathComponent("launches"),encoding:.utf8).split(separator:"\n").count
        XCTAssertEqual(count,2)
        let response = try await bridge.callWorkerData(jsonData:Data(#"{"op":"hello"}"#.utf8))
        XCTAssertEqual(try JSONValue.decode(response)["ok"],.bool(true))
        await bridge.stopWorker()
    }
}
