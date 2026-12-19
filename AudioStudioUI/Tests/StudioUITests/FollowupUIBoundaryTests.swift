import Foundation
import XCTest
import StudioFixtures
import StudioDesignSystem
import StudioScreens
import SwiftUI
import AppKit
import Vision

@MainActor final class FollowupUIBoundaryTests:XCTestCase {
    func testAutomationUsesProjectEndIncludingOffsetsWithoutRulerPadding() throws {
        let state=StudioUIState()
        state.liveProjectSampleRate=48000
        state.liveTracks=[LiveTrackItem(id:"offset",assetId:"a",name:"Offset",path:"",role:"lead_vocal",sampleRate:44100,offsetFrames:960000,durationSec:10)]
        XCTAssertEqual(state.liveProjectDurationSec,30)
        let point=try XCTUnwrap(StudioUIState.automationPoint(time:"25",value:"-3",sampleRate:state.liveProjectSampleRate,duration:state.liveProjectDurationSec))
        XCTAssertEqual(point.frame,1200000)
        XCTAssertNotNil(StudioUIState.automationPoint(time:"30",value:"0",sampleRate:48000,duration:state.liveProjectDurationSec))
        XCTAssertNil(StudioUIState.automationPoint(time:String(30+1.0/48000),value:"0",sampleRate:48000,duration:state.liveProjectDurationSec))
        state.liveTracks.append(LiveTrackItem(id:"negative",assetId:"b",name:"Negative",path:"",role:"other",offsetFrames:-96000,durationSec:40))
        XCTAssertEqual(state.liveProjectDurationSec,38)
        state.liveTracks=[LiveTrackItem(id:"short",assetId:"c",name:"Short",path:"",role:"other",durationSec:0.5)]
        XCTAssertEqual(state.liveProjectDurationSec,0.5)
        XCTAssertNil(StudioUIState.automationPoint(time:"1",value:"0",sampleRate:48000,duration:state.liveProjectDurationSec))
        state.liveTracks=[];XCTAssertEqual(state.liveProjectDurationSec,0)
    }
    func testInvalidAutomationNeverBecomesAValidZeroPoint() {
        for (time,value) in [("abc","0"),("0","xyz"),("NaN","0"),("-1","0"),("1:60","0"),("0","25"),("11","0")] {
            XCTAssertNil(StudioUIState.automationPoint(time:time,value:value,sampleRate:48000,duration:10))
        }
        let point=StudioUIState.automationPoint(time:"0:01,5",value:"-6 dB",sampleRate:48000,duration:10)
        XCTAssertEqual(point?.frame,72000);XCTAssertEqual(point?.value,-6)
    }
    func testBackdropAndEscapeShareIntentLockWithoutDiscardingDraft() {
        let state=StudioUIState();state.liveIntentApplying=true
        for dialog in [ArtboardID.a33_advanced_processing,.a34_reference] {
            state.activeDialog=dialog
            XCTAssertFalse(state.canDismissActiveDialog)
            state.dismissActiveDialog();XCTAssertEqual(state.activeDialog,dialog)
            state.liveIntentApplying=false;state.dismissActiveDialog();XCTAssertNil(state.activeDialog)
            state.liveIntentApplying=true
        }
    }
    func testTimelineProjectionUsesOffsetZoomAndSelectionBounds() throws {
        let source=[0.0,0.0,1.0,0.0]
        XCTAssertEqual(TimelineProjection.peaks(source,offset:2,duration:4,visibleDuration:8,bins:8),[0,0,0,0,1,0,0,0])
        XCTAssertEqual(TimelineProjection.peaks(source,offset:2,duration:4,visibleDuration:4,bins:8),[0,0,0,0,0,0,0,0])
        let full=try XCTUnwrap(TimelineProjection.selection(start:2,end:4,visibleDuration:8))
        XCTAssertEqual(full.start,0.25);XCTAssertEqual(full.width,0.25)
        let zoom=try XCTUnwrap(TimelineProjection.selection(start:2,end:4,visibleDuration:4))
        XCTAssertEqual(zoom.start,0.5);XCTAssertEqual(zoom.width,0.5)
        XCTAssertNil(TimelineProjection.selection(start:6,end:8,visibleDuration:4))
    }
    func testNewErrorsAndScopedLiveLabelsTranslateInBothLanguages() {
        let old=StudioRenderEnvironment.isSnapshotMode
        StudioRenderEnvironment.isSnapshotMode=false
        defer { StudioRenderEnvironment.isSnapshotMode=old }
        for key in ["processing.pitchBackendUnavailable","processing.backendReviewRequired","plugin.relink.pinMismatch","effect.sourceUnavailable","model.verificationFailed","plugin.list.invalidCursor"] {
            let vi=StudioStrings.localizeError(key,language:.vi),en=StudioStrings.localizeError(key,language:.en)
            XCTAssertNotEqual(vi,key);XCTAssertNotEqual(en,key);XCTAssertNotEqual(vi,en)
        }
        for title in ["Vùng chọn","Track · vị trí bắt đầu","Hoàn thiện bản master","Tinh chỉnh bản nhạc","Cho phép tìm plugin bên thứ ba?","Đã cập nhật automation.","Khôi phục bản nháp từ backup?"] {
            XCTAssertEqual(StudioStrings.t(title,language:.vi),title)
            XCTAssertNotEqual(StudioStrings.t(title,language:.en),title)
        }
        let formatted=String(format:StudioStrings.t("Đã xuất nhật ký: %@",language:.en),"Nhạc Việt.wav")
        XCTAssertEqual(formatted,"Log exported: Nhạc Việt.wav")
    }
}


