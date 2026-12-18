import XCTest
import Foundation
import AVFoundation
import StudioFixtures
import StudioDesignSystem
@testable import StudioBackend

extension AuditRegressionTests {
    func testV4ExportCleanupDoesNotUseAStaleSourceOwnershipSnapshot() async throws {
        let (db, router) = try makeRouter()
        let created = await router.dispatch(IPCRequestEnvelope(command: "project.create", projectId: "A", idempotencyKey: UUID().uuidString, jsonPayload: ["name": .string("QA"), "type": .string("beat_vocal")]))
        XCTAssertTrue(created.ok)
        let root = (await db.dbURL).deletingLastPathComponent(), destination = root.appendingPathComponent("new-source.wav")
        var publication = try ExportPublication(destination:destination,database:await db.dbURL,projectID:"A",versionID:"version")
        try BackendTestFixtures.writeProgram(to:publication.stage,seconds:0.1,seed:77)
        let data = try Data(contentsOf:publication.stage), hash = try CanonicalJSON.sha256Hex(fileAt:publication.stage)
        _ = try publication.prepare(.object(["path":.string(publication.stage.path),"verified":.bool(true),"format":.string("WAV"),"sampleRate":.integer(48000),"channels":.integer(1),"frames":.integer(4800),"bytes":.integer(Int64(data.count)),"sha256":.string(hash),"postEncodeTPDBTP":.number(-6)]),format:"wav",rate:48000,channels:1)
        try publication.publish()
        let stale = try await db.exportProtection(security:router.securityStore)
        try await db.execute("INSERT INTO assets VALUES('source','A',?,?,?)",params:[.text(hash),.text(destination.path),.text(try CanonicalJSON.serialize(["path":destination.path]))])
        do { try await db.finishExportFiles(publication,protection:stale,committed:false); XCTFail("Stale source context accepted") } catch {}
        XCTAssertTrue(FileManager.default.fileExists(atPath:destination.path),"A source committed after the ownership read must survive rollback")
        let current = try await db.exportProtection(security:router.securityStore)
        try await db.finishExportFiles(publication,protection:current,committed:false)
        XCTAssertEqual(try Data(contentsOf:destination),data)
    }

    func testV4ExportDatabaseAndReplayFailureDoNotLeavePublishedFilesOrHistory() async throws {
        for failure in ["exports", "request_dedup"] {
            let (db, router) = try makeRouter(); try await populate(db, router, id: "A")
            try await db.execute("DELETE FROM automation WHERE effect_id='A-effect'")
            let root = (await db.dbURL).deletingLastPathComponent(), source = root.appendingPathComponent("A-source.wav")
            try BackendTestFixtures.writeProgram(to: source, seconds: 1, seed: 99)
            let sourceHash = try CanonicalJSON.sha256Hex(fileAt: source)
            try await db.execute("UPDATE assets SET sha256=? WHERE id='A-asset'", params: [.text(sourceHash)])
            let processor = try ProcessingExportCoordinator(db: db, bridge: AudioEngineBridge(db: db))
            await processor.registerHandlers(on: router)
            let started = await router.dispatch(IPCRequestEnvelope(command: "processing.start", projectId: "A", expectedRevision: 0, idempotencyKey: "render", jsonPayload: ["intent": try BackendTestFixtures.renderIntent(profile: "natural")]))
            let rendered = try await processor.waitForJob(XCTUnwrap(started.result?["jobId"]), projectID:"A", timeout:20)
            let version = try XCTUnwrap(rendered.result?["versionId"])
            let opaque = await router.securityStore.registerURL(source)
            try await db.execute("INSERT INTO assets(id,project_id,sha256,locator_token,document) VALUES('opaque-legacy','A',?,?,'{}')", params:[.text(sourceHash), .text(opaque)])
            let destination = root.appendingPathComponent("final.mp3")
            let prepared = try await BackendTestFixtures.reviewedExport(router:router, db:db, projectID:"A", versionID:version, destination:destination)
            let request = IPCRequestEnvelope(command:"export.start", projectId:"A", idempotencyKey:"export-publication", jsonPayload:prepared.jsonPayload!)
            let condition = failure == "request_dedup" ? "WHEN NEW.idempotency_key='export-publication'" : ""
            try await db.execute("CREATE TRIGGER qa_export_failure BEFORE INSERT ON \(failure) \(condition) BEGIN SELECT RAISE(FAIL,'QA export commit failure'); END")
            let failed = await router.dispatch(request)
            XCTAssertFalse(failed.ok)
            XCTAssertFalse(FileManager.default.fileExists(atPath:destination.path), "Failed DB publication must not leave an apparently completed export")
            let rows = try await db.query("SELECT count(*) FROM exports WHERE version_id=?", params:[.text(version)])
            XCTAssertEqual(rows[0][0], .int(failure == "request_dedup" ? 1 : 0), "An admitted attempt remains in history; no completed export may survive failed publication")
            let dedup = try await db.query("SELECT count(*) FROM request_dedup WHERE idempotency_key='export-publication'")
            XCTAssertEqual(dedup[0][0], .int(0))
            XCTAssertEqual(try CanonicalJSON.sha256Hex(fileAt:source), sourceHash)
            try await db.execute("DROP TRIGGER qa_export_failure")
            let nextRequest: IPCRequestEnvelope
            if failure == "request_dedup" {
                let interrupted = await router.dispatch(request)
                XCTAssertFalse(interrupted.ok, "Replaying an interrupted key must never encode twice")
                let attempts = try await db.query("SELECT id FROM exports WHERE version_id=?",params:[.text(version)])
                guard case .text(let parent) = attempts.first?.first else { return XCTFail("Missing admitted attempt") }
                nextRequest = IPCRequestEnvelope(command:"export.retry",projectId:"A",idempotencyKey:"retry-publication",jsonPayload:["exportId":.string(parent)])
            } else { nextRequest = request }
            let success = await router.dispatch(nextRequest)
            XCTAssertTrue(success.ok, success.error?.messageKey ?? "")
            let replay = await router.dispatch(nextRequest)
            XCTAssertEqual(replay.result, success.result)
            let committed = try await db.query("SELECT count(*) FROM exports WHERE version_id=? AND json_extract(document,'$.state')='completed'", params:[.text(version)])
            XCTAssertEqual(committed[0][0], .int(1))
            let temporary = try FileManager.default.contentsOfDirectory(atPath: root.path).filter { $0.hasPrefix(".automix-export-") }
            XCTAssertTrue(temporary.isEmpty)
            XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath:root.appendingPathComponent("export-journals").path).isEmpty)
            try await processor.shutdown()
        }
    }

    func testV4ExportPublicationPreservesCollisionsChangedFilesAndNewSourceReferences() throws {
        for scenario in ["collision", "replaced", "source", "stage_changed"] {
            let base = ProcessInfo.processInfo.environment["AUTOMIX_QA_ROOT"].map { URL(fileURLWithPath:$0).appendingPathComponent("tmp") } ?? FileManager.default.temporaryDirectory
            let root = base.appendingPathComponent("publication-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true)
            let destination = root.appendingPathComponent("keep.wav")
            var publication = try ExportPublication(destination:destination,database:root.appendingPathComponent("studio.sqlite"),projectID:"A",versionID:"version")
            try BackendTestFixtures.writeProgram(to:publication.stage,seconds:0.1,seed:7)
            let data = try Data(contentsOf:publication.stage), hash = try CanonicalJSON.sha256Hex(fileAt:publication.stage)
            let result: JSONValue = .object(["path":.string(publication.stage.path),"verified":.bool(true),"format":.string("WAV"),"sampleRate":.integer(48000),"channels":.integer(1),"frames":.integer(4800),"bytes":.integer(Int64(data.count)),"sha256":.string(hash),"postEncodeTPDBTP":.number(-6)])
            _ = try publication.prepare(result,format:"wav",rate:48000,channels:1)
            let sentinel = Data("user content".utf8)
            if scenario == "collision" {
                try sentinel.write(to:destination)
                XCTAssertThrowsError(try publication.publish())
            } else if scenario == "stage_changed" {
                try sentinel.write(to:publication.stage)
                XCTAssertThrowsError(try publication.publish())
            } else {
                try publication.publish()
                if scenario == "replaced" { try FileManager.default.removeItem(at:destination); try sentinel.write(to:destination) }
            }
            try publication.discard(protectedPaths:scenario == "source" ? [destination.path] : [])
            XCTAssertFalse(FileManager.default.fileExists(atPath:publication.directory.path))
            if scenario == "stage_changed" { XCTAssertFalse(FileManager.default.fileExists(atPath:destination.path)) }
            else { XCTAssertEqual(try Data(contentsOf:destination),scenario == "source" ? data : sentinel) }
            XCTAssertEqual(FileManager.default.fileExists(atPath:publication.journal.path),["replaced","source"].contains(scenario))
        }
    }
}

@MainActor
final class AuditRegressionTests: XCTestCase {
    private func makeRouter() throws -> (DatabaseStore, IPCCommandRouter) {
        let base = ProcessInfo.processInfo.environment["AUTOMIX_QA_ROOT"].map { URL(fileURLWithPath: $0).appendingPathComponent("tmp") } ?? FileManager.default.temporaryDirectory
        let root = base.appendingPathComponent("AutoMixRegression-\(UUID().uuidString)")
        let db = try DatabaseStore(dbURL: root.appendingPathComponent("studio.sqlite"))
        return (db, try IPCCommandRouter(db: db, backupDirectory: root.appendingPathComponent("backup")))
    }

    func testF02DecodedAndEncodableNumbersRemainNumbers() throws {
        let value = try JSONSerialization.jsonObject(with: Data(#"{"zero":0,"one":1,"yes":true,"no":false}"#.utf8))
        XCTAssertEqual(try CanonicalJSON.serialize(value), #"{"no":false,"one":1,"yes":true,"zero":0}"#)
        struct Numbers: Encodable { let zero = 0; let one = 1 }
        XCTAssertEqual(try CanonicalJSON.serializeEncodable(Numbers()), #"{"one":1,"zero":0}"#)
        XCTAssertEqual(try CanonicalJSON.serialize(["large": Double(Int64.max)]), #"{"large":9223372036854775808}"#)
        XCTAssertThrowsError(try CanonicalJSON.serialize(["bad": Double.infinity]))
    }

    func testF07IdempotencyIncludesProjectAndRevisionAndCorrelatesReplay() async throws {
        let (db, router) = try makeRouter()
        for id in ["A", "B"] {
            let created = await router.dispatch(IPCRequestEnvelope(command: "project.create", projectId: id, idempotencyKey: UUID().uuidString, jsonPayload: ["name": .string(id), "type": .string("beat_vocal")]))
            XCTAssertTrue(created.ok)
        }
        let a = await router.dispatch(IPCRequestEnvelope(command: "project.rename", projectId: "A", expectedRevision: 0, idempotencyKey: "same", jsonPayload: ["name": .string("renamed")]))
        XCTAssertTrue(a.ok)
        let b = await router.dispatch(IPCRequestEnvelope(command: "project.rename", projectId: "B", expectedRevision: 0, idempotencyKey: "same", jsonPayload: ["name": .string("renamed")]))
        XCTAssertEqual(b.error?.code, "IDEMPOTENCY_CONFLICT")
        let stale = await router.dispatch(IPCRequestEnvelope(command: "project.rename", projectId: "A", expectedRevision: 1, idempotencyKey: "same", jsonPayload: ["name": .string("renamed")]))
        XCTAssertEqual(stale.error?.code, "IDEMPOTENCY_CONFLICT")
        let replay = await router.dispatch(IPCRequestEnvelope(requestId: "new-correlation", command: "project.rename", projectId: "A", expectedRevision: 0, idempotencyKey: "same", jsonPayload: ["name": .string("renamed")]))
        XCTAssertTrue(replay.ok)
        XCTAssertEqual(replay.requestId, "new-correlation")
        let rows = try await db.query("SELECT name, revision FROM projects WHERE id='B'")
        guard case .text(let name) = rows[0][0], case .int(let revision) = rows[0][1] else { return XCTFail("Bad B row") }
        XCTAssertEqual(name, "B")
        XCTAssertEqual(revision, 0)
    }

    func testF07ConcurrentReplayCreatesOnlyOneProject() async throws {
        let (db, router) = try makeRouter()
        async let first = router.dispatch(IPCRequestEnvelope(requestId: "first", command: "project.create", projectId: "C", idempotencyKey: "create", jsonPayload: ["name": .string("C"), "type": .string("beat_vocal")]))
        async let second = router.dispatch(IPCRequestEnvelope(requestId: "second", command: "project.create", projectId: "C", idempotencyKey: "create", jsonPayload: ["name": .string("C"), "type": .string("beat_vocal")]))
        let pair = await (first, second)
        XCTAssertTrue(pair.0.ok)
        XCTAssertTrue(pair.1.ok)
        XCTAssertEqual(pair.0.requestId, "first")
        XCTAssertEqual(pair.1.requestId, "second")
        let rows = try await db.query("SELECT count(*) FROM projects WHERE id='C'")
        guard case .int(let count) = rows[0][0] else { return XCTFail("Bad count") }
        XCTAssertEqual(count, 1)
    }
}

extension AuditRegressionTests {
    private func populate(_ db: DatabaseStore, _ router: IPCCommandRouter, id: String) async throws {
        let create = await router.dispatch(IPCRequestEnvelope(command: "project.create", projectId: id, idempotencyKey: UUID().uuidString, jsonPayload: ["name": .string(id), "type": .string("beat_vocal")]))
        XCTAssertTrue(create.ok)
        let source = (await db.dbURL).deletingLastPathComponent().appendingPathComponent("\(id)-source.wav")
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 1))
        let pcm = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 48000))
        pcm.frameLength = 48000
        for frame in 0..<48000 { pcm.floatChannelData![0][frame] = Float(0.2 * sin(Double(frame) * 2 * .pi * 440 / 48000)) }
        do { let file = try AVAudioFile(forWriting: source, settings: format.settings); try file.write(from: pcm) }
        let hash = try CanonicalJSON.sha256Hex(fileAt: source)
        let asset = try CanonicalJSON.serialize(["path": source.path, "sampleRate": 48000, "frames": 48000, "channels": 1])
        let snapshot = try CanonicalJSON.serialize(["projectId": id, "trackId": "\(id)-track", "gainDb": 0])
        let snapshotHash = CanonicalJSON.sha256Hex(data: Data(snapshot.utf8))
        try await db.executeBatch([
            ("INSERT INTO assets VALUES(?,?,?,?,?)", [.text("\(id)-asset"), .text(id), .text(hash), .text(source.path), .text(asset)]),
            ("INSERT INTO buses VALUES(?,?,NULL,'{}')", [.text("\(id)-root"), .text(id)]),
            ("INSERT INTO buses VALUES(?,?,?,'{}')", [.text("\(id)-child"), .text(id), .text("\(id)-root")]),
            ("INSERT INTO tracks VALUES(?,?,?,?,?)", [.text("\(id)-track"), .text(id), .text("\(id)-asset"), .text("\(id)-child"), .text("{\"gainDb\":0,\"pan\":0}")]),
            ("INSERT INTO effects VALUES(?,?,?,NULL,?)", [.text("\(id)-effect"), .text(id), .text("\(id)-track"), .text("{\"effectId\":\"gain\",\"mode\":\"manual\",\"locked\":true,\"paramsJson\":\"{\\\"gain.db\\\":-6}\"}")]),
            ("INSERT INTO automation VALUES(?,?,?)", [.text("\(id)-lane"), .text("\(id)-effect"), .text("{\"frame\":0,\"value\":-6}")]),
            ("INSERT INTO snapshots VALUES(?,?,0,?)", [.text(snapshotHash), .text(id), .text(snapshot)]),
            ("INSERT INTO jobs VALUES(?,?,NULL,'completed',0,'{}')", [.text("\(id)-job"), .text(snapshotHash)]),
            ("INSERT INTO job_events VALUES(?,1,'{}')", [.text("\(id)-job")]),
            ("INSERT INTO checkpoints VALUES(?,?,'{}')", [.text("\(id)-checkpoint"), .text("\(id)-job")]),
            ("INSERT INTO render_versions VALUES(?,?,?,NULL,'{}')", [.text("\(id)-version"), .text(id), .text(snapshotHash)]),
            ("INSERT INTO qc_reports VALUES(?,?,'{}')", [.text("\(id)-qc"), .text("\(id)-version")]),
            ("INSERT INTO exports VALUES(?,?,'{}')", [.text("\(id)-export"), .text("\(id)-version")]),
            ("INSERT OR IGNORE INTO artifacts VALUES('shared-artifact','hash','pins/shared.bin','state',64,'ready')", []),
            ("INSERT INTO version_artifacts VALUES(?,'shared-artifact','mix')", [.text("\(id)-version")]),
            ("INSERT OR IGNORE INTO plugin_catalog VALUES('catalog','vst3:test','VST3','test','{}')", []),
            ("INSERT OR IGNORE INTO plugin_installations VALUES('installation','catalog','locator',?,'present','manual','manual_only','completed',0,0,'{}')", [.text(String(repeating: "a", count: 64))]),
            ("INSERT INTO plugin_effect_pins VALUES(?,'installation',NULL,'shared-artifact','{}')", [.text("\(id)-effect")]),
            ("INSERT INTO plugin_snapshot_pins VALUES(?,?,'installation',NULL,'shared-artifact','{}')", [.text(snapshotHash), .text("\(id)-effect")]),
            ("INSERT INTO plugin_saved_pins VALUES('version',?,?,'installation',NULL,'shared-artifact','{}')", [.text("\(id)-version"), .text("\(id)-effect")]),
            ("INSERT INTO plugin_project_extensions VALUES(?,'inherit','{}')", [.text(id)]),
        ])
    }

    func testF06TrackScopeRevisionAndConcurrentCAS() async throws {
        let (db, router) = try makeRouter()
        try await populate(db, router, id: "A"); try await populate(db, router, id: "B")
        let bridge = AudioEngineBridge(db: db); await bridge.registerHandlers(on: router)
        let wrong = await router.dispatch(IPCRequestEnvelope(command: "track.setGain", projectId: "B", expectedRevision: 0, idempotencyKey: UUID().uuidString, jsonPayload: ["trackId": .string("A-track"), "gainDb": .number(-18)]))
        XCTAssertEqual(wrong.error?.code, "SCOPE_MISMATCH")
        let missing = await router.dispatch(IPCRequestEnvelope(command: "track.setGain", projectId: "A", idempotencyKey: UUID().uuidString, jsonPayload: ["trackId": .string("A-track"), "gainDb": .number(-18)]))
        XCTAssertEqual(missing.error?.code, "INVALID_ARGUMENT")
        async let first = router.dispatch(IPCRequestEnvelope(command: "track.setGain", projectId: "A", expectedRevision: 0, idempotencyKey: UUID().uuidString, jsonPayload: ["trackId": .string("A-track"), "gainDb": .number(-6)]))
        async let second = router.dispatch(IPCRequestEnvelope(command: "track.setGain", projectId: "A", expectedRevision: 0, idempotencyKey: UUID().uuidString, jsonPayload: ["trackId": .string("A-track"), "gainDb": .number(-12)]))
        let pair = await (first, second)
        XCTAssertNotEqual(pair.0.ok, pair.1.ok)
        let revision = try await db.query("SELECT revision FROM projects WHERE id='A'")
        XCTAssertEqual(revision[0][0], .int(1))
        let b = try await db.query("SELECT revision FROM projects WHERE id='B'")
        XCTAssertEqual(b[0][0], .int(0))
        let invalid = await router.dispatch(IPCRequestEnvelope(command: "track.setPan", projectId: "A", expectedRevision: 1, idempotencyKey: UUID().uuidString, jsonPayload: ["trackId": .string("A-track"), "pan": .number(2)]))
        XCTAssertFalse(invalid.ok)
        let unchanged = try await db.query("SELECT revision FROM projects WHERE id='A'")
        XCTAssertEqual(unchanged[0][0], .int(1))
    }

    func testF05CopyRemapsWholeGraphAndPreservesOriginal() async throws {
        let (db, router) = try makeRouter(); try await populate(db, router, id: "A")
        try await db.execute("UPDATE jobs SET document=json_set(document,'$.result.launchToken','legacy','$.result.destinationToken','keep')")
        try await db.execute("UPDATE render_versions SET document=json_set(document,'$.renderResult.launchToken','legacy')")
        let before = try await db.projectArchive(projectID: "A")
        let response = await router.dispatch(IPCRequestEnvelope(command: "project.saveCopy", projectId: "A", expectedRevision: 0, idempotencyKey: UUID().uuidString, jsonPayload: ["projectId": .string("A"), "name": .string("Copy")]))
        XCTAssertTrue(response.ok, response.error?.messageKey ?? "")
        let copiedID = try XCTUnwrap(response.result?["projectId"])
        let copied = try await db.projectArchive(projectID: copiedID)
        for table in ["assets", "buses", "tracks", "effects", "automation", "jobs", "job_events", "checkpoints", "render_versions", "qc_reports", "exports", "version_artifacts", "plugin_effect_pins", "plugin_snapshot_pins", "plugin_saved_pins"] {
            XCTAssertEqual(copied.tables[table]?.count, before.tables[table]?.count, table)
        }
        XCTAssertEqual(copied.tables["projects"]?[0]["name"], .text("Copy"))
        XCTAssertNotEqual(copied.tables["tracks"]?[0]["id"], before.tables["tracks"]?[0]["id"])
        for (table, field) in [("jobs", "result"), ("render_versions", "renderResult")] {
            guard case .text(let raw) = copied.tables[table]?.first?["document"] else { return XCTFail(table) }
            let result = try JSONValue.decode(Data(raw.utf8))[field]
            XCTAssertNil(result?["launchToken"])
            if table == "jobs" { XCTAssertEqual(result?["destinationToken"]?.string, "keep") }
        }
        let after = try await db.projectArchive(projectID: "A")
        XCTAssertEqual(after.tables, before.tables)
        let violations = try await db.query("PRAGMA foreign_key_check")
        XCTAssertTrue(violations.isEmpty)
    }

    func testF04BackupRestoresChildrenWithoutChangingBackupOrSource() async throws {
        let (db, router) = try makeRouter(); try await populate(db, router, id: "A")
        let before = try await db.projectArchive(projectID: "A")
        let backup = try await router.backupManager.createBackup(label: "full-graph")
        let source = (await db.dbURL).deletingLastPathComponent().appendingPathComponent("A-source.wav")
        let sourceHash = try CanonicalJSON.sha256Hex(fileAt: source)
        try await db.deleteProject(projectID: "A", expectedRevision: 0)
        let request = try await BackendTestFixtures.reviewedBackupRestore(router: router, projectID: "A", revision: 0, backupURL: backup.backupURL)
        let restored = await router.dispatch(request)
        XCTAssertTrue(restored.ok, restored.error?.messageKey ?? "")
        XCTAssertEqual(restored.result?["revision"], "1")
        let after = try await db.projectArchive(projectID: "A")
        for (table, _) in ProjectArchive.owned where table != "projects" { XCTAssertEqual(after.tables[table], before.tables[table], table) }
        XCTAssertEqual(try CanonicalJSON.sha256Hex(fileAt: backup.backupURL), backup.manifestSHA256)
        XCTAssertEqual(try CanonicalJSON.sha256Hex(fileAt: source), sourceHash)
    }

    func testF37DeleteGraphPreservesOtherProjectAndRollsBackBrokenReferences() async throws {
        let (db, router) = try makeRouter(); try await populate(db, router, id: "A"); try await populate(db, router, id: "B")
        let a = try await db.projectArchive(projectID: "A"); let b = try await db.projectArchive(projectID: "B")
        guard case .text(let hash) = a.tables["snapshots"]?[0]["hash"] else { return XCTFail("snapshot missing") }
        try await db.execute("INSERT INTO render_versions VALUES('cross-reference','B',?,NULL,'{}')", params: [.text(hash)])
        do { try await db.deleteProject(projectID: "A", expectedRevision: 0); XCTFail("Must rollback cross-project foreign reference") } catch {}
        let intact = try await db.projectArchive(projectID: "A"); XCTAssertEqual(intact.tables, a.tables)
        try await db.execute("DELETE FROM render_versions WHERE id='cross-reference'")
        let confirmation = await router.securityStore.registerConfirmation(action: "project.delete", entityID: "A", contentHash: "A")
        let response = await router.dispatch(IPCRequestEnvelope(command: "project.delete", projectId: "A", expectedRevision: 0, idempotencyKey: UUID().uuidString, jsonPayload: ["projectId": .string("A"), "confirmationToken": .string(confirmation)]))
        XCTAssertTrue(response.ok, response.error?.messageKey ?? "")
        let afterB = try await db.projectArchive(projectID: "B"); XCTAssertEqual(afterB.tables, b.tables)
        let sourceURL = (await db.dbURL).deletingLastPathComponent().appendingPathComponent("A-source.wav")
        XCTAssertTrue(FileManager.default.fileExists(atPath: sourceURL.path))
        let violations = try await db.query("PRAGMA foreign_key_check")
        XCTAssertTrue(violations.isEmpty)
    }

    func testF01CoordinatorProtectsSourceOfAnotherProject() async throws {
        let (db, router) = try makeRouter(); try await populate(db, router, id: "A"); try await populate(db, router, id: "B")
        let bridge = AudioEngineBridge(db: db); let processing = try ProcessingExportCoordinator(db: db, bridge: bridge)
        await processing.registerHandlers(on: router)
        let root = (await db.dbURL).deletingLastPathComponent(); let source = root.appendingPathComponent("A-source.wav")
        let before = try CanonicalJSON.sha256Hex(fileAt: source)
        let response = await router.dispatch(IPCRequestEnvelope(command: "export.start", projectId: "B", idempotencyKey: UUID().uuidString, jsonPayload: ["inputPath": .string(root.appendingPathComponent("B-source.wav").path), "destPath": .string(source.path)]))
        await bridge.stopWorker()
        XCTAssertFalse(response.ok)
        XCTAssertEqual(try CanonicalJSON.sha256Hex(fileAt: source), before)
    }
}

extension AuditRegressionTests {
    func testF09ModePreservesParametersAndLocksAndRejectsInvalidChanges() async throws {
        let (db, router) = try makeRouter(); try await populate(db, router, id: "A")
        let bridge = AudioEngineBridge(db: db); await bridge.registerHandlers(on: router)
        let before = try await db.query("SELECT document FROM effects WHERE id='A-effect'")
        let changed = await router.dispatch(IPCRequestEnvelope(command: "effect.setMode", projectId: "A", expectedRevision: 0, idempotencyKey: "mode", jsonPayload: ["effectId": .string("A-effect"), "mode": .string("off")]))
        XCTAssertTrue(changed.ok, changed.error?.messageKey ?? "")
        let rows = try await db.query("SELECT document FROM effects WHERE id='A-effect'")
        guard case .text(let old) = before[0][0], case .text(let raw) = rows[0][0] else { return XCTFail("effect missing") }
        let original = try JSONValue.decode(Data(old.utf8)); let document = try JSONValue.decode(Data(raw.utf8))
        XCTAssertEqual(document["paramsJson"], original["paramsJson"])
        XCTAssertEqual(document["locked"], .bool(true))
        XCTAssertEqual(document["mode"], .string("off"))
        let lockedEdit = await router.dispatch(IPCRequestEnvelope(command: "effect.setParams", projectId: "A", expectedRevision: 1, idempotencyKey: "locked", jsonPayload: ["effectId": .string("A-effect"), "params": .object(["gain.db": .integer(-12)])]))
        XCTAssertFalse(lockedEdit.ok)
        let invalid = await router.dispatch(IPCRequestEnvelope(command: "effect.setMode", projectId: "A", expectedRevision: 1, idempotencyKey: "invalid-mode", jsonPayload: ["effectId": .string("A-effect"), "mode": .string("unknown")]))
        XCTAssertFalse(invalid.ok)
        let unchanged = try await db.query("SELECT document FROM effects WHERE id='A-effect'")
        XCTAssertEqual(rows, unchanged)
        let revision = try await db.query("SELECT revision FROM projects WHERE id='A'")
        XCTAssertEqual(revision[0][0], .int(1))
    }

