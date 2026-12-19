import AppKit
import Foundation
import SwiftUI
import Vision
import XCTest
import StudioDesignSystem
import StudioFixtures
import StudioScreens

@MainActor final class ResidualRenderSmokeTests: XCTestCase {
    func testEnglishSourceAndQueueRenderSmoke() throws {
        let old=StudioRenderEnvironment.isSnapshotMode;StudioRenderEnvironment.isSnapshotMode=false
        defer { StudioRenderEnvironment.isSnapshotMode=old }
        let root=URL(fileURLWithPath:ProcessInfo.processInfo.environment["AUTOMIX_QA_ROOT"] ?? NSTemporaryDirectory()).appendingPathComponent("render-smoke")
        try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true)
        var observations:[String:String]=[:]
        for artboard in [ArtboardID.a87_phase,.a90_parallel,.a61_batch_add] {
            let state=StudioUIState();state.language = .en;state.liveProjectId="A";state.liveProjectRevision=1
            state.liveTracks=[LiveTrackItem(id:"track",assetId:"asset",name:"QA Track",path:"",role:"other",durationSec:3)]
            state.liveSelectedTrackID="track"
            let kind=artboard == .a87_phase ? "offset_phase" : "parallel_compression"
            state.liveSelectedEffectID="fx"
            state.liveEffects=[LiveEffectItem(id:"fx",targetId:"track",type:kind,mode:"manual",params:[kind+".source":"null"],nullParameterKeys:[kind+".source"])]
            let view=ArtboardRendererView(artboard:artboard,state:state).environment(\.studioLanguage,.en).frame(width:1440,height:900)
            let hosting=NSHostingView(rootView:view)
            let window=NSWindow(contentRect:NSRect(x:0,y:0,width:1440,height:900),styleMask:[.borderless],backing:.buffered,defer:false)
            window.isReleasedWhenClosed=false;window.contentView=hosting;window.orderBack(nil)
            defer { window.close() }
            hosting.frame=NSRect(x:0,y:0,width:1440,height:900)
            hosting.layoutSubtreeIfNeeded();window.displayIfNeeded()
            RunLoop.current.run(until:Date().addingTimeInterval(0.2))
            let bitmap=try XCTUnwrap(hosting.bitmapImageRepForCachingDisplay(in:hosting.bounds))
            hosting.cacheDisplay(in:hosting.bounds,to:bitmap)
            let cg=try XCTUnwrap(bitmap.cgImage)
            let recognize=VNRecognizeTextRequest();recognize.recognitionLevel = .accurate;recognize.recognitionLanguages=["en-US"]
            try VNImageRequestHandler(cgImage:cg).perform([recognize])
            let text=(recognize.results ?? []).compactMap{$0.topCandidates(1).first?.string}.joined(separator:" ")
            observations[artboard.rawValue]=text
            if artboard == .a61_batch_add { XCTAssertTrue(text.lowercased().contains("add to queue"),text) }
            else { XCTAssertTrue(text.lowercased().contains("none"),text) }
            try XCTUnwrap(NSBitmapImageRep(cgImage:cg).representation(using:.png,properties:[:])).write(to:root.appendingPathComponent(artboard.rawValue+".png"))
        }
        try JSONSerialization.data(withJSONObject:observations,options:[.prettyPrinted,.sortedKeys]).write(to:root.appendingPathComponent("ocr.json"))
    }
}
