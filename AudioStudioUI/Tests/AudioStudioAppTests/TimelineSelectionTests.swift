import Foundation
import XCTest
@testable import AudioStudioApp
import StudioBackend
import StudioFixtures

#if DEBUG
@MainActor final class TimelineSelectionTests: XCTestCase {
    func testSetClearUpdatesPlayerAndUIFromSameFrames() async throws {
        let root=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let db=try DatabaseStore(dbURL:root.appendingPathComponent("qa.sqlite"))
        let router=try IPCCommandRouter(db:db,backupDirectory:root.appendingPathComponent("backups"))
        let controller=StudioBackendController(), state=StudioUIState(), player=AudioPlayerService()
        controller.configureForTesting(router:router,db:db,projectID:"A",revision:0,player:player)
        state.liveProjectId="A";state.liveProjectSampleRate=48000
        XCTAssertTrue(controller.handleTimelineEdit("timeline.setSelection",payload:["startSec":"0.1234567","endSec":"1.25"],state:state))
        XCTAssertEqual(player.timelineLoopForTesting,5926...60000)
        XCTAssertEqual(state.liveSelectionStartSec,5926.0/48000)
        XCTAssertEqual(state.liveSelectionEndSec,1.25)
        let token=controller.previewTokenForTesting
        for invalid in ["", "bad", "nan", "inf", "1e300", "-1", "2"] {
            XCTAssertTrue(controller.handleTimelineEdit("timeline.setSelection",payload:["startSec":invalid],state:state))
            XCTAssertEqual(player.timelineLoopForTesting,5926...60000)
            XCTAssertEqual(state.liveSelectionStartSec,5926.0/48000)
            XCTAssertEqual(controller.previewTokenForTesting,token)
        }
        XCTAssertTrue(controller.handleTimelineEdit("timeline.setSelection",payload:["endSec":"2"],state:state))
        XCTAssertEqual(player.timelineLoopForTesting,5926...96000)
        XCTAssertTrue(controller.handleTimelineEdit("timeline.setSelection",payload:[:],state:state))
        XCTAssertEqual(player.timelineLoopForTesting,5926...96000)
        XCTAssertTrue(controller.handleTimelineEdit("timeline.clearSelection",payload:[:],state:state))
        XCTAssertNil(player.timelineLoopForTesting);XCTAssertNil(state.liveSelectionStartSec);XCTAssertNil(state.liveSelectionEndSec)
        XCTAssertFalse(controller.handleTimelineEdit("unrelated",payload:[:],state:state))
    }

    func testNilPlayerDoesNotCreateSelectionAndClearIsIdempotent() async {
        let controller=StudioBackendController(),state=StudioUIState()
        let token=controller.previewTokenForTesting
        XCTAssertTrue(controller.handleTimelineEdit("timeline.setSelection",payload:["startSec":"0","endSec":"1"],state:state))
        XCTAssertNil(state.liveSelectionStartSec);XCTAssertNil(state.liveSelectionEndSec)
        XCTAssertEqual(controller.previewTokenForTesting,token)
        state.liveSelectionStartSec=1;state.liveSelectionEndSec=2
        for _ in 0..<2 { XCTAssertTrue(controller.handleTimelineEdit("timeline.clearSelection",payload:[:],state:state)) }
        XCTAssertNil(state.liveSelectionStartSec);XCTAssertNil(state.liveSelectionEndSec)
    }

    func testOldPreviewCannotRestoreSelectionOrOverwriteNewNotice() async throws {
        let root=FileManager.default.temporaryDirectory.appendingPathComponent("preview-race-\(UUID().uuidString)")
        let db=try DatabaseStore(dbURL:root.appendingPathComponent("qa.sqlite"))
        let router=try IPCCommandRouter(db:db,backupDirectory:root.appendingPathComponent("backups"))
        let created=await router.dispatch(IPCRequestEnvelope(command:"project.create",projectId:"A",idempotencyKey:UUID().uuidString,jsonPayload:["name":.string("A"),"type":.string("multitrack")]))
        XCTAssertTrue(created.ok)
        let controller=StudioBackendController(),state=StudioUIState(),player=AudioPlayerService()
        state.liveProjectId="A";state.liveProjectSampleRate=48000
        state.liveTracks=[LiveTrackItem(id:"track",assetId:"asset",name:"QA",path:"",role:"other",durationSec:3)]
        controller.configureForTesting(router:router,db:db,projectID:"A",revision:0,player:player)
        let entered=AsyncStream<Void>.makeStream(),release=AsyncStream<Void>.makeStream()
        await router.registerHandler(for:"processing.preview") { request in
            entered.continuation.yield(())
            _ = await release.stream.first(where:{ @Sendable _ in true })
            return .failure(requestId:request.requestId,code:"TEST_OLD_PREVIEW",messageKey:"Old preview error")
        }
        let task=Task { await controller.handleUICommand("processing.preview",state:state) }
        _ = await entered.stream.first(where:{ @Sendable _ in true })
        XCTAssertTrue(controller.handleTimelineEdit("timeline.setSelection",payload:["startSec":"1","endSec":"2"],state:state))
        state.showError("Newer action")
        release.continuation.yield(())
        await task.value
        XCTAssertEqual(state.liveSelectionStartSec,1);XCTAssertEqual(state.liveSelectionEndSec,2)
        XCTAssertEqual(player.timelineLoopForTesting,48000...96000)
        XCTAssertEqual(state.toastMessage,"Newer action")
    }
}
#endif