    func testF31TypedPayloadValidatesBeforeMutation() async throws {
        let (db, router) = try makeRouter(); try await populate(db, router, id: "A")
        let bridge = AudioEngineBridge(db: db); await bridge.registerHandlers(on: router)
        let wrongType = await router.dispatch(IPCRequestEnvelope(command: "track.setGain", projectId: "A", expectedRevision: 0, idempotencyKey: "wrong", jsonPayload: ["trackId": .string("A-track"), "gainDb": .bool(false)]))
        XCTAssertFalse(wrongType.ok)
        let missing = await router.dispatch(IPCRequestEnvelope(command: "track.setGain", projectId: "A", expectedRevision: 0, idempotencyKey: "missing", jsonPayload: ["gainDb": .integer(-6)]))
        XCTAssertFalse(missing.ok)
        let success = await router.dispatch(IPCRequestEnvelope(command: "track.setGain", projectId: "A", expectedRevision: 0, idempotencyKey: "valid", jsonPayload: ["trackId": .string("A-track"), "gainDb": .integer(-6)]))
        XCTAssertTrue(success.ok, success.error?.messageKey ?? "")
        let rows = try await db.query("SELECT revision FROM projects WHERE id='A'")
        XCTAssertEqual(rows[0][0], .int(1))
        let encoded = try JSONEncoder().encode(IPCRequestEnvelope(command: "track.setMute", projectId: "A", expectedRevision: 1, idempotencyKey: "mute", jsonPayload: ["trackId": .string("A-track"), "renderMute": .bool(false)]))
        let request = try JSONDecoder().decode(IPCRequestEnvelope.self, from: encoded)
        XCTAssertEqual(request.jsonPayload?["renderMute"], .bool(false))
        XCTAssertThrowsError(try JSONDecoder().decode(IPCRequestEnvelope.self, from: Data(#"{"requestId":"x","method":"project.search","payload":{},"unknown":1}"#.utf8)))
    }

    func testF31SchemaAssertionsAndAllCommandRequiredPayloads() throws {
        let root = try JSONValue.decode(Data(contentsOf: StudioFixtures.RegistryLoader.locateRepoRoot().appendingPathComponent("contracts/ipc_request.schema.json")))
        let validator = JSONSchemaValidator(root: root)
        let branches = try XCTUnwrap(root["oneOf"]?.array)
        XCTAssertEqual(branches.count, 144)
        var rejected = 0
        for branch in branches {
            guard let method = branch["properties"]?["method"]?["const"]?.string else { return XCTFail("Missing method") }
            let request = IPCRequestEnvelope(requestId: "schema", command: method, projectId: "A", expectedRevision: 0, idempotencyKey: "schema", jsonPayload: [:])
            let required = branch["properties"]?["payload"]?["required"]?.array ?? []
            if !required.isEmpty {
                XCTAssertThrowsError(try validator.validate(request.wireValue, schema: branch), method)
                rejected += 1
            }
        }
        XCTAssertGreaterThan(rejected, 80)
        let shape = try JSONValue.decode(Data(#"{"type":"object","required":["ok"],"properties":{"ok":{"type":"boolean"}},"allOf":[{"if":{"properties":{"ok":{"const":true}}},"then":{"required":["result"],"not":{"required":["error"]}},"else":{"required":["error"],"not":{"required":["result"]}}}]}"#.utf8))
        let check = JSONSchemaValidator(root: shape)
        XCTAssertNoThrow(try check.validate(.object(["ok": .bool(true), "result": .integer(0)])))
        XCTAssertThrowsError(try check.validate(.object(["ok": .bool(true), "result": .integer(0), "error": .null])))
        XCTAssertThrowsError(try check.validate(.object(["ok": .integer(1), "result": .integer(0)])))
        XCTAssertNotEqual(JSONValue.bool(true), JSONValue.integer(1))
        XCTAssertEqual(JSONValue.number(1.0), JSONValue.integer(1))
    }
}

extension AuditRegressionTests {
    func testF07AtomicReplayAcrossDatabaseConnections() async throws {
        let (firstDB, firstRouter) = try makeRouter()
        let secondDB = try DatabaseStore(dbURL: await firstDB.dbURL)
        let secondRouter = try IPCCommandRouter(db: secondDB, backupDirectory: (await firstDB.dbURL).deletingLastPathComponent().appendingPathComponent("second-backups"))
        async let a = firstRouter.dispatch(IPCRequestEnvelope(requestId: "a", command: "project.create", idempotencyKey: "cross-connection", jsonPayload: ["name": .string("Once"), "type": .string("beat_vocal")]))
        async let b = secondRouter.dispatch(IPCRequestEnvelope(requestId: "b", command: "project.create", idempotencyKey: "cross-connection", jsonPayload: ["name": .string("Once"), "type": .string("beat_vocal")]))
        let pair = await (a,b)
        XCTAssertTrue(pair.0.ok, pair.0.error?.messageKey ?? "")
        XCTAssertTrue(pair.1.ok, pair.1.error?.messageKey ?? "")
        XCTAssertEqual(pair.0.result?["projectId"], pair.1.result?["projectId"])
        let count = try await firstDB.query("SELECT count(*) FROM projects")
        XCTAssertEqual(count[0][0], .int(1))
    }

    func testF30ThreeNodeCycleAndImplicitTrackBusCycleAreRejected() async throws {
        let (db, router) = try makeRouter(); try await populate(db, router, id: "A")
        try await db.executeBatch([("INSERT INTO buses VALUES('b1','A',NULL,'{}')",[]), ("INSERT INTO buses VALUES('b2','A',NULL,'{}')",[]), ("INSERT INTO buses VALUES('b3','A',NULL,'{}')",[])])
        let bridge = AudioEngineBridge(db: db); await bridge.registerHandlers(on: router)
        func edit(_ a: String, _ b: String, _ revision: Int) -> IPCRequestEnvelope {
            BackendTestFixtures.routingRequest(projectID: "A", revision: revision, source: a, destination: b)
        }
        let first = await router.dispatch(edit("b1", "b2", 0)); XCTAssertTrue(first.ok)
        let second = await router.dispatch(edit("b2", "b3", 1)); XCTAssertTrue(second.ok)
        let cycle = await router.dispatch(edit("b3", "b1", 2)); XCTAssertEqual(cycle.error?.code, "ROUTING_CYCLE")
        let implicit = await router.dispatch(edit("A-child", "A-track", 2)); XCTAssertEqual(implicit.error?.code, "ROUTING_CYCLE")
        let rows = try await db.query("SELECT count(*) FROM routing_edges WHERE project_id='A'")
        XCTAssertEqual(rows[0][0], .int(2))
        let revision = try await db.query("SELECT revision FROM projects WHERE id='A'")
        XCTAssertEqual(revision[0][0], .int(2))
    }

    func testF35RelinkMissingChangedAndMatchingSource() async throws {
        let (db, router) = try makeRouter(); try await populate(db, router, id: "A"); try await populate(db, router, id: "B")
        let bridge = AudioEngineBridge(db: db); await bridge.registerHandlers(on: router)
        let root = (await db.dbURL).deletingLastPathComponent()
        let missingToken = await router.securityStore.registerURL(root.appendingPathComponent("missing.wav"))
        let missing = await router.dispatch(IPCRequestEnvelope(command: "asset.relink", projectId: "A", expectedRevision: 0, idempotencyKey: UUID().uuidString, jsonPayload: ["assetId": .string("A-asset"), "fileToken": .string(missingToken)]))
        XCTAssertEqual(missing.error?.code, "SOURCE_MISSING")
        let changed = root.appendingPathComponent("changed.wav")
        try Data(contentsOf: root.appendingPathComponent("B-source.wav")).write(to: changed)
        // Trailing bytes preserve decoded PCM but must still change source file identity.
        let handle = try FileHandle(forUpdating: changed); try handle.seekToEnd(); try handle.write(contentsOf: Data([0,0])); try handle.close()
        let changedToken = await router.securityStore.registerURL(changed)
        let rejected = await router.dispatch(IPCRequestEnvelope(command: "asset.relink", projectId: "A", expectedRevision: 0, idempotencyKey: UUID().uuidString, jsonPayload: ["assetId": .string("A-asset"), "fileToken": .string(changedToken)]))
        XCTAssertEqual(rejected.error?.code, "SOURCE_CHANGED")
        let identical = root.appendingPathComponent("same.wav")
        try FileManager.default.copyItem(at: root.appendingPathComponent("A-source.wav"), to: identical)
        let token = await router.securityStore.registerURL(identical)
        let matching = await router.dispatch(IPCRequestEnvelope(command: "asset.relink", projectId: "A", expectedRevision: 0, idempotencyKey: "relink", jsonPayload: ["assetId": .string("A-asset"), "fileToken": .string(token)]))
        await bridge.stopWorker()
        XCTAssertTrue(matching.ok, matching.error?.messageKey ?? "")
        XCTAssertEqual(matching.result?["revision"], "1")
        let revision = try await db.query("SELECT revision FROM projects WHERE id='B'")
        XCTAssertEqual(revision[0][0], .int(0))
    }
}

extension AuditRegressionTests {
    func testF49OfflineOriginalPlaybackAndPauseResumePosition() throws {
        let source = FileManager.default.temporaryDirectory.appendingPathComponent("playback-\(UUID().uuidString).wav")
        defer { try? FileManager.default.removeItem(at: source) }
        let mono = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 1))
        let input = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: mono, frameCapacity: 48000))
        input.frameLength = 48000
        for i in 0..<48000 { input.floatChannelData![0][i] = Float(0.2 * sin(Double(i) * 2 * .pi * 440 / 48000)) }
        do { let file = try AVAudioFile(forWriting: source, settings: mono.settings); try file.write(from: input) }
        let engine = AVAudioEngine()
        let service = AudioPlayerService(engine: engine)
        try service.loadFiles(originalURL: source, processedURL: nil)
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2))
        try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 1024)
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1024))
        try service.play()
        XCTAssertEqual(try engine.renderOffline(1024, to: buffer), .success)
        let peak = (0..<Int(buffer.frameLength)).map { abs(buffer.floatChannelData![0][$0]) }.max() ?? 0
        XCTAssertGreaterThan(peak, 0.01, "Original-only playback must not mute the only loaded stream")
        service.pause()
        let paused = service.lastMeter.currentFrame
        XCTAssertGreaterThan(paused, 0, "Pause must capture the rendered position")
        try service.play()
        XCTAssertEqual(try engine.renderOffline(1024, to: buffer), .success)
        service.pause()
        XCTAssertGreaterThan(service.lastMeter.currentFrame, paused, "Resume must advance from the saved position")
        service.stop()
    }
}


extension AuditRegressionTests {
    func testF36AnalysisUsesPersistedLockedRoleAndScope() async throws {
        let (db, router) = try makeRouter(); try await populate(db, router, id: "A"); try await populate(db, router, id: "B")
        let bridge = AudioEngineBridge(db: db); await bridge.registerHandlers(on: router)
        let locked = await router.dispatch(IPCRequestEnvelope(command: "track.setRole", projectId: "A", expectedRevision: 0, idempotencyKey: UUID().uuidString, jsonPayload: ["trackId": .string("A-track"), "role": .string("kick")]))
        XCTAssertTrue(locked.ok)
        let result = await router.dispatch(IPCRequestEnvelope(command: "analysis.run", projectId: "A", expectedRevision: 1, idempotencyKey: "locked-analysis", jsonPayload: [:]))
        await bridge.stopWorker()
        XCTAssertTrue(result.ok, result.error?.messageKey ?? "")
        XCTAssertEqual(result.result?["role"], "kick")
        XCTAssertEqual(result.result?["confidence"], "1.0")
        let rows = try await db.query("SELECT json_extract(document,'$.role'),json_extract(document,'$.analysis.role.role') FROM tracks WHERE id='A-track'")
        XCTAssertEqual(rows[0], [.text("kick"), .text("kick")])
        let other = try await db.query("SELECT revision FROM projects WHERE id='B'")
        XCTAssertEqual(other[0][0], .int(0))
    }
}


extension AuditRegressionTests {
    func testF03ProjectIdentityHydrationAndEmptyState() async throws {
        let (db, router) = try makeRouter(); try await populate(db, router, id: "A"); try await populate(db, router, id: "B")
        try await db.execute("UPDATE projects SET name='Same : | name' WHERE id IN ('A','B')")
        let search = await router.dispatch(IPCRequestEnvelope(command: "project.search", jsonPayload: ["query": .string("")]))
        let projects = try JSONDecoder().decode([StudioProjectItem].self, from: Data(try XCTUnwrap(search.result?["projectsJson"]).utf8))
        XCTAssertEqual(Set(projects.map(\.id)), ["A","B"])
        XCTAssertEqual(projects.map(\.name), ["Same : | name", "Same : | name"])
        let state = StudioUIState()
        for id in ["A", "B", "A"] {
            state.liveLastMasterPath = "old-project-master.wav"
            state.trackSoloStates = ["old-track": true]
            state.liveQCGates = [LiveQCGateItem(id: "old", value: "fake", status: "PASS", threshold: "", detail: "")]
            let opened = await router.dispatch(IPCRequestEnvelope(command: "project.open", jsonPayload: ["projectId": .string(id)]))
            XCTAssertTrue(opened.ok)
            try state.hydrateLiveProject(id: id, name: "Same : | name", graphJSON: try XCTUnwrap(opened.result?["graphJson"]))
            XCTAssertEqual(state.liveProjectId, id)
            XCTAssertEqual(state.liveTracks.map(\.id), ["\(id)-track"])
            XCTAssertEqual(state.liveVersions.map(\.id), ["\(id)-version"])
            XCTAssertTrue(state.trackSoloStates.isEmpty)
            XCTAssertNil(state.liveLastMasterPath)
            XCTAssertTrue(state.liveQCGates.isEmpty)
        }
        let count = try await db.query("SELECT count(*) FROM projects")
        XCTAssertEqual(count[0][0], .int(2))
        state.clearLiveProject()
        XCTAssertTrue(state.liveTracks.isEmpty); XCTAssertTrue(state.liveVersions.isEmpty)
        XCTAssertNil(state.liveProjectId)
    }
}


extension AuditRegressionTests {
    func testF17ModelCannotBecomeReadyWithoutVerifiedArtifactAndLoader() async throws {
        let (db, router) = try makeRouter()
        let bridge = AudioEngineBridge(db: db); let models = ModelManager(db: db, bridge: bridge)
        await models.registerHandlers(on: router)
        let document = try CanonicalJSON.serialize(["localPath": "/missing/weights.bin"])
        try await db.execute("INSERT INTO model_versions VALUES('htdemucs_mlx','qa','abc','INSTALLED',?)", params: [.text(document)])
        let update = await router.dispatch(IPCRequestEnvelope(command: "model.update", idempotencyKey: "missing-model-update", jsonPayload: ["modelId": .string("htdemucs_mlx")]))
        XCTAssertFalse(update.ok); XCTAssertEqual(update.error?.code, "MODEL_RELEASE_UNVERIFIED")
        let rows = try await db.query("SELECT state,document FROM model_versions WHERE model_id='htdemucs_mlx'")
        XCTAssertEqual(rows[0], [.text("INSTALLED"), .text(document)])
        let install = await router.dispatch(IPCRequestEnvelope(command: "model.install", idempotencyKey: "missing-install", jsonPayload: ["modelId": .string("htdemucs_mlx"), "version": .string("qa")]))
        XCTAssertFalse(install.ok); XCTAssertEqual(install.error?.code, "MODEL_RELEASE_UNVERIFIED")
        let injected = await router.dispatch(IPCRequestEnvelope(command: "model.verify", idempotencyKey: UUID().uuidString, jsonPayload: ["modelId": .string("htdemucs_mlx"), "localPath": .string("/unrelated"), "sha256": .string("replacement")]))
        XCTAssertEqual(injected.error?.code, "INVALID_ARGUMENT")
        let verify = await router.dispatch(IPCRequestEnvelope(command: "model.verify", idempotencyKey: UUID().uuidString, jsonPayload: ["modelId": .string("htdemucs_mlx")]))
        await bridge.stopWorker()
        XCTAssertEqual(verify.result?["state"], "MISSING")
        XCTAssertEqual(verify.result?["ok"], "false")
    }

