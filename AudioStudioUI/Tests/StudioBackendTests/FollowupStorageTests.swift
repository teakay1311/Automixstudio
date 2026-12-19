import Foundation
import XCTest
@testable import StudioBackend

@MainActor final class FollowupStorageTests:XCTestCase {
    func testPartialPublicationRecoveryKeepsPreexistingAndChangedFiles() async throws {
        for changed in [false,true] {
            let root=FileManager.default.temporaryDirectory.appendingPathComponent("move-recovery-\(UUID())")
            defer { try? FileManager.default.removeItem(at:root) }
            let db=try DatabaseStore(dbURL:root.appendingPathComponent("studio.sqlite"))
            let source=await db.artifactsRootURL(),destination=root.appendingPathComponent("destination")
            try FileManager.default.createDirectory(at:source,withIntermediateDirectories:true)
            try FileManager.default.createDirectory(at:destination,withIntermediateDirectories:true)
            for name in ["a","b","existing"] { try Data(name.utf8).write(to:source.appendingPathComponent(name)) }
            try Data("existing".utf8).write(to:destination.appendingPathComponent("existing"))
            let request=IPCRequestEnvelope(command:"storage.move",expectedRevision:0,idempotencyKey:UUID().uuidString,jsonPayload:["kind":.string("cache"),"destinationToken":.string("qa")])
            let operation=UUID().uuidString
            _=try await db.prepareStorageMove(request,destination:destination,operationID:operation)
            try await db.stageStorageMove(destination:destination,operationID:operation)
            let manifest=try ManagedStorageTransfer.manifest(source)
            let owned=try ManagedStorageTransfer.stage(manifest,from:source,to:destination,operationID:operation)
            XCTAssertEqual(owned.count,2)
            try await db.recordStorageOwnership(owned,operationID:operation)
            try ManagedStorageTransfer.publish(Array(owned.prefix(1)),destination:destination,operationID:operation)
            let published=destination.appendingPathComponent(owned[0].path)
            if changed { try Data("user replacement".utf8).write(to:published,options:.atomic) }
            // A settings CAS failure must leave the old root authoritative.
            _=try await db.mutateApplicationSettings(IPCRequestEnvelope(command:"settings.update",expectedRevision:0,idempotencyKey:UUID().uuidString,jsonPayload:["path":.string("locale"),"value":.string("en")]))
            do { _=try await db.moveStorageLocation(request,destinationToken:"qa",resolvedRoot:destination);XCTFail("Expected settings conflict") } catch {}
            let reopened=try DatabaseStore(dbURL:root.appendingPathComponent("studio.sqlite"))
            try await reopened.recoverStorageMove();try await reopened.recoverStorageMove()
            let current=await reopened.artifactsRootURL();XCTAssertEqual(current.path,source.path)
            XCTAssertEqual(try Data(contentsOf:destination.appendingPathComponent("existing")),Data("existing".utf8))
            XCTAssertEqual(FileManager.default.fileExists(atPath:published.path),changed)
            if changed { XCTAssertEqual(try Data(contentsOf:published),Data("user replacement".utf8)) }
            XCTAssertFalse(FileManager.default.fileExists(atPath:destination.appendingPathComponent(".automix-storage-\(operation)").path))
            XCTAssertEqual(try ManagedStorageTransfer.manifest(source),manifest)
            let pending=try await reopened.query("SELECT 1 FROM settings WHERE key='storage.move.pending'")
            XCTAssertTrue(pending.isEmpty)
        }
    }

    func testCommittedMoveRecoveryNeverUnlinksPublishedFiles() async throws {
        let root=FileManager.default.temporaryDirectory.appendingPathComponent("move-committed-\(UUID())")
        defer { try? FileManager.default.removeItem(at:root) }
        let db=try DatabaseStore(dbURL:root.appendingPathComponent("studio.sqlite"))
        let source=await db.artifactsRootURL(),destination=root.appendingPathComponent("destination")
        try FileManager.default.createDirectory(at:source,withIntermediateDirectories:true)
        try Data("audio".utf8).write(to:source.appendingPathComponent("audio"))
        let request=IPCRequestEnvelope(command:"storage.move",expectedRevision:0,idempotencyKey:UUID().uuidString,jsonPayload:["kind":.string("cache"),"destinationToken":.string("qa")])
        let op=UUID().uuidString
        _=try await db.prepareStorageMove(request,destination:destination,operationID:op)
        try await db.stageStorageMove(destination:destination,operationID:op)
        let owned=try ManagedStorageTransfer.stage(ManagedStorageTransfer.manifest(source),from:source,to:destination,operationID:op)
        try await db.recordStorageOwnership(owned,operationID:op)
        try ManagedStorageTransfer.publish(owned,destination:destination,operationID:op)
        _=try await db.moveStorageLocation(request,destinationToken:"qa",resolvedRoot:destination)
        try await db.execute("UPDATE settings SET document=json_set(document,'$.phase','publishing') WHERE key='storage.move.pending'")
        let reopened=try DatabaseStore(dbURL:root.appendingPathComponent("studio.sqlite"))
        try await reopened.recoverStorageMove()
        XCTAssertEqual(try Data(contentsOf:destination.appendingPathComponent("audio")),Data("audio".utf8))
        let current=await reopened.artifactsRootURL();XCTAssertEqual(current.path,destination.path)
    }

    func testAutomaticEvictionUsesNewestAccessAcrossSharedEntries() async throws {
        let root=FileManager.default.temporaryDirectory.appendingPathComponent("cache-lru-\(UUID())")
        defer { try? FileManager.default.removeItem(at:root) }
        let db=try DatabaseStore(dbURL:root.appendingPathComponent("studio.sqlite")),directory=await db.artifactsRootURL()
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
        for id in ["recent","old","pinned"] {
            try Data(repeating:1,count:64).write(to:directory.appendingPathComponent(id))
            try await db.execute("INSERT INTO artifacts VALUES(?, ?, ?, 'cache',64,'ready')",params:[.text(id),.text(String(repeating:"a",count:64)),.text(id)])
        }
        try await db.executeBatch([
            ("INSERT INTO cache_entries VALUES('recent-old','recent','2000-01-01',0,'{}')",[]),
            ("INSERT INTO cache_entries VALUES('recent-new','recent',datetime('now'),0,'{}')",[]),
            ("INSERT INTO cache_entries VALUES('old','old','2001-01-01',0,'{}')",[]),
            ("INSERT INTO cache_entries VALUES('pinned','pinned','2000-01-01',1,'{}')",[])])
        let report=try await db.evictManagedCache(maxBytes:128,maxAgeDays:-1)
        XCTAssertEqual(report.freedBytes,64)
        XCTAssertFalse(FileManager.default.fileExists(atPath:directory.appendingPathComponent("old").path))
        for id in ["recent","pinned"] { XCTAssertTrue(FileManager.default.fileExists(atPath:directory.appendingPathComponent(id).path)) }
        let ledger=try await db.query("SELECT 1 FROM settings WHERE key='cache.cleanup.pending'");XCTAssertTrue(ledger.isEmpty)
    }
}
