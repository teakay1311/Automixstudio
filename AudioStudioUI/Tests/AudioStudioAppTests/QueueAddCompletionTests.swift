import Foundation
import XCTest
@testable import AudioStudioApp
import StudioBackend
import StudioFixtures

#if DEBUG
private actor QueueRequests {
    var count=0
    func append() { count+=1 }
}

@MainActor final class QueueAddCompletionTests: XCTestCase {
    func testQueueAddRevisionRaceDoesNotCreateJobOrRetryAndPreservesNotice() async throws {
        for newerNotice in [false,true] {
            let root=FileManager.default.temporaryDirectory.appendingPathComponent("queue-race-\(UUID().uuidString)")
            let db=try DatabaseStore(dbURL:root.appendingPathComponent("qa.sqlite"))
            let router=try IPCCommandRouter(db:db,backupDirectory:root.appendingPathComponent("backups"))
            let created=await router.dispatch(IPCRequestEnvelope(command:"project.create",projectId:"A",idempotencyKey:UUID().uuidString,jsonPayload:["name":.string("A"),"type":.string("multitrack")]))
            XCTAssertTrue(created.ok)
            let controller=StudioBackendController(),state=StudioUIState(),calls=QueueRequests()
            state.liveProjectId="A";state.liveProjectRevision=0
            controller.configureForTesting(router:router,db:db,projectID:"A",revision:0)
            let entered=AsyncStream<Void>.makeStream(),release=AsyncStream<Void>.makeStream()
            await router.registerHandler(for:"queue.add") { request in
                await calls.append();entered.continuation.yield(())
                guard await release.stream.first(where:{ @Sendable _ in true }) != nil else {
                    return .failure(requestId:request.requestId,code:"TEST_CANCELLED",messageKey:"operation.failed")
                }
                do { return try await db.updateRenderQueue(request) }
                catch { return .failure(requestId:request.requestId,code:"CAS_CONFLICT",messageKey:error.localizedDescription) }
            }
            let task=Task { await controller.handleUICommand("queue.add",extraPayload:["projectId":"A","revision":"0"],state:state) }
            _ = await entered.stream.first(where:{ @Sendable _ in true })
            try await db.execute("UPDATE projects SET revision=1 WHERE id='A'")
            if newerNotice { state.showError("Newer action") }
            release.continuation.yield(())
            await task.value
            let requestCount=await calls.count
            XCTAssertEqual(requestCount,1)
            let jobs=try await db.query("SELECT count(*) FROM jobs"),snapshots=try await db.query("SELECT count(*) FROM snapshots")
            XCTAssertEqual(jobs[0][0],.int(0));XCTAssertEqual(snapshots[0][0],.int(0))
            XCTAssertNil(state.activeDialog)
            XCTAssertNotNil(state.toastMessage)
            if newerNotice { XCTAssertEqual(state.toastMessage,"Newer action") }
            let integrity=try await db.query("PRAGMA integrity_check"),foreign=try await db.query("PRAGMA foreign_key_check")
            XCTAssertEqual(integrity.first?.first,.text("ok"));XCTAssertTrue(foreign.isEmpty)
        }
    }
}
#endif