    func testF44ConsentDefaultsAndF45CustomRootReachedByWorker() async throws {
        let state = StudioUIState()
        XCTAssertFalse(state.pluginDiscoveryConsent)
        XCTAssertTrue(state.pluginItems.isEmpty); XCTAssertTrue(state.queueJobs.isEmpty)
        let (db, router) = try makeRouter()
        let bridge = AudioEngineBridge(db: db); let plugins = PluginCoordinator(db: db, bridge: bridge)
        await plugins.registerHandlers(on: router)
        let blocked = await router.dispatch(IPCRequestEnvelope(command: "plugin.discover", idempotencyKey: UUID().uuidString, jsonPayload: [:]))
        XCTAssertEqual(blocked.error?.code, "CONSENT_REQUIRED")
        let root = (await db.dbURL).deletingLastPathComponent().appendingPathComponent("MixedCustomRoot")
        for name in ["QA.vst3", "QA.component"] { try FileManager.default.createDirectory(at: root.appendingPathComponent(name), withIntermediateDirectories: true) }
        let locator = await router.securityStore.registerURL(root)
        let add = await router.dispatch(try await BackendTestFixtures.pluginSettingsRequest(router: router, command: "plugin.addRoot", values: ["locatorToken": .string(locator)])); XCTAssertTrue(add.ok)
        let grant = await router.dispatch(try await BackendTestFixtures.pluginSettingsRequest(router: router, command: "plugin.setDiscoveryConsent", values: ["allowed": .bool(true)])); XCTAssertTrue(grant.ok)
        let discovered = await router.dispatch(IPCRequestEnvelope(command: "plugin.discover", idempotencyKey: UUID().uuidString, jsonPayload: [:]))
        await bridge.stopWorker()
        XCTAssertTrue(discovered.ok, discovered.error?.messageKey ?? "")
        // Foundation can retain /var while Python resolves it to /private/var.
        // Match the unique QA directory, then verify actual file identity below.
        let rows = try await db.query("SELECT format,native_id FROM plugin_catalog WHERE native_id LIKE ? ORDER BY format", params: [.text("%/\(root.deletingLastPathComponent().lastPathComponent)/MixedCustomRoot/QA.%")])
        XCTAssertEqual(rows.map { $0[0] }, [.text("AUv2"), .text("VST3")])
        for row in rows {
            guard case .text(let format) = row[0], case .text(let path) = row[1] else { return XCTFail("Invalid plugin row") }
            let expected = root.appendingPathComponent(format == "AUv2" ? "QA.component" : "QA.vst3")
            let actualInode = try FileManager.default.attributesOfItem(atPath: path)[.systemFileNumber] as? NSNumber
            let expectedInode = try FileManager.default.attributesOfItem(atPath: expected.path)[.systemFileNumber] as? NSNumber
            XCTAssertEqual(actualInode, expectedInode)
        }
    }

    func testF46LocatorRecognizesReleaseAndChecksActualHandshake() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("runtime-\(UUID().uuidString)")
        let release = root.appendingPathComponent("NativeWorkers/build/PluginWorker_artefacts/Release/PluginWorker")
        try FileManager.default.createDirectory(at: release.deletingLastPathComponent(), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.copyItem(at: URL(fileURLWithPath: "/usr/bin/false"), to: release)
        XCTAssertEqual(RuntimeLocator.pluginWorker(repoRoot: root), release)
        let invalid = await RuntimeLocator.verifiesHello(executable: release, version: "6.1")
        XCTAssertFalse(invalid, "Executable existence must not imply protocol readiness")
        if let native = ProcessInfo.processInfo.environment["AUTOMIX_QA_PLUGIN_WORKER"] {
            try FileManager.default.removeItem(at: release)
            try FileManager.default.copyItem(at: URL(fileURLWithPath: native), to: release)
            let valid = await RuntimeLocator.verifiesHello(executable: try XCTUnwrap(RuntimeLocator.pluginWorker(repoRoot: root)), version: "6.1")
            XCTAssertTrue(valid, "The real QA Release worker must authenticate and answer hello")
        }
    }
}


