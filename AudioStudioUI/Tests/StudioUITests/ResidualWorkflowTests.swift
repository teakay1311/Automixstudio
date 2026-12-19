import Foundation
import AppKit
import SwiftUI
import XCTest
import StudioDesignSystem
import StudioFixtures
@testable import StudioScreens

@MainActor final class ResidualWorkflowTests: XCTestCase {
    func testLegacyAndMixedSourceHydrateWithoutLosingNullIdentity() throws {
        let state = StudioUIState()
        for kind in ["offset_phase", "parallel_compression"] {
            for source in [NSNull(), "null", "key"] as [Any] {
                for mixed in [false, true] {
                    let key = kind + ".source"
                    let legacy = String(decoding: try JSONSerialization.data(withJSONObject: [key: source]), as: UTF8.self)
                    var document: [String: Any] = ["type": kind, "paramsJson": legacy]
                    if mixed { document["params"] = [kind + ".dryWet": 23.456789] }
                    let graph: [String: Any] = ["projects": [["id": "A", "sample_rate": 48000, "revision": 0, "document": "{}"]], "effects": [["id": "fx", "target_track_id": "track", "document": String(decoding: try JSONSerialization.data(withJSONObject: document), as: UTF8.self)]]]
                    try state.hydrateLiveProject(id: "A", name: "QA", graphJSON: String(decoding: try JSONSerialization.data(withJSONObject: graph), as: UTF8.self))
                    let effect = try XCTUnwrap(state.liveEffects.first)
                    XCTAssertEqual(effect.nullParameterKeys.contains(key), source is NSNull)
                    if let source = source as? String { XCTAssertEqual(effect.params[key], source) }
                }
            }
        }
    }

    func testMalformedSourceDocumentsBlockSaveAndReplaceReadMetadata() throws {
        let old = StudioRenderEnvironment.isSnapshotMode; StudioRenderEnvironment.isSnapshotMode = false
        defer { StudioRenderEnvironment.isSnapshotMode = old }
        let state = StudioUIState()
        for (kind, artboard) in [("offset_phase", ArtboardID.a87_phase), ("parallel_compression", .a90_parallel)] {
            for legacy in ["null", "[]", "3", "true", "", "  ", "{", [String: String](), false] as [Any] {
                var calls = 0; state.liveCommandHandler = { _, _ in calls += 1 }
                let document: [String: Any] = ["type": kind, "params": [kind + ".source": "key"], "paramsJson": legacy]
                let graph: [String: Any] = ["projects": [["id": "A", "sample_rate": 48000, "revision": 0, "document": "{}"]], "effects": [["id": "fx", "target_track_id": "track", "document": String(decoding: try JSONSerialization.data(withJSONObject: document), as: UTF8.self)]]]
                try state.hydrateLiveProject(id: "A", name: "QA", graphJSON: String(decoding: try JSONSerialization.data(withJSONObject: graph), as: UTF8.self))
                state.liveSelectedTrackID = "track"; state.liveSelectedEffectID = "fx"; state.currentRoute = .effectEditor(artboard)
                XCTAssertEqual(state.liveEffects.first?.parameterReadError, "effect.invalidParameters")
                EffectEditorView(state: state, spec: try XCTUnwrap(EffectFixtures.byID[artboard])).saveParameters()
                XCTAssertEqual(calls, 0)
                XCTAssertNotNil(state.toastMessage)
                XCTAssertEqual(state.liveEffects.first?.params[kind + ".source"], "key")
            }
            for legacy in [NSNull(), "{}"] as [Any] {
                let document: [String: Any] = ["type": kind, "paramsJson": legacy]
                let graph: [String: Any] = ["projects": [["id": "B", "sample_rate": 48000, "revision": 0, "document": "{}"]], "effects": [["id": "fx", "target_track_id": "track", "document": String(decoding: try JSONSerialization.data(withJSONObject: document), as: UTF8.self)]]]
                try state.hydrateLiveProject(id: "B", name: "QA", graphJSON: String(decoding: try JSONSerialization.data(withJSONObject: graph), as: UTF8.self))
                XCTAssertNil(state.liveEffects.first?.parameterReadError)
            }
        }
        // Modern values win by presence, including JSON null and the literal ID "null".
        for modern in [NSNull(), "null"] as [Any] {
            let document: [String: Any] = ["type": "offset_phase", "paramsJson": "{\"offset_phase.source\":\"key\"}", "params": ["offset_phase.source": modern]]
            let graph: [String: Any] = ["projects": [["id": "A", "document": "{}"]], "effects": [["id": "fx", "target_track_id": "track", "document": String(decoding: try JSONSerialization.data(withJSONObject: document), as: UTF8.self)]]]
            try state.hydrateLiveProject(id: "A", name: "QA", graphJSON: String(decoding: try JSONSerialization.data(withJSONObject: graph), as: UTF8.self))
            let effect = try XCTUnwrap(state.liveEffects.first)
            XCTAssertEqual(EffectSourceSelection(effect: effect, parameter: "offset_phase.source"), modern is NSNull ? .none : .node("null"))
        }
        for language in [StudioLanguage.vi, .en] {
            XCTAssertNotEqual(StudioStrings.localizeError("effect.invalidParameters", language: language), "effect.invalidParameters")
        }
        XCTAssertEqual(StudioStrings.t("Chưa xác minh nguồn", language: .en), "Source not verified")
    }