extension FollowupUIBoundaryTests {
    func testLiveEQShowsFifthBandAndRetainsDisabledBandData() throws {
        let previous=StudioRenderEnvironment.isSnapshotMode
        StudioRenderEnvironment.isSnapshotMode=false
        defer { StudioRenderEnvironment.isSnapshotMode=previous }
        let state=StudioUIState();state.language = .en
        let bands=(1...5).map { index in ["id":"band-\(index)","locked":false,"params":["parametric_eq.frequency":Double(index*200),"parametric_eq.gain":0,"parametric_eq.q":1,"parametric_eq.bandEnabled":index != 5]] as [String:Any] }
        let effect:[String:Any]=["type":"parametric_eq","mode":"manual","params":[:],"bands":bands]
        let document=String(decoding:try JSONSerialization.data(withJSONObject:effect),as:UTF8.self)
        let graph:[String:[[String:Any]]]=["projects":[["id":"A","name":"QA","type":"multitrack","sample_rate":48000,"revision":0,"document":"{}"]],"effects":[["id":"eq","target_track_id":"track","document":document]]]
        try state.hydrateLiveProject(id:"A",name:"QA",graphJSON:String(decoding:try JSONSerialization.data(withJSONObject:graph),as:UTF8.self))
        state.liveSelectedTrackID="track";state.liveSelectedEffectID="eq";state.currentRoute = .effectEditor(.a10_eq)
        XCTAssertEqual(state.liveEffects.first?.bands.count,5)
        XCTAssertEqual(state.liveEffects.first?.bands.last?.isEnabled,false)
        let view=ArtboardRendererView(artboard:.a10_eq,state:state).environment(\.studioLanguage,.en).frame(width:1440,height:900)
        let hosting=NSHostingView(rootView:view)
        let window=NSWindow(contentRect:NSRect(x:0,y:0,width:1440,height:900),styleMask:[.borderless],backing:.buffered,defer:false)
        window.isReleasedWhenClosed=false;window.contentView=hosting
        window.orderBack(nil)
        defer { window.close() }
        hosting.frame=NSRect(x:0,y:0,width:1440,height:900)
        hosting.layoutSubtreeIfNeeded();window.displayIfNeeded()
        RunLoop.current.run(until:Date().addingTimeInterval(0.2))
        let bitmap=try XCTUnwrap(hosting.bitmapImageRepForCachingDisplay(in:hosting.bounds))
        hosting.cacheDisplay(in:hosting.bounds,to:bitmap)
        let image=try XCTUnwrap(bitmap.cgImage)
        let request=VNRecognizeTextRequest();request.recognitionLevel = .accurate;request.recognitionLanguages=["en-US"]
        try VNImageRequestHandler(cgImage:image).perform([request])
        let text=(request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator:" ")
        XCTAssertTrue(text.lowercased().filter { $0.isLetter || $0.isNumber }.contains("band5"),text)
        let path=RegistryLoader.locateRepoRoot().appendingPathComponent("docs/evidence/antigravity-612-followup/eq-live-en.png")
        let rep=NSBitmapImageRep(cgImage:image);try XCTUnwrap(rep.representation(using:.png,properties:[:])).write(to:path)
    }
}
