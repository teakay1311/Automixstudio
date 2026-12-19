import Foundation
import XCTest
@testable import StudioBackend

@MainActor
final class CacheCleanupRegressionTests: XCTestCase {
    private func fixture() async throws -> (DatabaseStore, URL, URL) {
        let base = ProcessInfo.processInfo.environment["AUTOMIX_QA_ROOT"].map { URL(fileURLWithPath:$0).appendingPathComponent("tmp") } ?? FileManager.default.temporaryDirectory
        let root = base.appendingPathComponent("cache-\(UUID().uuidString)")
        let db = try DatabaseStore(dbURL:root.appendingPathComponent("studio.sqlite")), file = root.appendingPathComponent("artifacts/cache/data.bin")
        try FileManager.default.createDirectory(at:file.deletingLastPathComponent(),withIntermediateDirectories:true)
        try Data(repeating:7,count:64).write(to:file)
        let hash = try CanonicalJSON.sha256Hex(fileAt:file)
        try await db.execute("INSERT INTO artifacts VALUES('cache',?,'cache/data.bin','cache',64,'ready')",params:[.text(hash)])
        try await db.execute("INSERT INTO cache_entries VALUES('one','cache',datetime('now'),0,'{}')")
        return (db,root,file)
    }

    func testCleanupRemovesTheManagedRelativeFileAndReportsActualFreedBytes() async throws {
        let (db,_,file) = try await fixture()
        let report = try await CacheManager(db:db).clearRecreateableCache()
        XCTAssertEqual(report.removedEntries,1); XCTAssertEqual(report.freedBytes,64)
        XCTAssertFalse(FileManager.default.fileExists(atPath:file.path))
    }

    func testOrphanArtifactCountsOneEntryAndRetryDoesNotRecount() async throws {
        for missing in [false, true] {
            let (db,_,file) = try await fixture()
            try await db.execute("DELETE FROM cache_entries")
            if missing { try FileManager.default.removeItem(at:file) }
            let report = try await CacheManager(db:db).clearRecreateableCache()
            XCTAssertEqual(report.removedEntries,1)
            XCTAssertEqual(report.freedBytes,missing ? 0 : 64)
            let again = try await CacheManager(db:db).clearRecreateableCache()
            XCTAssertEqual(again.removedEntries,0); XCTAssertEqual(again.freedBytes,0)
            XCTAssertFalse(FileManager.default.fileExists(atPath:file.path))
        }
    }

    func testSharedCacheArtifactIsCountedOnceAndAnyLiveReferenceProtectsIt() async throws {
        for refs in [0,1] {
            let (db,_,file) = try await fixture()
            try await db.execute("INSERT INTO cache_entries VALUES('two','cache',datetime('now'),?,'{}')",params:[.int(Int64(refs))])
            let report = try await CacheManager(db:db).clearRecreateableCache()
            XCTAssertEqual(report.removedEntries,refs == 0 ? 2 : 0)
            XCTAssertEqual(report.freedBytes,refs == 0 ? 64 : 0)
            XCTAssertEqual(FileManager.default.fileExists(atPath:file.path),refs == 1)
        }
    }

    func testCachePromotedToLinkedSourceIsPreservedWithItsMetadata() async throws {
        let (db,root,file) = try await fixture()
        let router = try IPCCommandRouter(db:db,backupDirectory:root.appendingPathComponent("backups"))
        let created = await router.dispatch(IPCRequestEnvelope(command: "project.create", projectId: "A", idempotencyKey: UUID().uuidString, jsonPayload: ["name": .string("QA"), "type": .string("beat_vocal")]))
        XCTAssertTrue(created.ok)
        let document = try CanonicalJSON.serialize(["path":file.path])
        try await db.execute("INSERT INTO assets VALUES('source','A',?, ?, ?)",params:[.text(try CanonicalJSON.sha256Hex(fileAt:file)),.text(file.path),.text(document)])
        let report = try await CacheManager(db:db).clearRecreateableCache()
        XCTAssertEqual(report.removedEntries,0); XCTAssertEqual(report.freedBytes,0)
        let rows = try await db.query("SELECT count(*) FROM cache_entries")
        XCTAssertEqual(rows[0][0],.int(1)); XCTAssertTrue(FileManager.default.fileExists(atPath:file.path))
    }