    func testMountedSourceEditorTracksOnlyUserChangesAndResetsContext() throws {
        let old = StudioRenderEnvironment.isSnapshotMode; StudioRenderEnvironment.isSnapshotMode = false
        defer { StudioRenderEnvironment.isSnapshotMode = old }
        for (kind, artboard) in [("offset_phase", ArtboardID.a87_phase), ("parallel_compression", .a90_parallel)] {
            let state = StudioUIState(); state.liveProjectId = "A"
            state.liveSelectedTrackID = "track"; state.liveSelectedEffectID = "fx"; state.currentRoute = .effectEditor(artboard)
            state.liveTracks = ["track", "key", "null"].map { LiveTrackItem(id: $0, assetId: "asset", name: $0, path: "", role: "other", durationSec: 1) }
            state.liveEffects = [LiveEffectItem(id: "fx", targetId: "track", type: kind, mode: "manual", params: [kind + ".source": "key"])]
            let spec = try XCTUnwrap(EffectFixtures.byID[artboard])
            var captured: EffectEditorView?
            var editor = EffectEditorView(state: state, spec: spec)
            editor.onHydrateForTesting = { captured = $0 }
            let hosting = NSHostingView(rootView: editor.frame(width: 1440, height: 900))
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1440, height: 900), styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false; window.contentView = hosting; window.orderBack(nil)
            defer { window.close() }
            func pump() { hosting.layoutSubtreeIfNeeded(); RunLoop.current.run(until: Date().addingTimeInterval(0.08)) }
            func patch() throws -> [String: Any] {
                let payload = try XCTUnwrap(captured).buildGroupedParamsJSON()
                return try XCTUnwrap(JSONSerialization.jsonObject(with: Data(XCTUnwrap(payload.first).json.utf8)) as? [String: Any])
            }
            pump()
            XCTAssertTrue(try patch().isEmpty, "Hydrate must not mark controls touched")
            var calls: [(String, [String: String])] = []
            state.liveCommandHandler = { calls.append(($0, $1)) }
            try XCTUnwrap(captured).saveParameters()
            XCTAssertEqual(calls.count, 1); XCTAssertEqual(calls[0].0, "effect.setParams"); XCTAssertEqual(calls[0].1["paramsJson"], "{}")
            let slider = try XCTUnwrap(spec.controls.first { $0.kind == .slider })
            try XCTUnwrap(captured).setControlProgress(0.54, for: slider)
            let sliderKey = try XCTUnwrap(StudioRegistryStore.shared.dspParameter(forArtboardID: artboard, label: slider.label)?.entry.id)
            XCTAssertEqual(Set(try patch().keys), [sliderKey])
            if kind == "offset_phase" {
                let toggle = try XCTUnwrap(spec.controls.first { $0.label == "Tự căn phase" })
                try XCTUnwrap(captured).setControlToggle(true, for: toggle)
                let select = try XCTUnwrap(spec.controls.first { $0.label == "Polarity" })
                try XCTUnwrap(captured).selectControlOption("invert_all", for: select)
                XCTAssertEqual(try patch()[kind + ".autoAlign"] as? Bool, true)
                XCTAssertEqual(try patch()[kind + ".polarity"] as? String, "invert_all")
            }
            let source = try XCTUnwrap(spec.controls.first { StudioRegistryStore.shared.dspParameter(forArtboardID: artboard, label: $0.label)?.entry.id == kind + ".source" })
            try XCTUnwrap(captured).selectSource("not an option", for: source)
            XCTAssertNil(try patch()[kind + ".source"])
            try XCTUnwrap(captured).selectSource("Không có", for: source)
            XCTAssertTrue(try patch()[kind + ".source"] is NSNull)
            try XCTUnwrap(captured).selectSource("null [null]", for: source)
            XCTAssertEqual(try patch()[kind + ".source"] as? String, "null")
            let beforeLanguage = try JSONSerialization.data(withJSONObject: patch(), options: .sortedKeys)
            state.language = .en; pump(); state.language = .vi; pump()
            XCTAssertEqual(try JSONSerialization.data(withJSONObject: patch(), options: .sortedKeys), beforeLanguage)
            calls = []; try XCTUnwrap(captured).saveParameters()
            XCTAssertEqual(calls.count, 1)
            XCTAssertEqual(try JSONSerialization.data(withJSONObject: JSONSerialization.jsonObject(with: Data(XCTUnwrap(calls.first?.1["paramsJson"]).utf8)), options: .sortedKeys), beforeLanguage)
            // A same-type effect selection, then target/project reload, must discard old touched keys.
            state.liveEffects.append(LiveEffectItem(id: "fx2", targetId: "track", type: kind, mode: "manual", params: [kind + ".source": "null"]))
            state.liveSelectedEffectID = "fx2"; pump()
            XCTAssertTrue(try patch().isEmpty)
            state.liveSelectedTrackID = "other"; state.liveProjectId = "B"; state.liveEffects = []; pump()
            XCTAssertFalse(try patch().isEmpty, "New effects keep the existing full default payload")
            XCTAssertEqual(try patch()[kind + ".source"] is NSNull, true)
        }
    }

    func testSourceSelectionPreservesNullAndLiteralNullIDAndContext() throws {
        let state=StudioUIState()
        for kind in ["offset_phase","parallel_compression"] {
            let key=kind+".source"
            for raw in [NSNull(),"null","key"] as [Any] {
                let document=String(decoding:try JSONSerialization.data(withJSONObject:["type":kind,"mode":"manual","params":[key:raw,kind+".mix":25]]),as:UTF8.self)
                let graph:[String:Any]=["projects":[["id":"A","sample_rate":48000,"revision":0,"document":"{}"]],"effects":[["id":"fx","target_track_id":"track","document":document]]]
                try state.hydrateLiveProject(id:"A",name:"QA",graphJSON:String(decoding:try JSONSerialization.data(withJSONObject:graph),as:UTF8.self))
                let effect=try XCTUnwrap(state.liveEffects.first)
                XCTAssertEqual(effect.nullParameterKeys.contains(key),raw is NSNull)
                let selection=EffectSourceSelection(effect:effect,parameter:key)
                let result=try JSONSerialization.jsonObject(with:JSONSerialization.data(withJSONObject:[key:selection.foundation])) as! [String:Any]
                if raw is NSNull { XCTAssertTrue(result[key] is NSNull) }
                else { XCTAssertEqual(result[key] as? String,raw as? String) }
                XCTAssertEqual(effect.params[kind+".mix"],"25")

            }
        }
    }

    func testSourceTransitionsAndLanguageChangeKeepIdentity() throws {
        let nodes=[("null","Không có"),("X","Same name"),("Y","Same name")]
        var draft=EffectSourceSelection.none
        for language in [StudioLanguage.vi,.en,.vi] {
            let none=StudioStrings.t("Không có",language:language)
            XCTAssertEqual(draft.label(nodes:nodes,none:none),none)
        }
        draft=try XCTUnwrap(EffectSourceSelection.chosen("Không có [null]",nodes:nodes,none:"Không có"))
        XCTAssertEqual(draft,.node("null"));XCTAssertEqual(draft.foundation as? String,"null")
        XCTAssertEqual(draft.label(nodes:nodes,none:"None"),"Không có [null]")
        draft=try XCTUnwrap(EffectSourceSelection.chosen("None",nodes:nodes,none:"None"))
        XCTAssertTrue(draft.foundation is NSNull)
        draft=try XCTUnwrap(EffectSourceSelection.chosen("Same name [Y]",nodes:nodes,none:"None"))
        XCTAssertEqual(draft,.node("Y"))
        XCTAssertEqual(draft.label(nodes:[("Y","Renamed")],none:"None"),"Renamed [Y]")
        XCTAssertEqual(draft.label(nodes:[],none:"None"),"Y")
    }

    func testBatchAddPreflightKeepsDialogAndValidConfirmDispatchesOnce() throws {
        let old=StudioRenderEnvironment.isSnapshotMode;StudioRenderEnvironment.isSnapshotMode=false
        defer { StudioRenderEnvironment.isSnapshotMode=old }
        let spec=try XCTUnwrap(DialogFixtures.structuredByID[.a61_batch_add])
        for invalid in ["missing","empty","project","revision"] {
            let state=StudioUIState();state.liveProjectId="A";state.liveProjectRevision=2
            if invalid=="missing" { state.liveProjectId=nil }
            if invalid=="empty" { state.liveProjectId="" }
            let view=StructuredDialogView(state:state,spec:spec)
            state.activeDialog = .a61_batch_add
            if invalid=="project" { state.liveProjectId="B" }
            if invalid=="revision" { state.liveProjectRevision=3 }
            var calls=0;state.liveCommandHandler={_,_ in calls+=1}
            view.confirmPrimary()
            XCTAssertEqual(calls,0);XCTAssertEqual(state.activeDialog,.a61_batch_add)
            XCTAssertNotNil(state.toastMessage)
        }
        let state=StudioUIState();state.liveProjectId="A";state.liveProjectRevision=2;state.activeDialog = .a61_batch_add
        var calls:[(String,[String:String])]=[];state.liveCommandHandler={calls.append(($0,$1))}
        StructuredDialogView(state:state,spec:spec).confirmPrimary()
        XCTAssertNil(state.activeDialog);XCTAssertEqual(calls.count,1)
        XCTAssertEqual(calls.first?.0,"queue.add");XCTAssertEqual(calls.first?.1,["projectId":"A","revision":"2"])
    }

    func testScopedStaticDialogLabelsTranslateAndDynamicValuesArePreserved() throws {
        let old=StudioRenderEnvironment.isSnapshotMode;StudioRenderEnvironment.isSnapshotMode=false
        defer { StudioRenderEnvironment.isSnapshotMode=old }
        let state=StudioUIState();state.language = .en
        for spec in DialogFixtures.structured where spec.id != .a39_model_download {
            let view=StructuredDialogView(state:state,spec:spec)
            for literal in [spec.title,spec.body,spec.primary,spec.secondary]+spec.fields.map(\.label) {
                // ASCII terms such as DSP/True Peak are already English.
                if literal.unicodeScalars.contains(where: { $0.value > 127 && $0.properties.isAlphabetic }) {
                    XCTAssertNotEqual(view.displayText(literal),literal,literal)
                }
            }
        }
        for literal in ["Tác vụ đang được giữ an toàn. Tiếp tục sẽ chạy lại từ đầu bằng DSP hiện tại.","Chưa có thông tin giấy phép.","Không có","Sắp xếp","Đã lưu","Thông số track","Kiểm tra an toàn đầu ra luôn bật","Bù loudness khi nghe A/B"] {
            XCTAssertNotEqual(StudioStrings.t(literal,language:.en),literal)
            XCTAssertEqual(StudioStrings.t(literal,language:.vi),literal)
        }
        let value="Bài hát null.wav"
        XCTAssertTrue(String(format:StudioStrings.t("Vai trò: %@ · Gain: %@ · Vấn đề: %@",language:.en),value,"-3 dB",value).contains(value))
    }
}