extension AuditRegressionTests {
    func testF10SupervisorStopInterruptsOutstandingRead() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("worker-stop-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let marker = root.appendingPathComponent("received")
        let python = try XCTUnwrap(RuntimeLocator.python(repoRoot: RegistryLoader.locateRepoRoot()))
        let script = "import os,sys,struct,time,pathlib; n=struct.unpack('<I',sys.stdin.buffer.read(4))[0]; sys.stdin.buffer.read(n); pathlib.Path(sys.argv[1]).write_text(str(os.getpid())+':'+str(os.getpgrp())); time.sleep(30)"
        let worker = WorkerSupervisor()
        try await worker.launch(executableURL: python.executable, arguments: ["-c", script, marker.path])
        let response = Task { try await worker.sendAndReceiveData(jsonData: Data(#"{"op":"slow"}"#.utf8), timeoutSeconds: 20) }
        let deadline = Date().addingTimeInterval(3)
        while !FileManager.default.fileExists(atPath: marker.path) && Date() < deadline { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(FileManager.default.fileExists(atPath: marker.path))
        let group = try String(contentsOf: marker, encoding: .utf8).split(separator: ":")
        XCTAssertEqual(group.first, group.last, "Owned process group must be identifiable for cancellation")
        let start = Date()
        await worker.stop()
        switch await response.result { case .success: XCTFail("Stopped request must not succeed"); case .failure: break }
        XCTAssertLessThan(Date().timeIntervalSince(start), 2)
        let running = await worker.isRunning; XCTAssertFalse(running)
    }

    func testF32SupervisorRejectsWrongCorrelationAndWriteWatchdog() async throws {
        let python = try XCTUnwrap(RuntimeLocator.python(repoRoot: RegistryLoader.locateRepoRoot()))
        let worker = WorkerSupervisor()
        let mismatch = "import sys,json,struct; n=struct.unpack('<I',sys.stdin.buffer.read(4))[0]; m=json.loads(sys.stdin.buffer.read(n)); b=json.dumps({'ok':True,'seq':m['seq']+1,'launchToken':m['launchToken']}).encode(); sys.stdout.buffer.write(struct.pack('<I',len(b))+b); sys.stdout.buffer.flush()"
        try await worker.launch(executableURL: python.executable, arguments: ["-c", mismatch])
        do { _ = try await worker.sendAndReceiveData(jsonData: Data(#"{"op":"hello"}"#.utf8)); XCTFail("Wrong seq must fail") }
        catch { XCTAssertTrue(error is WorkerSupervisorError) }
        try await worker.launch(executableURL: python.executable, arguments: ["-c", "import time; time.sleep(30)"])
        let data = try JSONSerialization.data(withJSONObject: ["op":"never-read", "padding":String(repeating:"x", count:500000)])
        let start = Date()
        do { _ = try await worker.sendAndReceiveData(jsonData: data, timeoutSeconds: 0.2); XCTFail("Blocked pipe must time out") }
        catch { XCTAssertTrue(error is WorkerSupervisorError) }
        XCTAssertLessThan(Date().timeIntervalSince(start), 2)
        let running = await worker.isRunning; XCTAssertFalse(running)
    }
}


extension AuditRegressionTests {
    func testF10QueuedCancelAndFrozenSnapshotRevision() async throws {
        let (db,router)=try makeRouter();try await populate(db,router,id:"A")
        try await db.execute("DELETE FROM automation WHERE effect_id='A-effect'")
        try await db.execute("INSERT INTO settings(key,document) VALUES('queue.control','{\"paused\":true}')")
        let bridge=AudioEngineBridge(db:db);let processing=try ProcessingExportCoordinator(db:db,bridge:bridge)
        await bridge.registerHandlers(on:router);await processing.registerHandlers(on:router)
        let started=await router.dispatch(IPCRequestEnvelope(command: "processing.start", projectId: "A", expectedRevision: 0, idempotencyKey: "queued-start", jsonPayload: ["intent": try BackendTestFixtures.renderIntent(profile: "balanced")]))
        XCTAssertTrue(started.ok,started.error?.messageKey ?? "")
        let jobID=try XCTUnwrap(started.result?["jobId"])
        let snapshotHash=try XCTUnwrap(started.result?["snapshotHash"])
        let mutation=await router.dispatch(IPCRequestEnvelope(command: "track.setGain", projectId: "A", expectedRevision: 0, idempotencyKey: UUID().uuidString, jsonPayload: ["trackId": .string("A-track"), "gainDb": .number(-9)]))
        XCTAssertTrue(mutation.ok)
        let rows=try await db.query("SELECT revision,document FROM snapshots WHERE hash=?",params:[.text(snapshotHash)])
        XCTAssertEqual(rows[0][0],.int(0))
        guard case .text(let json)=rows[0][1] else { return XCTFail("Missing snapshot") }
        let frozen=try JSONValue.decode(Data(json.utf8))
        XCTAssertEqual(frozen["tracks"]?.array?.first?["gainDb"],.integer(0))
        let cancelled=await router.dispatch(IPCRequestEnvelope(command:"processing.cancel",projectId:"A",idempotencyKey:"cancel-queued",jsonPayload:["jobId":.string(jobID)]))
        XCTAssertTrue(cancelled.ok);XCTAssertEqual(cancelled.result?["state"],"cancelled")
        let pending=try await db.renderJob(jobID);XCTAssertEqual(pending.state,"cancelled")
        let versions=try await db.query("SELECT count(*) FROM render_versions WHERE project_id='A'")
        XCTAssertEqual(versions[0][0],.int(1))
        await bridge.stopWorker()
    }

    func testF11RenderPublicationAndInjectedDatabaseFailurePreservePreviousVersion() async throws {
        for injectFailure in [false,true] {
            let (db,router)=try makeRouter();try await populate(db,router,id:"A")
            try await db.execute("DELETE FROM automation WHERE effect_id='A-effect'")
            if injectFailure { try await db.execute("CREATE TRIGGER qa_reject_version BEFORE INSERT ON render_versions BEGIN SELECT RAISE(FAIL,'QA injected version failure'); END") }
            let root=(await db.dbURL).deletingLastPathComponent(),source=root.appendingPathComponent("A-source.wav")
            let original=try CanonicalJSON.sha256Hex(fileAt:source)
            let bridge=AudioEngineBridge(db:db);let processing=try ProcessingExportCoordinator(db:db,bridge:bridge)
            await processing.registerHandlers(on:router)
            let missing=await router.dispatch(IPCRequestEnvelope(command: "processing.start", projectId: "missing", expectedRevision: 0, idempotencyKey: UUID().uuidString, jsonPayload: ["intent": try BackendTestFixtures.renderIntent(profile: "balanced")]))
            XCTAssertFalse(missing.ok)
            let ack=await router.dispatch(IPCRequestEnvelope(command: "processing.start", projectId: "A", expectedRevision: 0, idempotencyKey: "render-start", jsonPayload: ["intent": try BackendTestFixtures.renderIntent(profile: "balanced")]))
            XCTAssertTrue(ack.ok,ack.error?.messageKey ?? "")
            let id=try XCTUnwrap(ack.result?["jobId"])
            let response=try await processing.waitForJob(id,projectID:"A",timeout:20)
            await bridge.stopWorker()
            XCTAssertEqual(try CanonicalJSON.sha256Hex(fileAt:source),original)
            let versions=try await db.query("SELECT count(*) FROM render_versions WHERE project_id='A'")
            if injectFailure {
                XCTAssertFalse(response.ok);XCTAssertEqual(response.error?.code,"JOB_FAILED")
                XCTAssertEqual(versions[0][0],.int(1))
                let artifacts=try await db.query("SELECT count(*) FROM artifacts")
                XCTAssertEqual(artifacts[0][0],.int(1))
            } else {
                XCTAssertTrue(response.ok,response.error?.messageKey ?? "")
                XCTAssertEqual(versions[0][0],.int(2))
                XCTAssertNotNil(response.result?["versionId"])
                let output=try XCTUnwrap(response.result?["masterOutputPath"])
                let file=try AVAudioFile(forReading:URL(fileURLWithPath:output))
                XCTAssertEqual(file.length,48000)
                XCTAssertNotEqual(response.result?["qcOverall"],"PASS", "A stationary short tone must retain measured QC warnings")
                let copied=await router.dispatch(IPCRequestEnvelope(command: "project.saveCopy", projectId: "A", expectedRevision: 0, idempotencyKey: UUID().uuidString, jsonPayload: ["projectId": .string("A"), "name": .string("Rendered Copy")]))
                XCTAssertTrue(copied.ok,copied.error?.messageKey ?? "")
            }
            let events=try await db.query("SELECT seq FROM job_events WHERE job_id=? ORDER BY seq",params:[.text(id)])
            XCTAssertEqual(events.map { $0[0] },(1...events.count).map { .int(Int64($0)) })
        }
    }
}


extension AuditRegressionTests {
    func testF18QueuePersistsReorderEditAndResumeAcrossManagers() async throws {
        let (db,router)=try makeRouter();try await populate(db,router,id:"A");try await populate(db,router,id:"B")
        try await db.execute("DELETE FROM automation")
        let bridge=AudioEngineBridge(db:db);let processing=try ProcessingExportCoordinator(db:db,bridge:bridge)
        await processing.registerHandlers(on:router)
        let pause=await router.dispatch(IPCRequestEnvelope(command:"queue.pauseAll",idempotencyKey:"hold-queue",jsonPayload:[:]))
        XCTAssertTrue(pause.ok)
        let sample=try JSONValue.decode(Data(contentsOf:RegistryLoader.locateRepoRoot().appendingPathComponent("contracts/snapshot.example.json")))
        var intent=try XCTUnwrap(sample["intent"]?.object)
        let add=await router.dispatch(IPCRequestEnvelope(command:"queue.add",idempotencyKey:"add-two",jsonPayload:["projectIds":.array([.string("A"),.string("B")]),"intent":.object(intent)]))
        XCTAssertTrue(add.ok,add.error?.messageKey ?? "")
        let ids=try JSONDecoder().decode([String].self,from:Data(try XCTUnwrap(add.result?["jobIdsJson"]).utf8))
        XCTAssertEqual(ids.count,2)
        let ordered=await router.dispatch(IPCRequestEnvelope(command:"queue.reorder",idempotencyKey:"reorder",jsonPayload:["orderedJobIds":.array(ids.reversed().map(JSONValue.string))]))
        XCTAssertTrue(ordered.ok)
        let before=try await db.renderJob(ids[0])
        intent["goals"] = .object(["vocal":.integer(80),"bass":.integer(50),"space":.integer(50),"punch":.integer(50)])
        let edit=await router.dispatch(IPCRequestEnvelope(command:"queue.edit",idempotencyKey:"edit",jsonPayload:["jobId":.string(ids[0]),"intent":.object(intent)]))
        XCTAssertTrue(edit.ok,edit.error?.messageKey ?? "")
        let after=try await db.renderJob(ids[0]);XCTAssertNotEqual(before.snapshotHash,after.snapshotHash)
        let original=try await db.query("SELECT count(*) FROM snapshots WHERE hash=?",params:[.text(before.snapshotHash)]);XCTAssertEqual(original[0][0],.int(1))
        let databaseURL=await db.dbURL
        let reopenedDB=try DatabaseStore(dbURL:databaseURL)
        let manager=QueueManager(db:reopenedDB,resourceManager:ResourceManager(),fsm:try StateMachineEngine())
        let reopened=try await manager.listJobs().filter { ids.contains($0.id) }
        XCTAssertEqual(reopened.map(\.id),Array(ids.reversed()))
        let removed=await router.dispatch(IPCRequestEnvelope(command:"queue.remove",idempotencyKey:"remove",jsonPayload:["jobId":.string(ids[1])]))
        XCTAssertTrue(removed.ok)
        let invalid=await router.dispatch(IPCRequestEnvelope(command:"queue.reorder",idempotencyKey:"invalid-order",jsonPayload:["orderedJobIds":.array(ids.map(JSONValue.string))]))
        XCTAssertFalse(invalid.ok)
        try await processing.shutdown()
        let router2=try IPCCommandRouter(db:reopenedDB,backupDirectory:databaseURL.deletingLastPathComponent().appendingPathComponent("other-backups"))
        let bridge2=AudioEngineBridge(db:reopenedDB);let processing2=try ProcessingExportCoordinator(db:reopenedDB,bridge:bridge2)
        await processing2.registerHandlers(on:router2)
        let held=try await reopenedDB.renderJob(ids[0]);XCTAssertEqual(held.state,"queued");XCTAssertEqual(held.document["recoveryHold"],.bool(true))
        let resume=await router2.dispatch(IPCRequestEnvelope(command:"queue.resume",idempotencyKey:"resume",jsonPayload:[:]))
        XCTAssertTrue(resume.ok,resume.error?.messageKey ?? "")
        let result=try await processing2.waitForJob(ids[0],projectID:"A",timeout:20)
        XCTAssertTrue(result.ok,result.error?.messageKey ?? "")
        let cancelled=try await reopenedDB.renderJob(ids[1]);XCTAssertEqual(cancelled.state,"cancelled")
        try await processing2.shutdown()
    }
}


extension AuditRegressionTests {
    func testF12OnlyVerifiedVersionExportsAndWarningAcceptanceKeepsMeasuredQC() async throws {
        let (db,router)=try makeRouter();try await populate(db,router,id:"A");try await populate(db,router,id:"B")
        try await db.execute("DELETE FROM automation WHERE effect_id='A-effect'")
        let root=(await db.dbURL).deletingLastPathComponent(),source=root.appendingPathComponent("A-source.wav")
        let format=try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate:48000,channels:1))
        let pcm=try XCTUnwrap(AVAudioPCMBuffer(pcmFormat:format,frameCapacity:48000));pcm.frameLength=48000
        var seed:UInt64=42
        func uniform()->Double { seed=seed &* 6364136223846793005 &+ 1;return (Double(seed>>11)+0.5)/9007199254740992 }
        for frame in 0..<48000 { pcm.floatChannelData![0][frame]=Float(0.06*sqrt(-2*log(uniform()))*cos(2*Double.pi*uniform())) }
        do { let file=try AVAudioFile(forWriting:source,settings:format.settings);try file.write(from:pcm) }
        let sourceHash=try CanonicalJSON.sha256Hex(fileAt:source)
        try await db.execute("UPDATE assets SET sha256=? WHERE id='A-asset'",params:[.text(sourceHash)])
        let bridge=AudioEngineBridge(db:db);let processor=try ProcessingExportCoordinator(db:db,bridge:bridge)
        await processor.registerHandlers(on:router)
        let ack=await router.dispatch(IPCRequestEnvelope(command: "processing.start", projectId: "A", expectedRevision: 0, idempotencyKey: "qc-render", jsonPayload: ["intent": try BackendTestFixtures.renderIntent(profile: "natural")]))
        let jobID=try XCTUnwrap(ack.result?["jobId"])
        let rendered=try await processor.waitForJob(jobID,projectID:"A",timeout:20)
        XCTAssertTrue(rendered.ok,rendered.error?.messageKey ?? "")
        let versionID=try XCTUnwrap(rendered.result?["versionId"])
        XCTAssertEqual(rendered.result?["qcOverall"],"WARN",rendered.result?["resultJson"] ?? "")
        let destination=root.appendingPathComponent("exports");try FileManager.default.createDirectory(at:destination,withIntermediateDirectories:true)
        let token=await router.securityStore.registerURL(destination)
        var reviewToken:String?
        func export(_ name:String,project:String?="A")->IPCRequestEnvelope {
            var payload:[String:JSONValue] = ["versionId":.string(versionID),"spec":.object(["versionId":.string(versionID),"outputTypes":.array([.string("master")]),"format":.string("wav"),"rate":.integer(48000),"channels":.integer(2),"destinationToken":.string(token),"filename":.string(name),"collisionPolicy":.string("ask"),"bitDepth":.integer(24)])]
            if let reviewToken { payload["confirmationToken"] = .string(reviewToken) }
            return IPCRequestEnvelope(command:"export.start",projectId:project,idempotencyKey:name,jsonPayload:payload)
        }
        let blocked=await router.dispatch(export("blocked.wav"));XCTAssertFalse(blocked.ok)
        XCTAssertFalse(FileManager.default.fileExists(atPath:destination.appendingPathComponent("blocked.wav").path))
        let metadata=try await db.query("SELECT v.snapshot_hash,q.document FROM render_versions v JOIN qc_reports q ON q.version_id=v.id WHERE v.id=?",params:[.text(versionID)])
        guard case .text(let snapshotHash)=metadata[0][0],case .text(let qcJSON)=metadata[0][1] else { return XCTFail("QC missing") }
        let measured=try JSONValue.decode(Data(qcJSON.utf8))
        reviewToken=await router.securityStore.registerExportReview(versionID:versionID,snapshotHash:snapshotHash,qcHash:try CanonicalJSON.sha256Hex(of:measured.foundation))
        let qc=try await db.query("SELECT json_extract(document,'$.overall') FROM qc_reports WHERE version_id=?",params:[.text(versionID)])
        XCTAssertEqual(qc[0][0],.text("WARN"))
        let unscoped=await router.dispatch(export("unscoped.wav",project:nil));XCTAssertFalse(unscoped.ok)
        let wrongProject=await router.dispatch(export("wrong-project.wav",project:"B"));XCTAssertFalse(wrongProject.ok)
        let good=await router.dispatch(export("final.wav"));XCTAssertTrue(good.ok,good.error?.messageKey ?? "");XCTAssertEqual(good.result?["verified"],"true")
        let exported=try AVAudioFile(forReading:destination.appendingPathComponent("final.wav"));XCTAssertEqual(exported.length,48000)
        let master=URL(fileURLWithPath:try XCTUnwrap(rendered.result?["masterOutputPath"]))
        let handle=try FileHandle(forUpdating:master);try handle.seekToEnd();try handle.write(contentsOf:Data([0,0]));try handle.close()
        let changed=await router.dispatch(export("changed.wav"));XCTAssertFalse(changed.ok)
        XCTAssertFalse(FileManager.default.fileExists(atPath:destination.appendingPathComponent("changed.wav").path))
        XCTAssertEqual(try CanonicalJSON.sha256Hex(fileAt:source),sourceHash)
        let count=try await db.query("SELECT count(*) FROM exports WHERE version_id=? AND json_extract(document,'$.state')='completed'",params:[.text(versionID)]);XCTAssertEqual(count[0][0],.int(1))
        let failedAttempts=try await db.query("SELECT count(*) FROM exports WHERE version_id=? AND json_extract(document,'$.state')='failed'",params:[.text(versionID)]);XCTAssertEqual(failedAttempts[0][0],.int(2))
        try await processor.shutdown()
    }
}


extension AuditRegressionTests {
    func testAutomationScopeBoundsDuplicateAndLockedPoints() async throws {
        let (db,router)=try makeRouter();try await populate(db,router,id:"A");try await populate(db,router,id:"B")
        try await db.execute("DELETE FROM automation WHERE effect_id='A-effect'")
        try await db.execute("UPDATE effects SET document=json_set(document,'$.locked',json('false')) WHERE id='A-effect'")
        let bridge=AudioEngineBridge(db:db);await bridge.registerHandlers(on:router)
        func edit(_ operation:String,_ frame:Int64,_ value:Int64,_ locked:Bool,_ revision:Int,project:String="A",key:String=UUID().uuidString) async -> IPCResponseEnvelope {
            let request=IPCRequestEnvelope(command:"automation.edit",projectId:project,expectedRevision:revision,idempotencyKey:key,jsonPayload:["laneId":.string("A-curve"),"operation":.string(operation),"point":.object(["frame":.integer(frame),"value":.integer(value),"locked":.bool(locked)])])
            return await router.dispatchAutomationFromNative(request,context:NativeAutomationEditContext(projectID:project,expectedRevision:revision,effectID:"A-effect",targetParam:"gain.db",smoothingMs:20))
        }
        let added=await edit("add",0,-6,true,0);XCTAssertTrue(added.ok,added.error?.messageKey ?? "")
        for (operation,frame,value,locked,revision,project) in [("add",Int64(0),Int64(-12),false,1,"A"),("remove",0,-6,false,1,"A"),("add",2400,100,false,1,"A"),("update",0,-3,false,0,"A"),("update",0,-3,false,0,"B")] {
            let result=await edit(operation,frame,value,locked,revision,project:project);XCTAssertFalse(result.ok)
        }
        let second=await edit("add",2400,-12,false,1,key:"add-second-point");XCTAssertTrue(second.ok,second.error?.messageKey ?? "")
        let replay=await edit("add",2400,-12,false,1,key:"add-second-point");XCTAssertEqual(replay.result?["revision"],"2")
        let reset=await edit("reset",0,0,false,2);XCTAssertTrue(reset.ok)
        let rows=try await db.query("SELECT document FROM automation WHERE id='A-curve'")
        guard case .text(let json)=rows[0][0] else { return XCTFail("Lane missing") }
        let lane=try JSONValue.decode(Data(json.utf8))
        XCTAssertEqual(lane["points"]?.array,[.object(["frame":.integer(0),"value":.integer(-6),"locked":.bool(true)])])
        let other=try await db.query("SELECT revision FROM projects WHERE id='B'");XCTAssertEqual(other[0][0],.int(0))
    }

    func testLegacyAutomationPointsRemainEditableAndWholeCurveIsPreserved() async throws {
        let (db,router)=try makeRouter();try await populate(db,router,id:"A")
        try await db.execute("DELETE FROM automation WHERE effect_id='A-effect'")
        try await db.execute("UPDATE effects SET document=json_set(document,'$.locked',json('false')) WHERE id='A-effect'")
        for (id,frame,value) in [("old-zero","0","-6"),("old-second","1000","-9")] {
            let document=try CanonicalJSON.serialize(["targetParam":"gain.db","frame":frame,"value":value])
            try await db.execute("INSERT INTO automation(id,effect_id,document) VALUES(?,'A-effect',?)",params:[.text(id),.text(document)])
        }
        let before=try await db.projectArchive(projectID:"A")
        let readable=try ProjectSnapshot.build(archive:before,intentJSON:nil)
        let beforePoints=try JSONValue.decode(Data(readable.json.utf8))["automation"]?.array?.first?["points"]?.array
        XCTAssertEqual(beforePoints?.count,2)
        XCTAssertEqual(beforePoints?.first?["value"],.integer(-6))
        let unchanged=try await db.projectArchive(projectID:"A")
        XCTAssertEqual(before.tables["automation"],unchanged.tables["automation"])
        let bridge=AudioEngineBridge(db:db);await bridge.registerHandlers(on:router)
        let request=IPCRequestEnvelope(command:"automation.edit",projectId:"A",expectedRevision:0,idempotencyKey:"edit-legacy",jsonPayload:["laneId":.string("old-zero"),"operation":.string("update"),"point":.object(["frame":.integer(0),"value":.integer(-3),"locked":.bool(false)])])
        let result=await router.dispatch(request)
        XCTAssertTrue(result.ok,result.error?.messageKey ?? "")
        let archive=try await db.projectArchive(projectID:"A")
        let snapshot=try ProjectSnapshot.build(archive:archive,intentJSON:nil)
        let value=try JSONValue.decode(Data(snapshot.json.utf8))
        let points=try XCTUnwrap(value["automation"]?.array?.first?["points"]?.array)
        XCTAssertEqual(points.count,2)
        XCTAssertEqual(points[0]["value"],.integer(-3));XCTAssertEqual(points[1]["frame"],.integer(1000));XCTAssertEqual(points[1]["value"],.integer(-9))
    }
}


extension AuditRegressionTests {
    func testPersistedAutomationRejectsAmbiguousOrUnsafeHistoricalPoints() throws {
        let definitions:[String:JSONValue] = ["gain.db":.object(["type":.string("number"),"automatable":.bool(true),"min":.integer(-24),"max":.integer(24)])]
        func row(_ frame:String,_ value:String = "-6",locked:String = "false")->JSONValue {
            .object(["targetParam":.string("gain.db"),"frame":.string(frame),"value":.string(value),"locked":.string(locked)])
        }
        func normalize(_ rows:[(String,JSONValue)]) throws -> [PersistedAutomation.Lane] {
            try PersistedAutomation.normalize(rows,effectID:"effect",kind:"gain",definitions:definitions)
        }
        let locked=try normalize([("old",row("0",locked:"true"))])
        XCTAssertEqual(locked.first?.document["points"]?.array?.first?["locked"],.bool(true))
        for rows in [[("a",row("0")),("b",row("0"))],[("a",row("9223372036854775808"))],[("a",row("-1"))],[("a",row("0","NaN"))],[("a",row("0","25"))]] {
            XCTAssertThrowsError(try normalize(rows))
        }
        let canonical=JSONValue.object(try XCTUnwrap(locked.first?.document))
        XCTAssertThrowsError(try normalize([("canonical",canonical),("legacy",row("10"))]))
    }
}


extension AuditRegressionTests {
    func testF43TypedIntentApplyPersistsRevisionAndFrozenJobGoals() async throws {
        let (db,router)=try makeRouter();try await populate(db,router,id:"A");try await populate(db,router,id:"B")
        try await db.execute("DELETE FROM automation WHERE effect_id='A-effect'")
        let initial=try ProjectSnapshot.build(archive:await db.projectArchive(projectID:"A"),intentJSON:nil)
        var intent=try XCTUnwrap(JSONValue.decode(Data(initial.json.utf8))["intent"]?.object)
        intent["goals"] = .object(["vocal":.integer(80),"bass":.integer(35),"space":.integer(50),"punch":.integer(50)])
        intent["styleTarget"] = .string("natural")
        let bridge=AudioEngineBridge(db:db);await bridge.registerHandlers(on:router)
        let request=IPCRequestEnvelope(command:"intent.apply",projectId:"A",expectedRevision:0,idempotencyKey:"apply-intent",jsonPayload:["intent":.object(intent)])
        let applied=await router.dispatch(request)
        XCTAssertTrue(applied.ok,applied.error?.messageKey ?? "")
        guard applied.ok else { return }
        XCTAssertEqual(applied.result?["revision"],"1")
        let replay=await router.dispatch(request);XCTAssertEqual(replay.result?["revision"],"1")
        let stale=await router.dispatch(IPCRequestEnvelope(command:"intent.apply",projectId:"A",expectedRevision:0,idempotencyKey:"stale-intent",jsonPayload:["intent":.object(intent)]));XCTAssertEqual(stale.error?.code,"CAS_CONFLICT")
        let jobResponse=try await db.enqueueRender(IPCRequestEnvelope(command: "processing.start", projectId: "A", expectedRevision: 1, idempotencyKey: UUID().uuidString, jsonPayload: ["intent": try BackendTestFixtures.renderIntent(profile: "balanced")]),intentJSON:nil)
        let job=try await db.renderJob(XCTUnwrap(jobResponse.result?["jobId"]))
        XCTAssertEqual(job.document["spec"]?["intent"],.object(intent))
        let parsed=await router.dispatch(IPCRequestEnvelope(command:"intent.parse",projectId:"A",jsonPayload:["text":.string("vocal rõ hơn"),"locale":.string("vi")]))
        XCTAssertTrue(parsed.ok)
        let draft=try JSONValue.decode(Data(XCTUnwrap(parsed.result?["intentJson"]).utf8))
        XCTAssertEqual(draft["goals"]?["vocal"],.integer(95));XCTAssertEqual(draft["goals"]?["bass"],.integer(35))
        let unsupported=await router.dispatch(IPCRequestEnvelope(command:"intent.parse",projectId:"A",jsonPayload:["text":.string("xyz"),"locale":.string("vi")]))
        XCTAssertEqual(unsupported.result?["status"],"INTENT_UNSUPPORTED")
        let other=try await db.query("SELECT revision FROM projects WHERE id='B'");XCTAssertEqual(other[0][0],.int(0))
        let current=try await db.query("SELECT revision FROM projects WHERE id='A'");XCTAssertEqual(current[0][0],.int(1))
        var denied=intent;denied["permissions"] = .array([.object(["trackId":.string("A-track"),"kind":.string("pitch"),"region":.object(["startFrame":.integer(0),"endFrame":.integer(48000)]),"sourceHash":.string(String(repeating:"a",count:64)),"allowed":.bool(true)])])
        let grant=await router.dispatch(IPCRequestEnvelope(command:"intent.apply",projectId:"A",expectedRevision:1,idempotencyKey:"forged-consent",jsonPayload:["intent":.object(denied)]));XCTAssertFalse(grant.ok)
    }
}


extension AuditRegressionTests {
    @MainActor func testIntentDraftHydrationSliderResetAndProjectSwitch() throws {
        let state=StudioUIState()
        let json=try CanonicalJSON.serialize(["goals":["vocal":80,"bass":35,"space":50,"punch":50],"styleTarget":"natural"])
        try state.setIntentDraft(json:json,status:"INTENT_OK",sourceText:"vocal 80%",revision:7)
        XCTAssertEqual(state.liveIntentGoals["vocal"],80);XCTAssertEqual(state.liveIntentDraftRevision,7)
        state.setIntentGoal("bass",value:60);XCTAssertTrue(state.liveIntentGoalsDirty)
        XCTAssertEqual(state.liveIntentStatus,"DRAFT_CHANGED");XCTAssertEqual(state.liveIntentGoals["bass"],60)
        state.setIntentGoal("vocal",value:500);XCTAssertEqual(state.liveIntentGoals["vocal"],100)
        state.clearLiveProject()
        XCTAssertEqual(state.liveIntentGoals["vocal"],50);XCTAssertNil(state.liveIntentDraftJSON)
        XCTAssertFalse(state.liveIntentApplying);XCTAssertFalse(state.liveIntentGoalsDirty)
    }
}


extension AuditRegressionTests {
    func testF42PresetRoundTripAppliesNativeEffectsAndIntentAtomically() async throws {
        let (db,router)=try makeRouter();try await populate(db,router,id:"A");try await populate(db,router,id:"B")
        try await db.execute("DELETE FROM automation WHERE effect_id='A-effect'")
        let initial=try ProjectSnapshot.build(archive:await db.projectArchive(projectID:"A"),intentJSON:nil)
        var intent=try XCTUnwrap(JSONValue.decode(Data(initial.json.utf8))["intent"]?.object)
        intent["goals"] = .object(["vocal":.integer(75),"bass":.integer(40),"space":.integer(50),"punch":.integer(50)])
        intent["styleTarget"] = .string("natural")
        intent["task"] = .string("mix_only");intent["mode"] = .string("fast");intent["intensity"] = .integer(0)
        let saved=await router.dispatch(IPCRequestEnvelope(command:"preset.save",projectId:"A",expectedRevision:0,idempotencyKey:"save-preset",jsonPayload:["name":.string("QA Preset"),"intent":.object(intent)]))
        XCTAssertTrue(saved.ok,saved.error?.messageKey ?? "")
        guard saved.ok,let presetID=saved.result?["id"] else { return }
        let rows=try await db.query("SELECT document FROM presets WHERE id=?",params:[.text(presetID)])
        guard case .text(let raw)=rows[0][0] else { return XCTFail("preset missing") }
        let preset=try JSONValue.decode(Data(raw.utf8))
        XCTAssertEqual(preset["intent"]?["goals"]?["vocal"],.integer(75))
        XCTAssertEqual(preset["intent"]?["permissions"],.array([]))
        XCTAssertFalse(raw.contains("source.wav"));XCTAssertFalse(raw.contains("sourceHash"))
        let states=try XCTUnwrap(preset["roleParams"]?["targets"]?.array?.first?["effects"]?.array)
        XCTAssertEqual(states.first?["params"]?["gain.db"],.integer(-6))
        XCTAssertEqual(Set(states.first?["paramLocks"]?.array?.compactMap(\.string) ?? []),Set(["gain.db","gain.pan","gain.mute"]))
        try await db.execute(#"UPDATE effects SET document='{"type":"gain","mode":"manual","params":{"gain.db":-18}}' WHERE id='A-effect'"#)
        let replay=await router.dispatch(IPCRequestEnvelope(command:"preset.apply",projectId:"A",expectedRevision:0,idempotencyKey:"apply-preset",jsonPayload:["presetId":.string(presetID)]))
        XCTAssertTrue(replay.ok,replay.error?.messageKey ?? "")
        XCTAssertEqual(replay.result?["revision"],"1")
        let snapshot=try ProjectSnapshot.build(archive:await db.projectArchive(projectID:"A"),intentJSON:nil)
        let value=try JSONValue.decode(Data(snapshot.json.utf8))
        XCTAssertEqual(value["intent"]?["goals"]?["vocal"],.integer(75))
        XCTAssertEqual(value["effects"]?.array?.first?["params"]?["gain.db"],.integer(-6))
        let other=try await db.query("SELECT revision FROM projects WHERE id='B'");XCTAssertEqual(other[0][0],.int(0))
        let bridge=AudioEngineBridge(db:db)
        let root=(await db.dbURL).deletingLastPathComponent()
        let payload:JSONValue = .object(["op":.string("processing.render"),"snapshot":value,"sources":.object(snapshot.sources.mapValues(JSONValue.string)),"directory":.string(root.appendingPathComponent("preset-audio").path)])
        let result=try JSONValue.decode(await bridge.callWorkerData(jsonData:JSONEncoder().encode(payload)))
        let path=try XCTUnwrap(result["outputs"]?.array?.first?["path"]?.string)
        let audio=try AVAudioFile(forReading:URL(fileURLWithPath:path))
        let buffer=try XCTUnwrap(AVAudioPCMBuffer(pcmFormat:audio.processingFormat,frameCapacity:AVAudioFrameCount(audio.length)))
        try audio.read(into:buffer)
        let peak=(0..<Int(buffer.frameLength)).map { abs(buffer.floatChannelData![0][$0]) }.max() ?? 0
        XCTAssertEqual(Double(peak),0.2*pow(10,-6.0/20)/sqrt(2),accuracy:0.00001)
        await bridge.stopWorker()

    }
}


extension AuditRegressionTests {
    func testPresetConflictAmbiguousTargetsLocksAndScopedReplacement() async throws {
        let (db,router)=try makeRouter();try await populate(db,router,id:"A");try await populate(db,router,id:"B")
        let saved=await router.dispatch(IPCRequestEnvelope(command: "preset.save", projectId: "A", expectedRevision: 0, idempotencyKey: "save-full", jsonPayload: ["name": .string("Saved"), "intent": try BackendTestFixtures.renderIntent()]))
        let id=try XCTUnwrap(saved.result?["id"])
        let conflict=await router.dispatch(IPCRequestEnvelope(command: "preset.save", idempotencyKey: UUID().uuidString, jsonPayload: ["name": .string(" saved "), "intent": try BackendTestFixtures.renderIntent()]))
        XCTAssertFalse(conflict.ok)
        let listed=await router.dispatch(IPCRequestEnvelope(command: "preset.list", jsonPayload: [:]));XCTAssertEqual(listed.result?["count"],"1")
        let preset=try JSONValue.decode(Data(XCTUnwrap(saved.result?["presetJson"]).utf8))
        // An unrelated ambiguous project cannot be modified by a guessed role mapping.
        try await db.execute("INSERT INTO tracks(id,project_id,asset_id,bus_id,document) VALUES('B-second','B','B-asset','B-child','{}')")
        let ambiguous=await router.dispatch(IPCRequestEnvelope(command:"preset.apply",projectId:"B",expectedRevision:0,idempotencyKey:"ambiguous",jsonPayload:["presetId":.string(id)]))
        XCTAssertEqual(ambiguous.error?.messageKey,"preset.targetMappingRequired")
        // A current lock wins over the stored preset. The entire apply rolls back.
        try await db.execute(#"UPDATE effects SET document='{"type":"gain","mode":"manual","params":{"gain.db":-18},"paramLocks":["gain.db"]}' WHERE id='A-effect'"#)
        let locked=await router.dispatch(IPCRequestEnvelope(command:"preset.apply",projectId:"A",expectedRevision:0,idempotencyKey:"locked",jsonPayload:["presetId":.string(id)]))
        XCTAssertEqual(locked.error?.messageKey,"preset.parameterLocked")
        let revisions=try await db.query("SELECT revision FROM projects WHERE id IN ('A','B')");XCTAssertTrue(revisions.allSatisfy { $0[0] == .int(0) })
        let before=try await db.presetContentHash(id:id)
        let token=await router.securityStore.registerConfirmation(action:"preset.replace",entityID:id,contentHash:before)
        func replacement(_ token:String)->IPCRequestEnvelope {
            IPCRequestEnvelope(command:"preset.replace",idempotencyKey:UUID().uuidString,jsonPayload:["presetId":.string(id),"name":.string("Replaced"),"intent":preset["intent"]!,"confirmationToken":.string(token)])
        }
        let bad=await router.dispatch(replacement("unissued"));XCTAssertFalse(bad.ok)
        let good=await router.dispatch(replacement(token));XCTAssertTrue(good.ok,good.error?.messageKey ?? "")
        let reused=await router.dispatch(replacement(token));XCTAssertFalse(reused.ok)
        let after=try await db.presetContentHash(id:id);XCTAssertNotEqual(after,before)
        let stored=try await db.query("SELECT count(*) FROM presets");XCTAssertEqual(stored[0][0],.int(1))
        let bridge=AudioEngineBridge(db:db);await bridge.registerHandlers(on:router)
        let edit=await router.dispatch(IPCRequestEnvelope(command: "effect.setParams", projectId: "A", expectedRevision: 0, idempotencyKey: UUID().uuidString, jsonPayload: ["effectId": .string("A-effect"), "params": try JSONValue.decode(Data(("{\"gain.db\":-9}").utf8))]))
        XCTAssertFalse(edit.ok)
        let unlock=await router.dispatch(IPCRequestEnvelope(command: "effect.lock", projectId: "A", expectedRevision: 0, idempotencyKey: UUID().uuidString, jsonPayload: ["effectId": .string("A-effect"), "parameterPath": .string("gain.db"), "locked": .bool(false)]))
        XCTAssertTrue(unlock.ok)
        let unlockedEdit=await router.dispatch(IPCRequestEnvelope(command: "effect.setParams", projectId: "A", expectedRevision: 1, idempotencyKey: UUID().uuidString, jsonPayload: ["effectId": .string("A-effect"), "params": try JSONValue.decode(Data(("{\"gain.db\":-9}").utf8))]))
        XCTAssertTrue(unlockedEdit.ok,unlockedEdit.error?.messageKey ?? "")
    }
}

extension AuditRegressionTests {
    func testSoloMonitorRestoresPreviousABAudioAndPausedPosition() throws {
        let root=(ProcessInfo.processInfo.environment["AUTOMIX_QA_ROOT"].map { URL(fileURLWithPath:$0) } ?? FileManager.default.temporaryDirectory).appendingPathComponent("tmp/solo-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:root) }
        let mono=try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate:48000,channels:1))
        func make(_ name:String,_ amplitude:Float) throws -> URL {
            let url=root.appendingPathComponent(name),pcm=try XCTUnwrap(AVAudioPCMBuffer(pcmFormat:mono,frameCapacity:48000));pcm.frameLength=48000
            for i in 0..<48000 { pcm.floatChannelData![0][i]=amplitude*Float(sin(Double(i)*2 * .pi*440/48000)) }
            let file=try AVAudioFile(forWriting:url,settings:mono.settings);try file.write(from:pcm);return url
        }
        let original=try make("original.wav",0.2),processed=try make("processed.wav",0.1),solo=try make("solo.wav",0.01)
        let hashes=try [original,processed,solo].map { try CanonicalJSON.sha256Hex(fileAt:$0) }
        let engine=AVAudioEngine(),service=AudioPlayerService(engine:engine)
        try service.loadFiles(originalURL:original,processedURL:processed)
        let stereo=try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate:48000,channels:2))
        try engine.enableManualRenderingMode(.offline,format:stereo,maximumFrameCount:1024)
        let buffer=try XCTUnwrap(AVAudioPCMBuffer(pcmFormat:stereo,frameCapacity:1024))
        func renderPeak() throws -> Float {
            try service.play();XCTAssertEqual(try engine.renderOffline(1024,to:buffer),.success)
            let startup=(0..<Int(buffer.frameLength)).map { abs(buffer.floatChannelData![0][$0]) }.max() ?? 0
            XCTAssertEqual(try engine.renderOffline(1024,to:buffer),.success)
            let steady=(0..<Int(buffer.frameLength)).map { abs(buffer.floatChannelData![0][$0]) }.max() ?? 0
            print("Solo monitor PCM peak: startup=\(startup), steady=\(steady)")
            service.pause();return steady
        }
        let normalPeak=try renderPeak(),position=service.lastMeter.currentFrame
        XCTAssertEqual(Double(normalPeak),0.1/sqrt(2),accuracy:0.001)
        try service.setAuditionSource(solo)
        XCTAssertEqual(service.lastMeter.currentFrame,position,accuracy:1)
        let soloPeak=try renderPeak(),soloPosition=service.lastMeter.currentFrame
        XCTAssertEqual(Double(soloPeak/normalPeak),0.1,accuracy:0.005)
        try service.setAuditionSource(nil)
        XCTAssertEqual(service.lastMeter.currentFrame,soloPosition,accuracy:1)
        XCTAssertEqual(Double(try renderPeak()/normalPeak),1,accuracy:0.005)
        XCTAssertEqual(try [original,processed,solo].map { try CanonicalJSON.sha256Hex(fileAt:$0) },hashes)
        service.stop()
    }

    func testSoloTargetOwnershipHashAndOffsetGuardsDoNotChangeRenderData() async throws {
        let (db,router)=try makeRouter();try await populate(db,router,id:"A");try await populate(db,router,id:"B")
        let player=AudioPlayerService(),queue=QueueManager(db:db,resourceManager:ResourceManager(),fsm:try StateMachineEngine())
        await queue.registerPlaybackAndQueueHandlers(on:router,player:player)
        func solo(_ project:String,_ mode:String="solo")->IPCRequestEnvelope {
            IPCRequestEnvelope(command:"playback.setAudition",projectId:project,jsonPayload:["targetId":.string("A-track"),"mode":.string(mode)])
        }
        let foreign=await router.dispatch(solo("B"));XCTAssertEqual(foreign.error?.code,"SCOPE_MISMATCH")
        let success=await router.dispatch(solo("A"));XCTAssertTrue(success.ok,success.error?.messageKey ?? "")
        let normal=await router.dispatch(solo("A","normal"));XCTAssertTrue(normal.ok)
        try await db.execute("UPDATE tracks SET document=json_set(document,'$.offsetFrames',100) WHERE id='A-track'")
        let offset=await router.dispatch(solo("A"));XCTAssertEqual(offset.error?.messageKey,"playback.offsetPreviewRequired")
        try await db.execute("UPDATE tracks SET document=json_set(document,'$.offsetFrames',0) WHERE id='A-track'")
        try await db.execute("UPDATE assets SET sha256=? WHERE id='A-asset'",params:[.text(String(repeating:"0",count:64))])
        let changed=await router.dispatch(solo("A"));XCTAssertEqual(changed.error?.messageKey,"playback.sourceChanged")
        let revisions=try await db.query("SELECT revision FROM projects WHERE id IN ('A','B')");XCTAssertTrue(revisions.allSatisfy { $0[0] == .int(0) })
    }

    func testLiveMixerHydratesCorrectIDsForDuplicateNamesWithoutResettingPresentation() async throws {
        let (db,router)=try makeRouter();try await populate(db,router,id:"A")
        try await db.execute("UPDATE tracks SET document=json_set(document,'$.name','Duplicate') WHERE id='A-track'")
        try await db.execute(#"INSERT INTO tracks VALUES('A-second','A','A-asset','A-child','{"name":"Duplicate","gainDb":0,"pan":0}')"#)
        let state=StudioUIState();try state.hydrateLiveProject(id:"A",name:"A",graphJSON:await db.projectArchive(projectID:"A").json())
        state.liveSelectedTrackID="A-second";state.currentRoute = .mixer;state.isPlaying=true
        state.setIntentGoal("vocal",value:80)
        let bridge=AudioEngineBridge(db:db);await bridge.registerHandlers(on:router)
        for (index,command,key,value) in [(0,"track.setGain","gainDb",JSONValue.integer(-18)),(1,"track.setPan","pan",.number(0.5)),(2,"track.setMute","renderMute",.bool(true))] {
            let response=await router.dispatch(IPCRequestEnvelope(command:command,projectId:"A",expectedRevision:index,idempotencyKey:command,jsonPayload:["trackId":.string("A-second"),key:value]))
            XCTAssertTrue(response.ok,response.error?.messageKey ?? "")
        }
        let inspected=await router.dispatch(IPCRequestEnvelope(command:"project.inspect",projectId:"A",jsonPayload:["projectId":.string("A")]))
        XCTAssertTrue(inspected.ok,inspected.error?.messageKey ?? "")
        try state.hydrateLiveProject(id:"A",name:"A",graphJSON:XCTUnwrap(inspected.result?["graphJson"]),resetPresentation:false)
        XCTAssertEqual(state.liveSelectedTrackID,"A-second");XCTAssertEqual(state.currentRoute,.mixer);XCTAssertTrue(state.isPlaying)
        XCTAssertEqual(state.liveIntentGoals["vocal"],80);XCTAssertTrue(state.liveIntentGoalsDirty)
        let first=try XCTUnwrap(state.liveTracks.first { $0.id=="A-track" }),second=try XCTUnwrap(state.liveTracks.first { $0.id=="A-second" })
        XCTAssertEqual(first.gainDb,0);XCTAssertEqual(first.pan,0);XCTAssertFalse(first.muted)
        XCTAssertEqual(second.gainDb,-18);XCTAssertEqual(second.pan,0.5);XCTAssertTrue(second.muted)
        XCTAssertEqual(state.trackFaderValues["A-second"],-18)
    }
}

extension AuditRegressionTests {
    func testF21UndoRedoChangesDataScopesAndKeepsImmutableVersionHistory() async throws {
        let (db,router)=try makeRouter();try await populate(db,router,id:"A");try await populate(db,router,id:"B")
        let bridge=AudioEngineBridge(db:db);await bridge.registerHandlers(on:router)
        let versionsBefore=try await db.query("SELECT id,document FROM render_versions ORDER BY id")
        let request=IPCRequestEnvelope(command:"track.setGain",projectId:"A",expectedRevision:0,idempotencyKey:"gain",jsonPayload:["trackId":.string("A-track"),"gainDb":.integer(-18)])
        let changed=await router.dispatch(request);XCTAssertTrue(changed.ok)
        let replay=await router.dispatch(request);XCTAssertTrue(replay.ok)
        let initialHistory=await db.draftHistory(projectID:"A");XCTAssertEqual(initialHistory.undo,["track.setGain"])
        let renamed=await router.dispatch(IPCRequestEnvelope(command: "project.rename", projectId: "A", expectedRevision: 1, idempotencyKey: "rename", jsonPayload: ["name": .string("Renamed")]))
        XCTAssertTrue(renamed.ok)
        _=try await db.moveDraftHistory(projectID:"A",expectedRevision:2,redo:false)
        let name=try await db.query("SELECT name FROM projects WHERE id='A'");XCTAssertEqual(name[0][0],.text("A"))
        _=try await db.moveDraftHistory(projectID:"A",expectedRevision:3,redo:false)
        let gain=try await db.query("SELECT json_extract(document,'$.gainDb') FROM tracks WHERE id='A-track'");XCTAssertEqual(gain[0][0],.int(0))
        _=try await db.moveDraftHistory(projectID:"A",expectedRevision:4,redo:true)
        let again=try await db.query("SELECT json_extract(document,'$.gainDb') FROM tracks WHERE id='A-track'");XCTAssertEqual(again[0][0],.int(-18))
        let pan=await router.dispatch(IPCRequestEnvelope(command: "track.setPan", projectId: "A", expectedRevision: 5, idempotencyKey: UUID().uuidString, jsonPayload: ["trackId": .string("A-track"), "pan": .number(0.5)]))
        XCTAssertTrue(pan.ok)
        let history=await db.draftHistory(projectID:"A");XCTAssertTrue(history.redo.isEmpty)
        let otherHistory=await db.draftHistory(projectID:"B");XCTAssertTrue(otherHistory.undo.isEmpty)
        let other=try await db.query("SELECT revision FROM projects WHERE id='B'");XCTAssertEqual(other[0][0],.int(0))
        let after=try await db.query("SELECT id,document FROM render_versions ORDER BY id");XCTAssertEqual(after,versionsBefore)
    }

    func testF21UndoRollbackCASAndNewEffectLifecycle() async throws {
        let (db,router)=try makeRouter();try await populate(db,router,id:"A")
        let bridge=AudioEngineBridge(db:db);await bridge.registerHandlers(on:router)
        let gain=await router.dispatch(IPCRequestEnvelope(command: "track.setGain", projectId: "A", expectedRevision: 0, idempotencyKey: UUID().uuidString, jsonPayload: ["trackId": .string("A-track"), "gainDb": .number(-9)]))
        XCTAssertTrue(gain.ok)
        try await db.execute("CREATE TRIGGER history_fail BEFORE UPDATE ON tracks BEGIN SELECT RAISE(ABORT,'injected history failure');END")
        do { _=try await db.moveDraftHistory(projectID:"A",expectedRevision:1,redo:false);XCTFail("Injected failure must rollback") } catch {}
        let afterFailure=await db.draftHistory(projectID:"A");XCTAssertEqual(afterFailure.undo.count,1);XCTAssertTrue(afterFailure.redo.isEmpty)
        let unchanged=try await db.query("SELECT revision FROM projects WHERE id='A'");XCTAssertEqual(unchanged[0][0],.int(1))
        try await db.execute("DROP TRIGGER history_fail")
        do { _=try await db.moveDraftHistory(projectID:"A",expectedRevision:0,redo:false);XCTFail("Stale undo must fail") } catch {}
        _=try await db.moveDraftHistory(projectID:"A",expectedRevision:1,redo:false)
        let newEffect=await router.dispatch(IPCRequestEnvelope(command: "effect.setParams", projectId: "A", expectedRevision: 2, idempotencyKey: UUID().uuidString, jsonPayload: ["effectId": .string(BackendTestFixtures.effectID("compressor", target: "A-track")), "params": try JSONValue.decode(Data(("{\"compressor.ratio\":3}").utf8))]))
        XCTAssertTrue(newEffect.ok,newEffect.error?.messageKey ?? "")
        let id=try XCTUnwrap(newEffect.result?["effectId"])
        _=try await db.moveDraftHistory(projectID:"A",expectedRevision:3,redo:false)
        let removed=try await db.query("SELECT id FROM effects WHERE id=?",params:[.text(id)]);XCTAssertTrue(removed.isEmpty)
        _=try await db.moveDraftHistory(projectID:"A",expectedRevision:4,redo:true)
        let restored=try await db.query("SELECT json_extract(document,'$.params.\"compressor.ratio\"') FROM effects WHERE id=?",params:[.text(id)]);XCTAssertEqual(restored[0][0],.int(3))
    }
}


extension AuditRegressionTests {
    func testF21UndoPreservesUnrelatedConcurrentFieldsAndRejectsChangedLocks() async throws {
        let (db,router)=try makeRouter();try await populate(db,router,id:"A")
        let bridge=AudioEngineBridge(db:db);await bridge.registerHandlers(on:router)
        let gain=await router.dispatch(IPCRequestEnvelope(command: "track.setGain", projectId: "A", expectedRevision: 0, idempotencyKey: UUID().uuidString, jsonPayload: ["trackId": .string("A-track"), "gainDb": .number(-9)]))
        XCTAssertTrue(gain.ok)
        // Another connection commits a different field. Undo merges its own delta only.
        let second=try DatabaseStore(dbURL:await db.dbURL),otherRouter=try IPCCommandRouter(db:second,backupDirectory:(await db.dbURL).deletingLastPathComponent().appendingPathComponent("backup2"))
        let otherBridge=AudioEngineBridge(db:second);await otherBridge.registerHandlers(on:otherRouter)
        let pan=await otherRouter.dispatch(IPCRequestEnvelope(command: "track.setPan", projectId: "A", expectedRevision: 1, idempotencyKey: UUID().uuidString, jsonPayload: ["trackId": .string("A-track"), "pan": .number(0.5)]))
        XCTAssertTrue(pan.ok)
        _=try await db.moveDraftHistory(projectID:"A",expectedRevision:2,redo:false)
        let values=try await db.query("SELECT json_extract(document,'$.gainDb'),json_extract(document,'$.pan') FROM tracks WHERE id='A-track'")
        XCTAssertEqual(values[0][0],.int(0));XCTAssertEqual(values[0][1],.double(0.5))
        try await db.execute("UPDATE effects SET document=json_set(document,'$.locked',json('false')) WHERE id='A-effect'")
        let effect=await router.dispatch(IPCRequestEnvelope(command: "effect.setParams", projectId: "A", expectedRevision: 3, idempotencyKey: UUID().uuidString, jsonPayload: ["effectId": .string("A-effect"), "params": try JSONValue.decode(Data(("{\"gain.db\":-9}").utf8))]))
        XCTAssertTrue(effect.ok)
        try await db.execute("UPDATE effects SET document=json_set(document,'$.locked',json('true')) WHERE id='A-effect'")
        do { _=try await db.moveDraftHistory(projectID:"A",expectedRevision:4,redo:false);XCTFail("A changed lock must win") } catch DatabaseError.invalidMutation(let key) { XCTAssertEqual(key,"history.lockChanged") }
        let revision=try await db.query("SELECT revision FROM projects WHERE id='A'");XCTAssertEqual(revision[0][0],.int(4))
        let history=await db.draftHistory(projectID:"A");XCTAssertEqual(history.undo.last,"effect.setParams")
    }
}

extension AuditRegressionTests {
    func testOpeningAnotherConnectionCannotPauseOwnedRunningRender() async throws {
        let (db,router)=try makeRouter();try await populate(db,router,id:"A")
        try await db.execute("DELETE FROM automation WHERE effect_id='A-effect'")
        let bridge=AudioEngineBridge(db:db),owner=try ProcessingExportCoordinator(db:db,bridge:bridge)
        await owner.registerHandlers(on:router)
        let queued=try await db.enqueueRender(IPCRequestEnvelope(command: "processing.start", projectId: "A", expectedRevision: 0, idempotencyKey: UUID().uuidString, jsonPayload: ["intent": try BackendTestFixtures.renderIntent(profile: "balanced")]),intentJSON:nil)
        let id=try XCTUnwrap(queued.result?["jobId"])
        let claimed=try await db.claimNextRenderJob();XCTAssertEqual(claimed?.id,id)
        _=try await db.transitionRenderJob(id,to:"running")
        let before=try await db.query("SELECT seq,document FROM job_events WHERE job_id=? ORDER BY seq",params:[.text(id)])
        let second=try DatabaseStore(dbURL:await db.dbURL)
        let stillRunning=try await second.renderJob(id,projectID:"A")
        XCTAssertEqual(stillRunning.state,"running","Opening a connection has no scheduler lease and cannot recover an owned job")
        let after=try await second.query("SELECT seq,document FROM job_events WHERE job_id=? ORDER BY seq",params:[.text(id)])
        XCTAssertEqual(after,before)
        try await owner.shutdown()
    }
}

extension AuditRegressionTests {
    func testLegacyProjectRelinkRejectedAndTokenizedAssetRelinkPreservesCASAndReplay() async throws {
        let (db,router)=try makeRouter();try await populate(db,router,id:"A");try await populate(db,router,id:"B")
        let bridge=AudioEngineBridge(db:db);await bridge.registerHandlers(on:router)
        let root=(await db.dbURL).deletingLastPathComponent(),source=root.appendingPathComponent("A-source.wav"),copy=root.appendingPathComponent("relinked.wav")
        try FileManager.default.copyItem(at:source,to:copy)
        let before=try await db.query("SELECT locator_token,sha256 FROM assets WHERE id='A-asset'")
        let missing=await router.dispatch(IPCRequestEnvelope(command: "project.relink", projectId: "A", expectedRevision: 0, idempotencyKey: UUID().uuidString, jsonPayload: ["assetId": .string("A-asset"), "path": .string(root.appendingPathComponent("missing.wav").path)]))
        XCTAssertFalse(missing.ok)
        let untouched=try await db.query("SELECT locator_token,sha256 FROM assets WHERE id='A-asset'");XCTAssertEqual(untouched,before)
        let fileToken = await router.securityStore.registerURL(copy)
        let foreign=await router.dispatch(IPCRequestEnvelope(command: "asset.relink", projectId: "A", expectedRevision: 0, idempotencyKey: UUID().uuidString, jsonPayload: ["assetId": .string("B-asset"), "fileToken": .string(fileToken)]))
        XCTAssertEqual(foreign.error?.code,"SCOPE_MISMATCH")
        let request=IPCRequestEnvelope(command: "asset.relink", projectId: "A", expectedRevision: 0, idempotencyKey: "relink", jsonPayload: ["assetId": .string("A-asset"), "fileToken": .string(fileToken)])
        let first=await router.dispatch(request),again=await router.dispatch(request)
        XCTAssertTrue(first.ok,first.error?.messageKey ?? "");XCTAssertEqual(first.result?["revision"],"1");XCTAssertEqual(again.result?["revision"],"1")
        let revisions=try await db.query("SELECT id,revision FROM projects ORDER BY id");XCTAssertEqual(revisions,[[.text("A"),.int(1)],[.text("B"),.int(0)]])
        XCTAssertEqual(try CanonicalJSON.sha256Hex(fileAt:source),try CanonicalJSON.sha256Hex(fileAt:copy))
        await bridge.stopWorker()
    }
}

extension AuditRegressionTests {
    func testUndoRoutingCannotCreateCycleAfterConcurrentGraphEdit() async throws {
        let (db,router)=try makeRouter();try await populate(db,router,id:"A")
        try await db.execute("INSERT INTO buses VALUES('n1','A',NULL,'{}'),('n2','A',NULL,'{}')")
        let bridge=AudioEngineBridge(db:db);await bridge.registerHandlers(on:router)
        let add=await router.dispatch(BackendTestFixtures.routingRequest(projectID: "A", revision: 0, source: "n1", destination: "n2", operation: "add"))
        XCTAssertTrue(add.ok)
        let remove=await router.dispatch(BackendTestFixtures.routingRequest(projectID: "A", revision: 1, source: "n1", destination: "n2", operation: "remove"))
        XCTAssertTrue(remove.ok)
        let other=try DatabaseStore(dbURL:await db.dbURL),otherRouter=try IPCCommandRouter(db:other,backupDirectory:(await db.dbURL).deletingLastPathComponent().appendingPathComponent("other-backup"))
        let otherBridge=AudioEngineBridge(db:other);await otherBridge.registerHandlers(on:otherRouter)
        let reverse=await otherRouter.dispatch(BackendTestFixtures.routingRequest(projectID: "A", revision: 2, source: "n2", destination: "n1", operation: "add"))
        XCTAssertTrue(reverse.ok)
        do { _=try await db.moveDraftHistory(projectID:"A",expectedRevision:3,redo:false);XCTFail("Undo must not close a cycle around an independently committed edge") } catch RoutingValidationError.cycle {}
        let rows=try await db.query("SELECT revision FROM projects WHERE id='A'");XCTAssertEqual(rows[0][0],.int(3))
        let edges=try await db.query("SELECT id FROM routing_edges WHERE project_id='A'");XCTAssertEqual(edges.count,1)
        let history=await db.draftHistory(projectID:"A");XCTAssertEqual(history.undo.last,"routing.edit")
    }
}

extension AuditRegressionTests {
    func testPlaybackReplyRejectsMissingAssetAfterClearingOldVersion() async throws {
        let (db, router) = try makeRouter()
        let player = AudioPlayerService()
        let queue = QueueManager(db: db, resourceManager: ResourceManager(), fsm: try StateMachineEngine())
        await queue.registerPlaybackAndQueueHandlers(on: router, player: player)
        let source = (await db.dbURL).deletingLastPathComponent().appendingPathComponent("playback-source.wav")
        try BackendTestFixtures.writeProgram(to: source, seconds: 0.1, seed: 44)
        try player.loadFiles(originalURL: source, processedURL: nil)
        XCTAssertGreaterThan(player.lastMeter.totalFrames, 0)
        try player.loadFiles(originalURL: nil, processedURL: nil)
        XCTAssertEqual(player.lastMeter.totalFrames, 0)
        let response = await router.dispatch(IPCRequestEnvelope(command: "playback.play", jsonPayload: [:]))
        XCTAssertFalse(response.ok)
        XCTAssertEqual(response.error?.code, "INVALID_ARGUMENT")
        XCTAssertFalse(player.isPlaying)
    }

    func testVersionRestoreCreatesDraftRevisionAndPreservesSourceAndHistory() async throws {
        let (db,router)=try makeRouter()
        let created=await router.dispatch(IPCRequestEnvelope(command: "project.create", projectId: "restore-A", idempotencyKey: UUID().uuidString, jsonPayload: ["name": .string("Restore A"), "type": .string("beat_vocal")]))
        XCTAssertTrue(created.ok)
        let root=(await db.dbURL).deletingLastPathComponent(),source=root.appendingPathComponent("program.wav")
        try BackendTestFixtures.writeProgram(to:source,seconds:1,seed:42)
        let sourceHash=try CanonicalJSON.sha256Hex(fileAt:source)
        let bridge=AudioEngineBridge(db:db);await bridge.registerHandlers(on:router)
        let imported=await router.dispatch(await BackendTestFixtures.importRequest(router: router, projectID: "restore-A", revision: 0, path: source.path, key: UUID().uuidString))
        let trackID=try XCTUnwrap(BackendTestFixtures.importedID(imported, field: "trackId"))
        let effect=await router.dispatch(IPCRequestEnvelope(command: "effect.setParams", projectId: "restore-A", expectedRevision: 1, idempotencyKey: UUID().uuidString, jsonPayload: ["effectId": .string(BackendTestFixtures.effectID("gain", target: trackID)), "params": try JSONValue.decode(Data(("{\"gain.db\":-6}").utf8))]))
        XCTAssertTrue(effect.ok)
        let effectID=try XCTUnwrap(effect.result?["effectId"])
        let manual=await router.dispatch(IPCRequestEnvelope(command: "effect.setMode", projectId: "restore-A", expectedRevision: 2, idempotencyKey: UUID().uuidString, jsonPayload: ["effectId": .string(effectID), "mode": .string("manual")]))
        XCTAssertTrue(manual.ok)
        let processor=try ProcessingExportCoordinator(db:db,bridge:bridge);await processor.registerHandlers(on:router)
        let accepted=await router.dispatch(IPCRequestEnvelope(command: "processing.start", projectId: "restore-A", expectedRevision: 3, idempotencyKey: "version-source-render", jsonPayload: ["intent": try BackendTestFixtures.renderIntent(profile: "natural")]))
        let rendered=try await processor.waitForJob(XCTUnwrap(accepted.result?["jobId"]),projectID:"restore-A",timeout:20)
        XCTAssertTrue(rendered.ok,rendered.error?.messageKey ?? "")
        let versionID=try XCTUnwrap(rendered.result?["versionId"]),snapshotHash=try XCTUnwrap(accepted.result?["snapshotHash"])
        let immutable=try await db.query("SELECT document FROM render_versions WHERE id=? UNION ALL SELECT document FROM qc_reports WHERE version_id=? UNION ALL SELECT document FROM snapshots WHERE hash=?",params:[.text(versionID),.text(versionID),.text(snapshotHash)])
        let changed=await router.dispatch(IPCRequestEnvelope(command: "track.setGain", projectId: "restore-A", expectedRevision: 3, idempotencyKey: UUID().uuidString, jsonPayload: ["trackId": .string(trackID), "gainDb": .number(-18)]))
        XCTAssertTrue(changed.ok)
        let changedEffect=await router.dispatch(IPCRequestEnvelope(command: "effect.setParams", projectId: "restore-A", expectedRevision: 4, idempotencyKey: UUID().uuidString, jsonPayload: ["effectId": .string(effectID), "params": try JSONValue.decode(Data(("{\"gain.db\":-12}").utf8))]))
        XCTAssertTrue(changedEffect.ok)
        let confirmationHash=try await db.versionRestoreConfirmationHash(versionID:versionID,projectID:"restore-A",expectedRevision:5)
        let token=await router.securityStore.registerConfirmation(action:"version.restore",entityID:versionID,contentHash:confirmationHash)
        let restore=IPCRequestEnvelope(command:"version.restore",projectId:"restore-A",expectedRevision:5,idempotencyKey:"restore-version",jsonPayload:["versionId":.string(versionID),"confirmationToken":.string(token)])
        let beforeRejected=try await db.projectArchive(projectID:"restore-A").json()
        let noConfirmation=await router.dispatch(IPCRequestEnvelope(command:"version.restore",projectId:"restore-A",expectedRevision:5,idempotencyKey:"restore-no-token",jsonPayload:["versionId":.string(versionID)]))
        XCTAssertFalse(noConfirmation.ok)
        let foreign=await router.dispatch(IPCRequestEnvelope(command:"version.select",projectId:"other-project",jsonPayload:["versionId":.string(versionID)]))
        XCTAssertEqual(foreign.error?.code,"SCOPE_MISMATCH")
        let foreignRestore=await router.dispatch(IPCRequestEnvelope(command:"version.restore",projectId:"other-project",expectedRevision:5,idempotencyKey:"restore-foreign",jsonPayload:["versionId":.string(versionID),"confirmationToken":.string(token)]))
        XCTAssertEqual(foreignRestore.error?.code,"SCOPE_MISMATCH")
        let staleHash=try await db.versionRestoreConfirmationHash(versionID:versionID,projectID:"restore-A",expectedRevision:4)
        let staleToken=await router.securityStore.registerConfirmation(action:"version.restore",entityID:versionID,contentHash:staleHash)
        let stale=await router.dispatch(IPCRequestEnvelope(command:"version.restore",projectId:"restore-A",expectedRevision:4,idempotencyKey:"restore-stale",jsonPayload:["versionId":.string(versionID),"confirmationToken":.string(staleToken)]))
        XCTAssertEqual(stale.error?.code,"CAS_CONFLICT")
        let sourceBytes=try Data(contentsOf:source)
        try Data("changed-source".utf8).write(to:source)
        let changedSource=await router.dispatch(restore);XCTAssertEqual(changedSource.error?.messageKey,"version.sourceChangedOrMissing")
        try sourceBytes.write(to:source)
        let savedSnapshot=try XCTUnwrap(immutable.last?.first)
        try await db.execute("UPDATE snapshots SET document=json_set(document,'$.tracks[0].gainDb',-22) WHERE hash=?",params:[.text(snapshotHash)])
        let tampered=await router.dispatch(restore);XCTAssertFalse(tampered.ok);XCTAssertTrue(tampered.error?.messageKey.contains("snapshotHashMismatch") == true)
        try await db.execute("UPDATE snapshots SET document=? WHERE hash=?",params:[savedSnapshot,.text(snapshotHash)])
        try await db.execute("CREATE TEMP TRIGGER reject_restored_effect BEFORE INSERT ON effects BEGIN SELECT RAISE(ABORT,'qa_restore_rollback'); END")
        let rejected=await router.dispatch(restore);XCTAssertFalse(rejected.ok)
        try await db.execute("DROP TRIGGER reject_restored_effect")
        let unchanged=try await db.projectArchive(projectID:"restore-A").json();XCTAssertEqual(unchanged,beforeRejected)
        let result=await router.dispatch(restore)
        XCTAssertTrue(result.ok,result.error?.messageKey ?? "")
        XCTAssertEqual(result.result?["revision"],"6")
        let rows=try await db.query("SELECT json_extract(document,'$.gainDb') FROM tracks WHERE id=?",params:[.text(trackID)])
        XCTAssertEqual(rows[0][0],.int(0))
        let effects=try await db.query("SELECT json_extract(document,'$.params.\"gain.db\"') FROM effects WHERE id=?",params:[.text(effectID)])
        XCTAssertEqual(effects[0][0],.int(-6))
        let replay=await router.dispatch(restore);XCTAssertEqual(replay.result?["revision"],"6")
        let history=await db.draftHistory(projectID:"restore-A");XCTAssertEqual(history.undo.last,"version.restore")
        let undone=try await db.moveDraftHistory(projectID:"restore-A",expectedRevision:6,redo:false);XCTAssertEqual(undone.result?["revision"],"7")
        let undoGain=try await db.query("SELECT CAST(json_extract(document,'$.gainDb') AS REAL) FROM tracks WHERE id=?",params:[.text(trackID)]);XCTAssertEqual(undoGain[0][0],.double(-18))
        let redone=try await db.moveDraftHistory(projectID:"restore-A",expectedRevision:7,redo:true);XCTAssertEqual(redone.result?["revision"],"8")
        let redoGain=try await db.query("SELECT json_extract(document,'$.gainDb') FROM tracks WHERE id=?",params:[.text(trackID)]);XCTAssertEqual(redoGain[0][0],.int(0))
        let playback=try await db.verifiedVersionArtifact(versionID:versionID,projectID:"restore-A",outputType:"master")
        let audio=try Data(contentsOf:URL(fileURLWithPath:playback.path))
        try Data("corrupt".utf8).write(to:URL(fileURLWithPath:playback.path))
        do { _=try await db.verifiedVersionArtifact(versionID:versionID,projectID:"restore-A",outputType:"master");XCTFail("Changed artifact must not play") } catch DatabaseError.integrityCheckFailed {}
        try audio.write(to:URL(fileURLWithPath:playback.path))
        let after=try await db.query("SELECT document FROM render_versions WHERE id=? UNION ALL SELECT document FROM qc_reports WHERE version_id=? UNION ALL SELECT document FROM snapshots WHERE hash=?",params:[.text(versionID),.text(versionID),.text(snapshotHash)])
        XCTAssertEqual(after,immutable);XCTAssertEqual(try CanonicalJSON.sha256Hex(fileAt:source),sourceHash)
        try await processor.shutdown()
    }
}


extension AuditRegressionTests {
    func testVersionRestoreRebuildsLinkedGraphAndKeepsLaterAssetsUndoable() async throws {
        let (db, router) = try makeRouter()
        _ = await router.dispatch(IPCRequestEnvelope(command: "project.create", projectId: "graph-A", idempotencyKey: UUID().uuidString, jsonPayload: ["name": .string("Current project name"), "type": .string("beat_vocal")]))
        let source = (await db.dbURL).deletingLastPathComponent().appendingPathComponent("graph-source.wav")
        try BackendTestFixtures.writeProgram(to: source, seconds: 0.1, seed: 43)
        let bridge = AudioEngineBridge(db: db); await bridge.registerHandlers(on: router)
        let imported = await router.dispatch(await BackendTestFixtures.importRequest(router: router, projectID: "graph-A", revision: 0, path: source.path, key: UUID().uuidString))
        let track = try XCTUnwrap(BackendTestFixtures.importedID(imported, field: "trackId")), master = "bus-master-graph-A"
        let effect = "graph-effect", group = "graph-group"
        let lane: JSONValue = .object(["id": .string("graph-lane"), "effectId": .string(effect), "targetParam": .string("gain.db"), "interpolation": .string("linear"), "bounds": .array([.integer(-24), .integer(24)]), "smoothingMs": .integer(10), "mode": .string("manual"), "points": .array([.object(["frame": .integer(0), "value": .integer(-6), "locked": .bool(true)]), .object(["frame": .integer(100), "value": .integer(-3), "locked": .bool(false)])])])
        _ = try await db.mutateProject(projectID: "graph-A", expectedRevision: 1, statements: [
            ("INSERT INTO buses VALUES(?,?,?,?)", [.text(group), .text("graph-A"), .text(master), .text("{\"name\":\"Group\",\"type\":\"group\",\"gainDb\":-2}")]),
            ("UPDATE tracks SET bus_id=?,document=json_set(document,'$.offsetFrames',120,'$.gainDb',-4,'$.pan',0.25,'$.renderMute',json('true')) WHERE id=?", [.text(group), .text(track)]),
            ("INSERT INTO effects VALUES(?,?,NULL,?,?)", [.text(effect), .text("graph-A"), .text(group), .text("{\"type\":\"gain\",\"mode\":\"manual\",\"params\":{\"gain.db\":-6},\"paramLocks\":[\"gain.db\"]}")]),
            ("INSERT INTO routing_edges VALUES('graph-send','graph-A',?)", [.text("{\"sourceId\":\"\(track)\",\"destId\":\"\(master)\",\"type\":\"send\",\"gainDb\":-10,\"prePost\":\"pre\",\"enabled\":true}")]),
            ("INSERT INTO automation VALUES('graph-lane',?,?)", [.text(effect), .text(try CanonicalJSON.serialize(lane.foundation))])])
        let snapshot = try await ProjectSnapshot.build(archive: db.projectArchive(projectID: "graph-A"), intentJSON: nil)
        let value = try JSONValue.decode(Data(snapshot.json.utf8))
        // Metadata fixture exercises graph reconstruction; the preceding test uses a real render.
        let versionID = "graph-version"
        let wrapper: JSONValue = .object(["version": .object(["id": .string(versionID), "projectId": .string("graph-A"), "snapshotHash": .string(snapshot.hash)])])
        try await db.execute("INSERT INTO snapshots VALUES(?,?,?,?)", params: [.text(snapshot.hash), .text("graph-A"), .int(2), .text(snapshot.json)])
        try await db.execute("INSERT INTO render_versions VALUES(?,?,?,NULL,?)", params: [.text(versionID), .text("graph-A"), .text(snapshot.hash), .text(try CanonicalJSON.serialize(wrapper.foundation))])
        _ = try await db.mutateProject(projectID: "graph-A", expectedRevision: 2, statements: [
            ("DELETE FROM automation WHERE effect_id=?", [.text(effect)]), ("DELETE FROM effects WHERE id=?", [.text(effect)]),
            ("DELETE FROM routing_edges WHERE project_id='graph-A'", []), ("UPDATE tracks SET bus_id=?,document=json_set(document,'$.gainDb',-20,'$.renderMute',json('false')) WHERE id=?", [.text(master), .text(track)]),
            ("DELETE FROM buses WHERE id=?", [.text(group)])])
        let later = await router.dispatch(await BackendTestFixtures.importRequest(router: router, projectID: "graph-A", revision: 3, path: source.path, key: UUID().uuidString))
        XCTAssertTrue(later.ok)
        let laterTrack = try XCTUnwrap(BackendTestFixtures.importedID(later, field: "trackId")), laterAsset = try XCTUnwrap(BackendTestFixtures.importedID(later, field: "assetId"))
        let confirmation = try await db.versionRestoreConfirmationHash(versionID: versionID, projectID: "graph-A", expectedRevision: 4)
        let token = await router.securityStore.registerConfirmation(action: "version.restore", entityID: versionID, contentHash: confirmation)
        let result = await router.dispatch(IPCRequestEnvelope(command: "version.restore", projectId: "graph-A", expectedRevision: 4, idempotencyKey: "graph-restore", jsonPayload: ["versionId": .string(versionID), "confirmationToken": .string(token)]))
        XCTAssertTrue(result.ok, result.error?.messageKey ?? "")
        let restored = try await db.projectArchive(projectID: "graph-A")
        let recipe = try ProjectSnapshot.build(archive: restored, intentJSON: nil)
        let rebuilt = try JSONValue.decode(Data(recipe.json.utf8))
        for key in ["tracks", "buses", "effects", "edges", "automation"] { XCTAssertEqual(rebuilt[key], value[key], key) }
        XCTAssertEqual(restored.tables["assets"]?.count, 2)
        XCTAssertTrue(restored.tables["assets"]?.contains(where: { $0["id"] == .text(laterAsset) }) == true)
        XCTAssertFalse(restored.tables["tracks"]?.contains(where: { $0["id"] == .text(laterTrack) }) == true)
        let undone = try await db.moveDraftHistory(projectID: "graph-A", expectedRevision: 5, redo: false)
        XCTAssertEqual(undone.result?["revision"], "6")
        let undoneGraph = try await db.projectArchive(projectID: "graph-A")
        XCTAssertTrue(undoneGraph.tables["tracks"]?.contains(where: { $0["id"] == .text(laterTrack) }) == true)
        XCTAssertTrue(undoneGraph.tables["effects"]!.isEmpty)
        _ = try await db.moveDraftHistory(projectID: "graph-A", expectedRevision: 6, redo: true)
        let redo = try await db.projectArchive(projectID: "graph-A")
        XCTAssertEqual(redo.tables["automation"]?.count, 1)
        let unmuted = await router.dispatch(IPCRequestEnvelope(command: "track.setMute", projectId: "graph-A", expectedRevision: 7, idempotencyKey: "unmute-restored", jsonPayload: ["trackId": .string(track), "renderMute": .bool(false)]))
        XCTAssertTrue(unmuted.ok, unmuted.error?.messageKey ?? "")
        let edited = try await db.projectArchive(projectID: "graph-A")
        let editableRecipe = try ProjectSnapshot.build(archive: edited, intentJSON: nil)
        let editable = try JSONValue.decode(Data(editableRecipe.json.utf8))
        XCTAssertEqual(editable["tracks"]?.array?.first?["renderMute"], .bool(false), "Unmute must update the canonical restored value too")
        let state = StudioUIState()
        try state.hydrateLiveProject(id: "graph-A", name: "graph-A", graphJSON: edited.json())
        XCTAssertEqual(state.liveTracks.first?.muted, false)
        XCTAssertEqual(state.selectedProjectName, "Current project name")
        state.liveSelectedVersionID = versionID
        state.clearLiveProject(); XCTAssertNil(state.liveSelectedVersionID)
        let fk = try await db.query("PRAGMA foreign_key_check"); XCTAssertTrue(fk.isEmpty)
        await bridge.stopWorker()
    }
}

extension AuditRegressionTests {
    func testV4PublicAutomationRejectsNativeMetadataWithoutMutation() async throws {
        let (db, router) = try makeRouter(); try await populate(db, router, id: "A")
        try await db.execute("DELETE FROM automation WHERE effect_id='A-effect'")
        try await db.execute("UPDATE effects SET document=json_set(document,'$.locked',json('false')) WHERE id='A-effect'")
        let bridge = AudioEngineBridge(db: db); await bridge.registerHandlers(on: router)
        let before = try await db.projectArchive(projectID: "A").json()
        let response = await router.dispatch(IPCRequestEnvelope(command: "automation.edit", projectId: "A", expectedRevision: 0, idempotencyKey: "v4-public-extra", jsonPayload: [
            "laneId": .string("new-lane"), "operation": .string("add"),
            "point": .object(["frame": .integer(0), "value": .integer(-6), "locked": .bool(false)]),
            "effectId": .string("A-effect"), "targetParam": .string("gain.db"), "interpolation": .string("linear"), "smoothingMs": .integer(20)
        ]))
        XCTAssertFalse(response.ok, "Public wire must keep the original automation contract")
        XCTAssertEqual(response.error?.code, "INVALID_ARGUMENT")
        let after = try await db.projectArchive(projectID: "A").json()
        XCTAssertEqual(after, before)
    }
}

extension AuditRegressionTests {
    func testV4NativeAutomationContextReplayScopeMetadataAndRollback() async throws {
        let (db, router) = try makeRouter()
        for id in ["A", "B"] {
            try await populate(db, router, id: id)
            try await db.execute("DELETE FROM automation WHERE effect_id=?", params: [.text("\(id)-effect")])
            try await db.execute("UPDATE effects SET document=json_set(document,'$.locked',json('false')) WHERE id=?", params: [.text("\(id)-effect")])
        }
        let bridge = AudioEngineBridge(db: db); await bridge.registerHandlers(on: router)
        func request(_ id: String = "native-lane", project: String = "A", revision: Int = 0, key: String = "native-create", value: JSONValue = .integer(-6)) -> IPCRequestEnvelope {
            IPCRequestEnvelope(command: "automation.edit", projectId: project, expectedRevision: revision, idempotencyKey: key, jsonPayload: ["laneId": .string(id), "operation": .string("add"), "point": .object(["frame": .integer(0), "value": value, "locked": .bool(false)])])
        }
        let context = NativeAutomationEditContext(projectID: "A", expectedRevision: 0, effectID: "A-effect", targetParam: "gain.db", interpolation: "hold", smoothingMs: 20)
        let missing = await router.dispatch(request()); XCTAssertFalse(missing.ok)
        let result = await router.dispatchAutomationFromNative(request(), context: context)
        XCTAssertTrue(result.ok, result.error?.messageKey ?? ""); XCTAssertEqual(result.result?["revision"], "1")
        let replay = await router.dispatchAutomationFromNative(request(), context: context); XCTAssertEqual(replay.result?["revision"], "1")
        let changed = NativeAutomationEditContext(projectID: "A", expectedRevision: 0, effectID: "A-effect", targetParam: "gain.db", interpolation: "linear", smoothingMs: 20)
        let conflict = await router.dispatchAutomationFromNative(request(), context: changed); XCTAssertEqual(conflict.error?.code, "IDEMPOTENCY_CONFLICT")
        let foreign = await router.dispatchAutomationFromNative(request(project: "B", key: "foreign"), context: NativeAutomationEditContext(projectID: "B", expectedRevision: 0, effectID: "B-effect", targetParam: "gain.db"))
        XCTAssertEqual(foreign.error?.code, "SCOPE_MISMATCH")
        let state = try await db.projectArchive(projectID: "A").json()
        let history = await db.draftHistory(projectID: "A")
        try await db.execute("CREATE TEMP TRIGGER v4_reject_lane BEFORE INSERT ON automation BEGIN SELECT RAISE(ABORT,'injected v4 rollback'); END")
        let failed = await router.dispatchAutomationFromNative(request("new-pan-lane", revision: 1, key: "rollback", value: .number(0.25)), context: NativeAutomationEditContext(projectID: "A", expectedRevision: 1, effectID: "A-effect", targetParam: "gain.pan"))
        XCTAssertFalse(failed.ok)
        XCTAssertTrue(failed.error?.messageKey.contains("injected v4 rollback") == true)
        try await db.execute("DROP TRIGGER v4_reject_lane")
        let unchanged = try await db.projectArchive(projectID: "A").json(); XCTAssertEqual(unchanged, state)
        let afterHistory = await db.draftHistory(projectID: "A"); XCTAssertEqual(afterHistory.undo, history.undo)
        let rows = try await db.query("SELECT document FROM automation WHERE id='native-lane'")
        guard case .text(let raw) = rows.first?.first else { return XCTFail("Lane missing") }
        let lane = try JSONValue.decode(Data(raw.utf8)); XCTAssertEqual(lane["interpolation"], .string("hold")); XCTAssertEqual(lane["smoothingMs"], .integer(20))
        _ = try await db.moveDraftHistory(projectID: "A", expectedRevision: 1, redo: false)
        let removed = try await db.query("SELECT id FROM automation WHERE id='native-lane'"); XCTAssertTrue(removed.isEmpty)
        _ = try await db.moveDraftHistory(projectID: "A", expectedRevision: 2, redo: true)
        let restored = try await db.query("SELECT document FROM automation WHERE id='native-lane'"); XCTAssertEqual(restored, rows)
        let encoded = try JSONEncoder().encode(request())
        let wire = try JSONValue.decode(encoded)
        XCTAssertEqual(Set(wire["payload"]!.object!.keys), Set(["laneId", "operation", "point"]))
        var forged = wire.object!; forged["nativeAutomationContext"] = .object([:])
        XCTAssertThrowsError(try JSONDecoder().decode(IPCRequestEnvelope.self, from: JSONEncoder().encode(JSONValue.object(forged))))
    }
}

extension AuditRegressionTests {
    func testV4AssetDuplicateCannotMutateForeignProject() async throws {
        let (db, router) = try makeRouter()
        try await populate(db, router, id: "A"); try await populate(db, router, id: "B")
        let bridge = AudioEngineBridge(db: db); await bridge.registerHandlers(on: router)
        let beforeA = try await db.projectArchive(projectID: "A").json()
        let beforeB = try await db.projectArchive(projectID: "B").json()
        let response = await router.dispatch(IPCRequestEnvelope(command: "asset.duplicate", projectId: "B", expectedRevision: 0, idempotencyKey: "v4-foreign-duplicate", jsonPayload: ["assetId": .string("A-asset")]))
        XCTAssertFalse(response.ok)
        XCTAssertEqual(response.error?.code, "SCOPE_MISMATCH")
        let afterA = try await db.projectArchive(projectID: "A").json(), afterB = try await db.projectArchive(projectID: "B").json()
        XCTAssertEqual(afterA, beforeA); XCTAssertEqual(afterB, beforeB)
    }

    func testV4RestoreBackupRejectsStaleRevisionWithoutChangingProject() async throws {
        let (db, router) = try makeRouter(); try await populate(db, router, id: "A")
        let backup = try await router.backupManager.createBackup(label: "v4-stale")
        let renamed = await router.dispatch(IPCRequestEnvelope(command: "project.rename", projectId: "A", expectedRevision: 0, idempotencyKey: UUID().uuidString, jsonPayload: ["name": .string("Newer edit")]))
        XCTAssertTrue(renamed.ok)
        let before = try await db.projectArchive(projectID: "A").json()
        let request = try await BackendTestFixtures.reviewedBackupRestore(router: router, projectID: "A", revision: 0, backupURL: backup.backupURL)
        let result = await router.dispatch(request)
        XCTAssertFalse(result.ok)
        XCTAssertEqual(result.error?.code, "CAS_CONFLICT")
        let after = try await db.projectArchive(projectID: "A").json(); XCTAssertEqual(after, before)
        XCTAssertEqual(try CanonicalJSON.sha256Hex(fileAt: backup.backupURL), backup.manifestSHA256)
    }
}

extension AuditRegressionTests {
    func testV4BackupRestoreKeepsNewerImmutableHistory() async throws {
        let (db, router) = try makeRouter(); try await populate(db, router, id: "A")
        let backup = try await router.backupManager.createBackup(label: "v4-history")
        let document = try CanonicalJSON.serialize(["projectId": "A", "generation": "after-backup"])
        let hash = CanonicalJSON.sha256Hex(data: Data(document.utf8))
        try await db.execute("INSERT INTO snapshots VALUES(?,'A',0,?)", params: [.text(hash), .text(document)])
        try await db.execute("INSERT INTO render_versions VALUES('new-version','A',?,'A-version','{}')", params: [.text(hash)])
        try await db.execute("INSERT INTO qc_reports VALUES('new-qc','new-version','{}')")
        let history = try await db.query("SELECT id,snapshot_hash,document FROM render_versions WHERE project_id='A' ORDER BY id")
        let request = try await BackendTestFixtures.reviewedBackupRestore(router: router, projectID: "A", revision: 0, backupURL: backup.backupURL)
        let restored = await router.dispatch(request)
        XCTAssertTrue(restored.ok, restored.error?.messageKey ?? "")
        let after = try await db.query("SELECT id,snapshot_hash,document FROM render_versions WHERE project_id='A' ORDER BY id")
        XCTAssertEqual(after, history, "Restoring an older draft must not erase newer immutable versions")
    }
}

extension AuditRegressionTests {
    func testV4AssetMutationsScopeCASReplayDependenciesAndRollback() async throws {
        let (db, router) = try makeRouter()
        try await populate(db, router, id: "A"); try await populate(db, router, id: "B")
        let bridge = AudioEngineBridge(db: db); await bridge.registerHandlers(on: router)
        let other = try await db.projectArchive(projectID: "B").json()
        let source = (await db.dbURL).deletingLastPathComponent().appendingPathComponent("A-source.wav")
        let sourceHash = try CanonicalJSON.sha256Hex(fileAt: source)
        let duplicate = IPCRequestEnvelope(command: "asset.duplicate", projectId: "A", expectedRevision: 0, idempotencyKey: "duplicate-owned", jsonPayload: ["assetId": .string("A-asset")])
        let duplicated = await router.dispatch(duplicate)
        XCTAssertTrue(duplicated.ok, duplicated.error?.messageKey ?? ""); XCTAssertEqual(duplicated.result?["revision"], "1")
        let replay = await router.dispatch(duplicate); XCTAssertEqual(replay.result, duplicated.result)
        let stale = await router.dispatch(IPCRequestEnvelope(command: "asset.duplicate", projectId: "A", expectedRevision: 0, idempotencyKey: "stale-duplicate", jsonPayload: ["assetId": .string("A-asset")]))
        XCTAssertEqual(stale.error?.code, "CAS_CONFLICT")
        try await db.execute("INSERT INTO routing_edges VALUES('remove-edge','A','{\"src\":\"A-track\",\"dst\":\"A-root\"}')")
        let before = try await db.projectArchive(projectID: "A")
        let hash = try await db.assetRemovalConfirmationHash(projectID: "A", trackID: "A-track", expectedRevision: 1)
        let token = await router.securityStore.registerConfirmation(action: "asset.remove", entityID: "A-track", contentHash: hash)
        let remove = IPCRequestEnvelope(command: "asset.remove", projectId: "A", expectedRevision: 1, idempotencyKey: "remove-owned", jsonPayload: ["trackId": .string("A-track"), "confirmationToken": .string(token)])
        let foreign = await router.dispatch(IPCRequestEnvelope(command: "asset.remove", projectId: "B", expectedRevision: 0, idempotencyKey: "foreign-remove", jsonPayload: ["trackId": .string("A-track"), "confirmationToken": .string(token)]))
        XCTAssertEqual(foreign.error?.code, "SCOPE_MISMATCH")
        try await db.execute("CREATE TEMP TRIGGER v4_reject_remove BEFORE DELETE ON tracks BEGIN SELECT RAISE(ABORT,'injected remove rollback'); END")
        let failed = await router.dispatch(remove); XCTAssertFalse(failed.ok)
        XCTAssertTrue(failed.error?.messageKey.contains("injected remove rollback") == true)
        try await db.execute("DROP TRIGGER v4_reject_remove")
        let unchanged = try await db.projectArchive(projectID: "A"); XCTAssertEqual(unchanged.tables, before.tables)
        let removed = await router.dispatch(remove)
        XCTAssertTrue(removed.ok, removed.error?.messageKey ?? ""); XCTAssertEqual(removed.result?["revision"], "2")
        let removedReplay = await router.dispatch(remove); XCTAssertEqual(removedReplay.result, removed.result)
        let after = try await db.projectArchive(projectID: "A")
        for table in ["tracks", "effects", "automation", "plugin_effect_pins", "routing_edges"] { XCTAssertTrue(after.tables[table]!.isEmpty, table) }
        for table in ["assets", "snapshots", "render_versions", "qc_reports", "exports", "plugin_snapshot_pins", "plugin_saved_pins", "artifacts"] { XCTAssertEqual(after.tables[table], before.tables[table], table) }
        let afterOther = try await db.projectArchive(projectID: "B").json(); XCTAssertEqual(afterOther, other)
        XCTAssertEqual(try CanonicalJSON.sha256Hex(fileAt: source), sourceHash)
        let fk = try await db.query("PRAGMA foreign_key_check"); XCTAssertTrue(fk.isEmpty)
        let legacy = await router.dispatch(IPCRequestEnvelope(command: "asset.duplicate", projectId: "A", expectedRevision: 2, payload: ["assetId": "A-asset"]))
        XCTAssertEqual(legacy.error?.code, "INVALID_ARGUMENT", "Legacy requests cannot bypass required idempotency")
    }

    func testV4BackupReplayRollbackConflictAndManagedPath() async throws {
        let (db, router) = try makeRouter()
        try await populate(db, router, id: "A"); try await populate(db, router, id: "B")
        let backup = try await router.backupManager.createBackup(label: "atomic")
        let second = try await router.backupManager.createBackup(label: "atomic")
        XCTAssertNotEqual(backup.backupURL, second.backupURL)
        let renamed = await router.dispatch(IPCRequestEnvelope(command: "project.rename", projectId: "A", expectedRevision: 0, idempotencyKey: UUID().uuidString, jsonPayload: ["name": .string("Edited after backup")]))
        XCTAssertTrue(renamed.ok)
        let before = try await db.projectArchive(projectID: "A").json()
        let other = try await db.projectArchive(projectID: "B").json()
        let historyBefore = await db.draftHistory(projectID: "A")
        let request = try await BackendTestFixtures.reviewedBackupRestore(router: router, projectID: "A", revision: 1, backupURL: backup.backupURL)
        try await db.execute("CREATE TEMP TRIGGER v4_reject_restore BEFORE INSERT ON tracks BEGIN SELECT RAISE(ABORT,'injected backup rollback'); END")
        let failed = await router.dispatch(request); XCTAssertFalse(failed.ok)
        XCTAssertTrue(failed.error?.messageKey.contains("injected backup rollback") == true)
        try await db.execute("DROP TRIGGER v4_reject_restore")
        let unchanged = try await db.projectArchive(projectID: "A").json(); XCTAssertEqual(unchanged, before)
        let historyUnchanged = await db.draftHistory(projectID: "A"); XCTAssertEqual(historyUnchanged.undo, historyBefore.undo)
        let restored = await router.dispatch(request)
        XCTAssertTrue(restored.ok, restored.error?.messageKey ?? ""); XCTAssertEqual(restored.result?["revision"], "2")
        let replay = await router.dispatch(request); XCTAssertEqual(replay.result, restored.result)
        let name = try await db.query("SELECT name,revision FROM projects WHERE id='A'"); XCTAssertEqual(name, [[.text("A"), .int(2)]])
        let historyAfter = await db.draftHistory(projectID: "A"); XCTAssertTrue(historyAfter.undo.isEmpty); XCTAssertTrue(historyAfter.redo.isEmpty)
        let afterOther = try await db.projectArchive(projectID: "B").json(); XCTAssertEqual(afterOther, other)
        // A same-ID immutable historical conflict rejects the entire restore.
        try await db.execute("UPDATE snapshots SET document='{}' WHERE project_id='A'")
        let conflictBefore = try await db.projectArchive(projectID: "A").json()
        let conflictRequest = try await BackendTestFixtures.reviewedBackupRestore(router: router, projectID: "A", revision: 2, backupURL: backup.backupURL)
        let conflict = await router.dispatch(conflictRequest); XCTAssertFalse(conflict.ok)
        XCTAssertTrue(conflict.error?.messageKey.contains("immutableConflict:snapshots") == true)
        let conflictAfter = try await db.projectArchive(projectID: "A").json(); XCTAssertEqual(conflictAfter, conflictBefore)
        XCTAssertEqual(try CanonicalJSON.sha256Hex(fileAt: backup.backupURL), backup.manifestSHA256)
        for id in ["../foreign.sqlite", "/tmp/foreign.sqlite", "foreign\\backup.sqlite"] {
            do { _ = try await router.backupManager.resolveBackup(id: id); XCTFail("Unsafe backup ID accepted") } catch {}
        }
        let outside = (await db.dbURL).deletingLastPathComponent().appendingPathComponent("outside.sqlite")
        try Data("foreign".utf8).write(to: outside)
        let escaped = backup.backupURL.deletingLastPathComponent().appendingPathComponent("escape.sqlite")
        try FileManager.default.createSymbolicLink(at: escaped, withDestinationURL: outside)
        do { _ = try await router.backupManager.resolveBackup(id: "escape.sqlite"); XCTFail("Symlink escaped backup root") } catch {}
    }
}

extension AuditRegressionTests {
    func testV4PluginSettingsHonorCanonicalBooleanCASAndReplay() async throws {
        let (db, router) = try makeRouter()
        let bridge = AudioEngineBridge(db: db)
        let plugins = PluginCoordinator(db: db, bridge: bridge)
        await plugins.registerHandlers(on: router)
        let first = IPCRequestEnvelope(command: "plugin.setDiscoveryConsent", idempotencyKey: "allow-plugin-discovery", jsonPayload: ["allowed": .bool(true), "expectedRevision": .integer(0)])
        let allowed = await router.dispatch(first); XCTAssertTrue(allowed.ok, allowed.error?.messageKey ?? "")
        let replay = await router.dispatch(first); XCTAssertEqual(replay.result, allowed.result)
        let persisted = try await db.query("SELECT revision,json_extract(document,'$.discoveryConsent') FROM plugin_settings WHERE key='global'")
        XCTAssertEqual(persisted, [[.int(1), .int(1)]])
        let stale = await router.dispatch(IPCRequestEnvelope(command: "plugin.setAutoEnabled", idempotencyKey: "stale-auto", jsonPayload: ["enabled": .bool(true), "expectedRevision": .integer(0)]))
        XCTAssertEqual(stale.error?.code, "CAS_CONFLICT")
        let enabled = await router.dispatch(IPCRequestEnvelope(command: "plugin.setAutoEnabled", idempotencyKey: "enable-auto", jsonPayload: ["enabled": .bool(true), "expectedRevision": .integer(1)]))
        XCTAssertTrue(enabled.ok, enabled.error?.messageKey ?? "")
        let settings = try await db.query("SELECT revision,json_extract(document,'$.enabled') FROM plugin_settings WHERE key='global'")
        XCTAssertEqual(settings, [[.int(2), .int(1)]])
    }
}

extension AuditRegressionTests {
    func testV4PlaybackUsesCanonicalSideAndDecibelMonitorGain() async throws {
        let (db, router) = try makeRouter()
        let engine = AVAudioEngine(); let player = AudioPlayerService(engine: engine)
        let queue = QueueManager(db: db, resourceManager: ResourceManager(), fsm: try StateMachineEngine())
        await queue.registerPlaybackAndQueueHandlers(on: router, player: player)
        let selected = await router.dispatch(IPCRequestEnvelope(command: "playback.selectAB", jsonPayload: ["side": .string("A")]))
        XCTAssertTrue(selected.ok); XCTAssertEqual(selected.result?["stream"], "A")
        let gain = await router.dispatch(IPCRequestEnvelope(command: "playback.setMonitorGain", jsonPayload: ["gainDb": .number(-6.020599913279624)]))
        XCTAssertTrue(gain.ok); XCTAssertEqual(engine.mainMixerNode.outputVolume, 0.5, accuracy: 0.00001)
        let muted = await router.dispatch(IPCRequestEnvelope(command: "playback.setMonitorGain", jsonPayload: ["gainDb": .integer(-120)]))
        XCTAssertTrue(muted.ok); XCTAssertLessThan(engine.mainMixerNode.outputVolume, 0.00001)
        let invalid = await router.dispatch(IPCRequestEnvelope(command: "playback.selectAB", jsonPayload: ["side": .string("wrong")]))
        XCTAssertFalse(invalid.ok)
    }
}

extension AuditRegressionTests {
    func testV4TokenBatchImportCommitsOnceAndReportsEveryFile() async throws {
        let (db, router) = try makeRouter()
        let bridge = AudioEngineBridge(db: db); await bridge.registerHandlers(on: router)
        let created = await router.dispatch(IPCRequestEnvelope(command: "project.create", projectId: "batch-import", idempotencyKey: UUID().uuidString, jsonPayload: ["name": .string("Batch import"), "type": .string("beat_vocal")]))
        XCTAssertTrue(created.ok)
        let root = (await db.dbURL).deletingLastPathComponent()
        let one = root.appendingPathComponent("one.wav"), two = root.appendingPathComponent("two.wav"), bad = root.appendingPathComponent("bad.wav")
        try BackendTestFixtures.writeProgram(to: one, seconds: 0.1, seed: 1)
        try BackendTestFixtures.writeProgram(to: two, seconds: 0.1, seed: 2)
        try Data("invalid audio".utf8).write(to: bad)
        let hashes = try [one, two, bad].map { try CanonicalJSON.sha256Hex(fileAt: $0) }
        var tokens: [String] = []
        for url in [one, bad, two] { tokens.append(await router.securityStore.registerURL(url)) }
        let request = IPCRequestEnvelope(command: "asset.import", projectId: "batch-import", expectedRevision: 0, idempotencyKey: "token-batch", jsonPayload: ["fileTokens": .array(tokens.map(JSONValue.string)), "policy": .string("same_song"), "duplicatePolicy": .string("skip")])
        let imported = await router.dispatch(request)
        XCTAssertTrue(imported.ok, imported.error?.messageKey ?? "")
        XCTAssertEqual(imported.result?["revision"], "1")
        XCTAssertEqual(imported.result?["importedCount"], "2"); XCTAssertEqual(imported.result?["errorCount"], "1")
        if let raw = imported.result?["filesJson"] {
            let reports = try JSONValue.decode(Data(raw.utf8)).array!
            XCTAssertEqual(reports.compactMap { $0["status"]?.string }, ["imported", "failed", "imported"])
        } else { XCTFail("Per-file outcomes missing") }
        let replay = await router.dispatch(request); XCTAssertEqual(replay.result, imported.result)
        let tracks = try await db.query("SELECT count(*) FROM tracks WHERE project_id='batch-import'"); XCTAssertEqual(tracks, [[.int(2)]])
        XCTAssertEqual(try [one, two, bad].map { try CanonicalJSON.sha256Hex(fileAt: $0) }, hashes)
        await bridge.stopWorker()
    }
}

extension AuditRegressionTests {
    func testV4BatchImportCASDuplicatesAndSQLRollback() async throws {
        let (db, router) = try makeRouter()
        let bridge = AudioEngineBridge(db: db); await bridge.registerHandlers(on: router)
        _ = await router.dispatch(IPCRequestEnvelope(command: "project.create", projectId: "batch-cas", idempotencyKey: UUID().uuidString, jsonPayload: ["name": .string("Batch CAS"), "type": .string("beat_vocal")]))
        let root = (await db.dbURL).deletingLastPathComponent()
        var tokens: [String] = []
        for (index, name) in ["one", "two"].enumerated() {
            let url = root.appendingPathComponent("\(name).wav")
            try BackendTestFixtures.writeProgram(to: url, seconds: 0.1, seed: UInt64(index + 1))
            tokens.append(await router.securityStore.registerURL(url))
        }
        func request(_ key: String, revision: Int, policy: String = "copy") -> IPCRequestEnvelope {
            IPCRequestEnvelope(command: "asset.import", projectId: "batch-cas", expectedRevision: revision, idempotencyKey: key,
                jsonPayload: ["fileTokens": .array(tokens.map(JSONValue.string)), "duplicatePolicy": .string(policy)])
        }
        let before = try await db.projectArchive(projectID: "batch-cas").json()
        try await db.execute("CREATE TEMP TRIGGER v4_reject_second_import BEFORE INSERT ON tracks WHEN json_extract(NEW.document,'$.name')='two' BEGIN SELECT RAISE(ABORT,'injected batch rollback'); END")
        let failed = await router.dispatch(request("atomic-batch", revision: 0)); XCTAssertFalse(failed.ok)
        XCTAssertTrue(failed.error?.messageKey.contains("injected batch rollback") == true)
        try await db.execute("DROP TRIGGER v4_reject_second_import")
        let unchanged = try await db.projectArchive(projectID: "batch-cas").json(); XCTAssertEqual(unchanged, before)
        let succeeded = await router.dispatch(request("atomic-batch", revision: 0))
        XCTAssertTrue(succeeded.ok, succeeded.error?.messageKey ?? ""); XCTAssertEqual(succeeded.result?["revision"], "1")
        let skipped = await router.dispatch(request("skip-batch", revision: 1, policy: "skip"))
        XCTAssertTrue(skipped.ok); XCTAssertEqual(skipped.result?["revision"], "1"); XCTAssertEqual(skipped.result?["importedCount"], "0")
        let stale = await router.dispatch(request("stale-batch", revision: 0)); XCTAssertEqual(stale.error?.code, "CAS_CONFLICT")
        let beforeConcurrent = try await db.query("SELECT count(*) FROM tracks WHERE project_id='batch-cas'")
        let requestOne = request("race-1", revision: 1), requestTwo = request("race-2", revision: 1)
        async let first = router.dispatch(requestOne)
        async let second = router.dispatch(requestTwo)
        let pair = await (first, second)
        XCTAssertNotEqual(pair.0.ok, pair.1.ok)
        XCTAssertEqual([pair.0, pair.1].first(where: { !$0.ok })?.error?.code, "CAS_CONFLICT")
        let afterConcurrent = try await db.query("SELECT count(*) FROM tracks WHERE project_id='batch-cas'")
        XCTAssertEqual(beforeConcurrent, [[.int(2)]]); XCTAssertEqual(afterConcurrent, [[.int(4)]])
        let fk = try await db.query("PRAGMA foreign_key_check"); XCTAssertTrue(fk.isEmpty)
        await bridge.stopWorker()
    }

    func testV4LivePlaybackActionsAndPluginBatchKeepPersistedProjection() throws {
        let state = StudioUIState()
        var calls: [(String, [String: String])] = []
        state.liveCommandHandler = { command, payload in calls.append((command, payload)) }
        state.togglePlayback(); XCTAssertFalse(state.isPlaying); XCTAssertEqual(calls.last?.0, "playback.play")
        state.isPlaying = true; state.togglePlayback(); XCTAssertTrue(state.isPlaying); XCTAssertEqual(calls.last?.0, "playback.pause")
        state.livePlaybackTotalFrames = 96000
        state.seekPlayback(to: 0.25); XCTAssertEqual(calls.last?.1, ["frame": "24000"])
        state.seekPlayback(to: 4); XCTAssertEqual(calls.last?.1, ["frame": "96000"])
        let count = calls.count; state.seekPlayback(to: .nan); XCTAssertEqual(calls.count, count)
        let rows = state.pluginItems
        state.startMockBatchScan(scope: "unscanned"); state.pauseMockBatchScan(); state.resumeMockBatchScan(); state.cancelMockBatchScan()
        XCTAssertEqual(state.pluginItems, rows)
        XCTAssertEqual(calls.suffix(4).map(\.0), ["plugin.ui.batchStart", "plugin.ui.batchPause", "plugin.ui.batchResume", "plugin.ui.batchCancel"])
        state.clearLiveProject(); XCTAssertEqual(state.livePlaybackTotalFrames, 0)
    }
}

extension AuditRegressionTests {
    func testV4CoordinatorShutdownKeepsInteractiveWorkerSessionAlive() async throws {
        let (db, router) = try makeRouter()
        let interactive = AudioEngineBridge(db: db)
        let coordinator = try ProcessingExportCoordinator(db: db, bridge: interactive)
        await coordinator.registerHandlers(on: router)
        let before = try JSONValue.decode(await interactive.callWorkerData(jsonData: Data(#"{"op":"hello"}"#.utf8)))
        try await coordinator.shutdown()
        let after = try JSONValue.decode(await interactive.callWorkerData(jsonData: Data(#"{"op":"hello"}"#.utf8)))
        XCTAssertEqual(after["seq"]?.integer, (before["seq"]?.integer ?? 0) + 1, "Stopping the render scheduler must not kill/restart the interactive worker")
        await interactive.stopWorker()
    }
}

extension AuditRegressionTests {
    func testV4LiveQueueUsesJobIDsStatesAndFullPendingOrder() throws {
        let state = StudioUIState()
        let pendingA = QueueJobItem(id: "real-a", title: "A", subtitle: "queued", actionTitle: "Remove", reorderDisabled: false, kind: .audio, runtimeState: "queued", projectID: "project-a")
        let pendingB = QueueJobItem(id: "real-b", title: "B", subtitle: "queued", actionTitle: "Remove", reorderDisabled: false, kind: .audio, runtimeState: "queued", projectID: "project-b")
        let running = QueueJobItem(id: "real-running", title: "C", subtitle: "running", actionTitle: "Pause", reorderDisabled: true, kind: .audio, runtimeState: "running", projectID: "project-c")
        let complete = QueueJobItem(id: "real-complete", title: "D", subtitle: "completed", actionTitle: "Open", reorderDisabled: true, kind: .audio, runtimeState: "completed", projectID: "project-d", versionID: "version-d")
        state.queueJobs = [pendingA, running, pendingB, complete]
        var calls: [(String, [String: String])] = []
        state.liveCommandHandler = { command, payload in calls.append((command, payload)) }
        state.reorderQueueJob("real-b", by: -1)
        XCTAssertEqual(calls.last?.0, "queue.reorder")
        let raw = try XCTUnwrap(calls.last?.1["orderedJobIds"])
        XCTAssertEqual(try JSONDecoder().decode([String].self, from: Data(raw.utf8)), ["real-b", "real-a"])
        XCTAssertEqual(state.queueJobs.map(\.id), ["real-a", "real-running", "real-b", "real-complete"], "UI order changes only after persisted response")
        state.performQueueJobAction(pendingA); XCTAssertEqual(calls.last?.0, "queue.remove"); XCTAssertEqual(calls.last?.1, ["jobId": "real-a"])
        state.performQueueJobAction(running); XCTAssertEqual(calls.last?.0, "processing.pause"); XCTAssertEqual(calls.last?.1, ["jobId": "real-running"])
        state.performQueueJobAction(complete); XCTAssertEqual(calls.last?.0, "queue.openResult"); XCTAssertEqual(calls.last?.1, ["jobId": "real-complete", "projectId": "project-d", "versionId": "version-d"])
    }
}

extension AuditRegressionTests {
    func testV4PluginLogExportRequiresPickerAndNeverOverwritesLinkedSource() async throws {
        let (db, router) = try makeRouter(); try await populate(db, router, id: "A")
        let plugins = PluginCoordinator(db: db, bridge: AudioEngineBridge(db: db)); await plugins.registerHandlers(on: router)
        let root = (await db.dbURL).deletingLastPathComponent(), source = root.appendingPathComponent("A-source.wav")
        let sourceHash = try CanonicalJSON.sha256Hex(fileAt: source)
        let unsafe = await router.dispatch(IPCRequestEnvelope(command: "plugin.exportLog", idempotencyKey: "unsafe-log-path", jsonPayload: ["path": .string(source.path)]))
        XCTAssertFalse(unsafe.ok); XCTAssertEqual(try CanonicalJSON.sha256Hex(fileAt: source), sourceHash)
        let log = root.appendingPathComponent("artifacts/logs/qa.log")
        try FileManager.default.createDirectory(at: log.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("/Users/QA/private.wav\nlaunchToken=example-secret\nAuthorization: Bearer credential-secret\nMeasured log\n".utf8).write(to: log)
        let hash = try CanonicalJSON.sha256Hex(fileAt: log)
        try await db.execute("INSERT INTO artifacts VALUES('qa-log',?,'logs/qa.log','log',100,'ready')", params: [.text(hash)])
        try await db.execute("INSERT INTO plugin_evidence VALUES('qa-diagnostic','installation',?,?, 'qa','pass','qa-log','{}')", params: [.text(String(repeating: "a", count: 64)), .text(String(repeating: "b", count: 64))])
        let inspected = await router.dispatch(IPCRequestEnvelope(command: "plugin.log", jsonPayload: ["installationId": .string("installation"), "diagnosticId": .null]))
        XCTAssertTrue(inspected.ok, inspected.error?.messageKey ?? ""); XCTAssertEqual(inspected.result?["diagnosticId"], "qa-diagnostic")
        XCTAssertFalse(inspected.result?["summary"]?.contains("example-secret") ?? true)
        let foreign = await router.dispatch(IPCRequestEnvelope(command: "plugin.log", jsonPayload: ["installationId": .string("other-installation"), "diagnosticId": .string("qa-diagnostic")]))
        XCTAssertFalse(foreign.ok)
        let destination = root.appendingPathComponent("exported.log")
        let token = await router.securityStore.registerExportDestination(destination)
        let request = IPCRequestEnvelope(command: "plugin.exportLog", idempotencyKey: "safe-plugin-log", jsonPayload: ["diagnosticId": .string("qa-diagnostic"), "destinationToken": .string(token)])
        let exported = await router.dispatch(request)
        XCTAssertTrue(exported.ok, exported.error?.messageKey ?? "")
        XCTAssertTrue(FileManager.default.fileExists(atPath: destination.path))
        if FileManager.default.fileExists(atPath: destination.path) {
            let text = try String(contentsOf: destination, encoding: .utf8)
            XCTAssertFalse(text.contains("/Users/QA")); XCTAssertFalse(text.contains("example-secret")); XCTAssertFalse(text.contains("credential-secret"))
            XCTAssertTrue(text.contains("Measured log"))
        }
        let replay = await router.dispatch(request); XCTAssertEqual(replay.result, exported.result)
        let collisionToken = await router.securityStore.registerExportDestination(source)
        let collision = await router.dispatch(IPCRequestEnvelope(command: "plugin.exportLog", idempotencyKey: "protect-source-log", jsonPayload: ["diagnosticId": .string("qa-diagnostic"), "destinationToken": .string(collisionToken)]))
        XCTAssertFalse(collision.ok)
        XCTAssertEqual(try CanonicalJSON.sha256Hex(fileAt: source), sourceHash)
        XCTAssertEqual(try CanonicalJSON.sha256Hex(fileAt: log), hash)
        let exports = root.appendingPathComponent("artifacts/logs/exports")
        let beforeFiles = try FileManager.default.contentsOfDirectory(atPath: exports.path).sorted()
        let failedURL = root.appendingPathComponent("rollback.log")
        let failedToken = await router.securityStore.registerExportDestination(failedURL)
        let rollbackRequest = IPCRequestEnvelope(command: "plugin.exportLog", idempotencyKey: "log-rollback", jsonPayload: ["diagnosticId": .string("qa-diagnostic"), "destinationToken": .string(failedToken)])
        try await db.execute("CREATE TEMP TRIGGER v4_reject_log BEFORE INSERT ON artifacts BEGIN SELECT RAISE(ABORT,'injected log rollback'); END")
        let failed = await router.dispatch(rollbackRequest); XCTAssertFalse(failed.ok)
        XCTAssertTrue(failed.error?.messageKey.contains("injected log rollback") == true)
        try await db.execute("DROP TRIGGER v4_reject_log")
        XCTAssertFalse(FileManager.default.fileExists(atPath: failedURL.path))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: exports.path).sorted(), beforeFiles)
        let retried = await router.dispatch(rollbackRequest); XCTAssertTrue(retried.ok, retried.error?.messageKey ?? "")
    }
}

extension AuditRegressionTests {
    func testV4SettingsTypedValuesWhitelistAndRevisionPreserveOtherState() async throws {
        let (db, router) = try makeRouter()
        try await db.execute("INSERT INTO settings VALUES('license.accepted','{\"accepted\":true}')")
        let updated = await router.dispatch(IPCRequestEnvelope(command: "settings.update", expectedRevision: 0, idempotencyKey: "typed-setting", jsonPayload: ["path": .string("performance.acceleration"), "value": .bool(false)]))
        XCTAssertTrue(updated.ok, updated.error?.messageKey ?? "")
        if let raw = updated.result?["settingsJson"] {
            let document = try JSONValue.decode(Data(raw.utf8)); XCTAssertEqual(document["performance"]?["acceleration"], .bool(false))
        } else { XCTFail("Canonical typed settings projection missing") }
        let before = try await db.query("SELECT key,document FROM settings ORDER BY key")
        let bad = await router.dispatch(IPCRequestEnvelope(command: "settings.update", expectedRevision: 1, idempotencyKey: "invalid-setting-path", jsonPayload: ["path": .string("license.accepted"), "value": .bool(false)]))
        XCTAssertFalse(bad.ok)
        let outOfRange = await router.dispatch(IPCRequestEnvelope(command: "settings.update", expectedRevision: 1, idempotencyKey: "invalid-setting-range", jsonPayload: ["path": .string("performance.budgetGB"), "value": .integer(50)]))
        XCTAssertFalse(outOfRange.ok)
        let after = try await db.query("SELECT key,document FROM settings ORDER BY key"); XCTAssertEqual(after, before)
    }

    func testV4SettingsResetRejectsUnreviewedTokenAndPreservesOperationalRows() async throws {
        let (db, router) = try makeRouter(); try await populate(db, router, id: "A")
        try await db.executeBatch([
            ("INSERT INTO settings VALUES('license.accepted','{\"accepted\":true}')", []),
            ("INSERT INTO settings VALUES('queue.control','{\"paused\":true}')", []),
            ("INSERT INTO settings VALUES('project.lastOpened','{\"projectId\":\"A\"}')", [])])
        let before = try await db.query("SELECT key,document FROM settings ORDER BY key")
        let graph = try await db.projectArchive(projectID: "A").json()
        let response = await router.dispatch(IPCRequestEnvelope(command: "settings.reset", expectedRevision: 0, idempotencyKey: "unreviewed-reset", jsonPayload: ["confirmationToken": .string("unreviewed")]))
        XCTAssertFalse(response.ok)
        let after = try await db.query("SELECT key,document FROM settings ORDER BY key"); XCTAssertEqual(after, before)
        let afterGraph = try await db.projectArchive(projectID: "A").json(); XCTAssertEqual(afterGraph, graph)
    }
}

extension AuditRegressionTests {
    func testV4SettingsReplayRollbackResetAndNewProjectDefaultsStayLinked() async throws {
        let (db, router) = try makeRouter(); try await populate(db, router, id: "A")
        try await db.executeBatch([
            ("INSERT INTO settings VALUES('license.accepted','{\"accepted\":true}')", []),
            ("INSERT INTO settings VALUES('queue.control','{\"paused\":true}')", []),
            ("INSERT INTO settings VALUES('project.lastOpened','{\"projectId\":\"A\"}')", []),
            ("INSERT INTO settings VALUES('storage.projectToken','{\"key\":\"storage.projectToken\",\"value\":\"loc-existing-projects\"}')", [])])
        let oldProject = try await db.projectArchive(projectID: "A").json()
        let current = try await db.applicationSettings()
        XCTAssertEqual(current.document["storage"]?["projectToken"], .string("loc-existing-projects"))
        let before = try await db.query("SELECT key,document FROM settings ORDER BY key")
        let readAgain = try await db.applicationSettings(); XCTAssertEqual(readAgain.document, current.document)
        let afterRead = try await db.query("SELECT key,document FROM settings ORDER BY key"); XCTAssertEqual(afterRead, before, "Reading compatible legacy values is non-destructive")
        let update = IPCRequestEnvelope(command: "settings.update", expectedRevision: 0, idempotencyKey: "settings-locale", jsonPayload: ["path": .string("locale"), "value": .string("en")])
        let changed = await router.dispatch(update); XCTAssertTrue(changed.ok, changed.error?.messageKey ?? "")
        let replay = await router.dispatch(update); XCTAssertEqual(replay.result, changed.result)
        let stale = await router.dispatch(IPCRequestEnvelope(command: "settings.update", expectedRevision: 0, idempotencyKey: "settings-stale", jsonPayload: ["path": .string("autoSave"), "value": .bool(false)]))
        XCTAssertEqual(stale.error?.code, "CAS_CONFLICT")
        let stored = try await db.applicationSettings(); XCTAssertEqual(stored.revision, 1)
        let rawState = try await db.query("SELECT key,document FROM settings ORDER BY key")
        try await db.execute("CREATE TEMP TRIGGER v4_reject_setting BEFORE INSERT ON settings WHEN NEW.key='application.settings' BEGIN SELECT RAISE(ABORT,'injected settings rollback'); END")
        let failureRequest = IPCRequestEnvelope(command: "settings.update", expectedRevision: 1, idempotencyKey: "settings-rollback", jsonPayload: ["path": .string("defaults.mode"), "value": .string("fast")])
        let failed = await router.dispatch(failureRequest); XCTAssertFalse(failed.ok)
        XCTAssertTrue(failed.error?.messageKey.contains("injected settings rollback") == true)
        try await db.execute("DROP TRIGGER v4_reject_setting")
        let unchanged = try await db.query("SELECT key,document FROM settings ORDER BY key"); XCTAssertEqual(unchanged, rawState)
        let retried = await router.dispatch(failureRequest); XCTAssertTrue(retried.ok)
        let rate = await router.dispatch(IPCRequestEnvelope(command: "settings.update", expectedRevision: 2, idempotencyKey: "settings-rate", jsonPayload: ["path": .string("audio.defaultRate"), "value": .integer(96000)]))
        XCTAssertTrue(rate.ok)
        let created = await router.dispatch(IPCRequestEnvelope(command: "project.create", projectId: "new-settings-project", idempotencyKey: "settings-project", jsonPayload: ["name": .string("Uses saved defaults"), "type": .string("beat_vocal")]))
        XCTAssertTrue(created.ok, created.error?.messageKey ?? "")
        let newProject = try await db.projectArchive(projectID: "new-settings-project")
        XCTAssertEqual(newProject.tables["projects"]?.first?["sample_rate"], .int(96000))
        guard case .text(let raw) = newProject.tables["projects"]?.first?["document"] else { return XCTFail("Project defaults missing") }
        let newDocument = try JSONValue.decode(Data(raw.utf8))
        XCTAssertEqual(newDocument["intent"]?["mode"], .string("fast")); XCTAssertEqual(newDocument["intent"]?["permissions"], .array([]))
        let afterOld = try await db.projectArchive(projectID: "A").json(); XCTAssertEqual(afterOld, oldProject)
        let migration = await router.dispatch(IPCRequestEnvelope(command: "settings.update", expectedRevision: 3, idempotencyKey: "settings-forged-location", jsonPayload: ["path": .string("storage.projectToken"), "value": .string("unreviewed-location")]))
        XCTAssertFalse(migration.ok)
        let hash = try await db.settingsResetConfirmationHash(expectedRevision: 3)
        let token = await router.securityStore.registerConfirmation(action: "settings.reset", entityID: "application.settings", contentHash: hash)
        let resetRequest = IPCRequestEnvelope(command: "settings.reset", expectedRevision: 3, idempotencyKey: "reviewed-settings-reset", jsonPayload: ["confirmationToken": .string(token)])
        let reset = await router.dispatch(resetRequest); XCTAssertTrue(reset.ok, reset.error?.messageKey ?? "")
        let resetReplay = await router.dispatch(resetRequest); XCTAssertEqual(resetReplay.result, reset.result)
        let final = try await db.applicationSettings()
        XCTAssertEqual(final.revision, 4); XCTAssertEqual(final.document["locale"], .string("vi")); XCTAssertEqual(final.document["storage"]?["projectToken"], .string("loc-existing-projects"))
        let preserved = try await db.query("SELECT key,document FROM settings WHERE key!='application.settings' ORDER BY key"); XCTAssertEqual(preserved, before)
        let finalOld = try await db.projectArchive(projectID: "A").json(); XCTAssertEqual(finalOld, oldProject)
        let resources = ResourceManager()
        try await resources.configure(profile: .balanced, budgetGB: 4)
        let overBudget = await resources.evaluatePressure(rssBytes: 4_500_000_000, thermalState: .nominal); XCTAssertEqual(overBudget, .pauseAndUnload)
        try await resources.configure(profile: .balanced, budgetGB: 6)
        let withinBudget = await resources.evaluatePressure(rssBytes: 4_500_000_000, thermalState: .nominal); XCTAssertEqual(withinBudget, .normal)
    }
}

extension AuditRegressionTests {
    func testV4DiagnosticsExportUsesNativeDestinationAndProtectsSources() async throws {
        let (db, router) = try makeRouter(); try await populate(db, router, id: "A")
        let root = (await db.dbURL).deletingLastPathComponent(), source = root.appendingPathComponent("A-source.wav")
        let original = try CanonicalJSON.sha256Hex(fileAt: source)
        let legacy = await router.dispatch(IPCRequestEnvelope(command: "diagnostics.export", idempotencyKey: "unsafe-diagnostic", jsonPayload: ["path": .string(source.path)]))
        XCTAssertFalse(legacy.ok); XCTAssertEqual(try CanonicalJSON.sha256Hex(fileAt: source), original)
        let file = root.appendingPathComponent("diagnostic.txt")
        let token = await router.securityStore.registerExportDestination(file)
        let request = IPCRequestEnvelope(command: "diagnostics.export", idempotencyKey: "native-diagnostic", jsonPayload: ["destinationToken": .string(token), "redacted": .bool(true)])
        let response = await router.dispatch(request); XCTAssertTrue(response.ok, response.error?.messageKey ?? "")
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
        let replay = await router.dispatch(request); XCTAssertEqual(replay.result, response.result)
        let sourceToken = await router.securityStore.registerExportDestination(source)
        let collision = await router.dispatch(IPCRequestEnvelope(command: "diagnostics.export", idempotencyKey: "diagnostic-collision", jsonPayload: ["destinationToken": .string(sourceToken), "redacted": .bool(true)]))
        XCTAssertFalse(collision.ok); XCTAssertEqual(try CanonicalJSON.sha256Hex(fileAt: source), original)
    }
}

extension AuditRegressionTests {
    func testV4SettingsUIChoicesAllUseCanonicalPathsAndTypes() async throws {
        let (db, router) = try makeRouter()
        var revision = 0
        for label in SettingsFixtures.settingChoices.keys.sorted() {
            let path = try XCTUnwrap(SettingsFixtures.settingPaths[label], label)
            for (title, raw) in SettingsFixtures.settingChoices[label]! {
                let value = try JSONValue.decode(Data(raw.utf8))
                let result = await router.dispatch(IPCRequestEnvelope(command: "settings.update", expectedRevision: revision, idempotencyKey: "choice-\(revision)", jsonPayload: ["path": .string(path), "value": value]))
                XCTAssertTrue(result.ok, "\(label) / \(title): \(result.error?.messageKey ?? "")")
                guard result.ok else { continue }
                revision += 1
                let current = try await db.applicationSettings()
                let stored = path.components(separatedBy: ".").reduce(Optional(current.document)) { $0?[$1] }
                XCTAssertEqual(stored, value, label)
                XCTAssertEqual(current.revision, revision)
            }
        }
    }
}

extension AuditRegressionTests {
    func testV4QCExportUsesExactVersionReportAndNeverOverwritesSources() async throws {
        let (db, router) = try makeRouter(); try await populate(db, router, id: "A")
        try await db.execute("DELETE FROM automation WHERE effect_id='A-effect'")
        let coordinator = try ProcessingExportCoordinator(db: db, bridge: AudioEngineBridge(db: db))
        await coordinator.registerHandlers(on: router)
        let source = (await db.dbURL).deletingLastPathComponent().appendingPathComponent("A-source.wav")
        let sourceHash = try CanonicalJSON.sha256Hex(fileAt: source)
        let started = await router.dispatch(IPCRequestEnvelope(command: "processing.start", projectId: "A", expectedRevision: 0, idempotencyKey: "qc-report-render", jsonPayload: ["intent": try BackendTestFixtures.renderIntent(profile: "balanced")]))
        let job = try XCTUnwrap(started.result?["jobId"])
        let rendered = try await coordinator.waitForJob(job, projectID: "A", timeout: 20)
        XCTAssertTrue(rendered.ok, rendered.error?.messageKey ?? "")
        let version = try XCTUnwrap(rendered.result?["versionId"])
        let history = try await db.projectArchive(projectID: "A").json()
        let root = source.deletingLastPathComponent(), report = root.appendingPathComponent("QC.json")
        _ = try await DiagnosticsExporter.exportQC(db: db, projectID: "A", versionID: version, to: report)
        let value = try JSONValue.decode(Data(contentsOf: report))
        XCTAssertEqual(value["projectId"], .string("A")); XCTAssertEqual(value["versionId"], .string(version)); XCTAssertEqual(value["snapshotHash"]?.string, started.result?["snapshotHash"])
        let rows = try await db.query("SELECT document FROM qc_reports WHERE version_id=?", params: [.text(version)])
        guard case .text(let raw) = rows.first?.first else { return XCTFail("Measured QC missing") }
        XCTAssertEqual(value["qc"], try JSONValue.decode(Data(raw.utf8)))
        do { _ = try await DiagnosticsExporter.exportQC(db: db, projectID: "B", versionID: version, to: root.appendingPathComponent("foreign.json")); XCTFail("Foreign report exported") } catch DatabaseError.scopeMismatch {}
        do { _ = try await DiagnosticsExporter.exportQC(db: db, projectID: "A", versionID: version, to: source); XCTFail("Source overwritten") } catch {}
        XCTAssertEqual(try CanonicalJSON.sha256Hex(fileAt: source), sourceHash)
        let after = try await db.projectArchive(projectID: "A").json(); XCTAssertEqual(after, history)
        try await db.execute("UPDATE render_versions SET document=json_set(document,'$.version.qcReportId','wrong-report') WHERE id=?", params: [.text(version)])
        let invalid = root.appendingPathComponent("mismatched.json")
        do { _ = try await DiagnosticsExporter.exportQC(db: db, projectID: "A", versionID: version, to: invalid); XCTFail("Mismatched report exported") } catch DatabaseError.integrityCheckFailed {}
        XCTAssertFalse(FileManager.default.fileExists(atPath: invalid.path))
        try await coordinator.shutdown()
    }
}