    func testSQLFailurePreservesFileAndMetadataAndMissingFileDoesNotReportFreedSpace() async throws {
        let (db,_,file) = try await fixture()
        try await db.execute("CREATE TRIGGER qa_cache_failure BEFORE DELETE ON artifacts BEGIN SELECT RAISE(FAIL,'QA cache commit failure'); END")
        do { _ = try await CacheManager(db:db).clearRecreateableCache(); XCTFail("SQL failure swallowed") } catch {}
        XCTAssertTrue(FileManager.default.fileExists(atPath:file.path))
        let rows = try await db.query("SELECT count(*) FROM cache_entries")
        XCTAssertEqual(rows[0][0],.int(1))
        try await db.execute("DROP TRIGGER qa_cache_failure")
        try FileManager.default.removeItem(at:file)
        let report = try await CacheManager(db:db).clearRecreateableCache()
        XCTAssertEqual(report.removedEntries,1); XCTAssertEqual(report.freedBytes,0)
    }

    func testInterruptedUnlinkLedgerRecoversWithoutDoubleCountingOrDeletingRecreatedArtifact() async throws {
        for refs in [nil,0,1] as [Int?] {
            let (db,_,file) = try await fixture()
            try await db.execute("CREATE TRIGGER qa_cleanup_ledger_failure BEFORE DELETE ON settings WHEN OLD.key='cache.cleanup.pending' BEGIN SELECT RAISE(FAIL,'QA cleanup interrupted'); END")
            do { _ = try await CacheManager(db:db).clearRecreateableCache(); XCTFail("Injected ledger failure swallowed") } catch {}
            XCTAssertFalse(FileManager.default.fileExists(atPath:file.path))
            let pending = try await db.query("SELECT count(*) FROM settings WHERE key='cache.cleanup.pending'")
            XCTAssertEqual(pending[0][0],.int(1))
            try await db.execute("DROP TRIGGER qa_cleanup_ledger_failure")
            let replacement = Data("new cache owner".utf8)
            if let refs {
                try replacement.write(to:file)
                try await db.execute("INSERT INTO artifacts VALUES('new',?,'cache/data.bin','cache',?,'ready')",params:[.text(try CanonicalJSON.sha256Hex(fileAt:file)),.int(Int64(replacement.count))])
                try await db.execute("INSERT INTO cache_entries VALUES('new','new',datetime('now'),?,'{}')",params:[.int(Int64(refs))])
            }
            let report = try await CacheManager(db:db).clearRecreateableCache()
            XCTAssertEqual(report.removedEntries,refs == 0 ? 1 : 0); XCTAssertEqual(report.freedBytes,refs == 0 ? Int64(replacement.count) : 0)
            if refs == 1 { XCTAssertEqual(try Data(contentsOf:file),replacement) }
            else { XCTAssertFalse(FileManager.default.fileExists(atPath:file.path)) }
            let cleaned = try await db.query("SELECT count(*) FROM settings WHERE key='cache.cleanup.pending'")
            XCTAssertEqual(cleaned[0][0],.int(0))
        }
    }

    func testUnsafeArtifactLocatorCannotUnlinkAFileOutsideManagedStorage() async throws {
        let (db,root,file) = try await fixture()
        let outside = root.appendingPathComponent("source.bin"), content = Data("source data".utf8)
        try content.write(to:outside)
        try await db.execute("UPDATE artifacts SET relative_path='../source.bin' WHERE id='cache'")
        let report = try await CacheManager(db:db).clearRecreateableCache()
        XCTAssertEqual(report.removedEntries,0); XCTAssertEqual(report.freedBytes,0)
        XCTAssertEqual(try Data(contentsOf:outside),content); XCTAssertTrue(FileManager.default.fileExists(atPath:file.path))
    }
}
