import Foundation
import XCTest
import StudioDesignSystem
@testable import StudioFixtures
@testable import StudioScreens

@MainActor
final class RoutingDraftRecoveryTests: XCTestCase {
    typealias Graph = [String: [[String: Any]]]
    func graph(_ id: String = "A", revision: Int = 5) -> Graph {
        ["projects":[["id":id,"revision":revision,"name":id]],"assets":[],
         "tracks":[["id":"t1","project_id":id,"bus_id":"master","document":"{}"],
                   ["id":"t2","project_id":id,"bus_id":"master","document":"{}"]],
         "buses":[["id":"master","project_id":id,"parent_id":NSNull(),"document":"{}"],
                  ["id":"g1","project_id":id,"parent_id":"master","document":"{}"],
                  ["id":"g2","project_id":id,"parent_id":"master","document":"{}"]],
         "routing_edges":[["id":"e1","project_id":id,"document":#"{"id":"e1","sourceId":"t1","destId":"g1","enabled":true}"#],
                          ["id":"e2","project_id":id,"document":#"{"id":"e2","sourceId":"t2","destId":"g1","enabled":false}"#]]]
    }
    func hydrate(_ state: StudioUIState, _ value: Graph, id: String = "A", reset: Bool = false) throws {
        let data=try JSONSerialization.data(withJSONObject:value,options:.sortedKeys)
        try state.hydrateLiveProject(id:id,name:id,graphJSON:String(decoding:data,as:UTF8.self),resetPresentation:reset)
    }
    func state() throws -> StudioUIState {
        let state=StudioUIState();try hydrate(state,graph(),reset:true);return state
    }
    @discardableResult func retain(_ state: StudioUIState, destinations: [String:String], enabled: [String:Bool] = [:], end: Bool = true) -> LiveRoutingSave {
        state.liveRoutingDestinations=destinations;state.liveRoutingEnabled=enabled
        let operations=destinations.map { LiveRoutingOperation(command:"track.setRouting",payload:["trackId":$0.key,"groupBusId":$0.value]) }
        let save=LiveRoutingSave(projectID:state.liveProjectId!,revision:state.liveProjectRevision,destinations:destinations,enabled:enabled,operations:operations)
        XCTAssertTrue(state.beginRoutingSave(save))
        if end { state.recordRoutingCompletion(save,completed:0);state.endRoutingSave(save) }
        return save
    }
    func testMixedDraftPrunesMissingIDsAndCommittedValuesOnceAcrossReopen() throws {
        let s=try state()
        let original=retain(s,destinations:["t1":"g1","t2":"g2","gone":"g1"],enabled:["e1":false,"e2":true,"gone":true])
        var next=graph(revision:6)
        next["tracks"]?.removeAll{$0["id"] as? String == "t1"}
        next["routing_edges"] = []
        s.toastMessage="Another operation";let owner=s.beginToastOperation()
        try hydrate(s,next)
        XCTAssertEqual(s.liveRoutingDestinations,["t2":"g2"]);XCTAssertTrue(s.liveRoutingEnabled.isEmpty)
        XCTAssertNotNil(s.liveRoutingDraftWarning);XCTAssertEqual(s.toastMessage,"Another operation");XCTAssertTrue(s.ownsToastOperation(owner))
        let cached=try XCTUnwrap(s.routingDrafts["A"])
        XCTAssertEqual(cached.id,original.id);XCTAssertEqual(cached.operations,original.operations)
        for _ in 0..<3 {try hydrate(s,next);XCTAssertEqual(s.routingDrafts["A"],cached)}
        s.clearLiveProject();try hydrate(s,next,reset:true)
        XCTAssertEqual(s.liveRoutingDestinations,["t2":"g2"]);XCTAssertNotNil(s.liveRoutingDraftWarning)
    }
    func testMissingBusDropsOnlyItsDraftAndDoesNotRemapActualTrack() throws {
        let s=try state();retain(s,destinations:["t1":"g2","t2":"g1"])
        var next=graph(revision:6);next["buses"]?.removeAll{$0["id"] as? String == "g2"}
        try hydrate(s,next)
        XCTAssertEqual(s.liveRoutingDestinations,["t2":"g1"])
        XCTAssertEqual(s.liveRoutingNodes.first{$0.id=="t1"}?.destination,"master")
        XCTAssertNotNil(s.liveRoutingDraftWarning)
        var raw:String?;s.liveCommandHandler={_,p in raw=p["saveJson"]};LiveRoutingRows.save(s)
        let retry=try JSONDecoder().decode(LiveRoutingSave.self,from:Data(try XCTUnwrap(raw).utf8))
        XCTAssertEqual(retry.operations,[.init(command:"track.setRouting",payload:["trackId":"t2","groupBusId":"g1"])])
        XCTAssertEqual(retry.revision,6)
    }
    func testNewestUIValuesAndExplicitRevertSurviveRefreshAndProjectClear() throws {
        let s=try state();retain(s,destinations:["t1":"g1","t2":"g1"])
        s.liveRoutingDestinations=["t1":"g2","t2":"master"]
        try hydrate(s,graph(revision:6))
        XCTAssertEqual(s.liveRoutingDestinations,["t1":"g2"])
        s.liveRoutingDestinations["t1"]="g1"
        s.clearLiveProject();try hydrate(s,graph(revision:6),reset:true)
        XCTAssertEqual(s.liveRoutingDestinations,["t1":"g1"]);XCTAssertNil(s.liveRoutingDraftWarning)
    }
    func testCompletionAcknowledgesOnlyOriginalValuesAndPreservesNewerEdits() throws {
        let s=try state();let batch=retain(s,destinations:["t1":"g1","t2":"g1"],end:false)
        s.liveRoutingDestinations["t1"]="g2"
        s.recordRoutingCompletion(batch,completed:batch.operations.count)
        XCTAssertEqual(s.liveRoutingSave,batch)
        XCTAssertEqual(s.routingDrafts["A"]?.destinations,["t1":"g2"])
        s.endRoutingSave(batch)
        var next=graph(revision:7)
        for i in next["tracks"]!.indices {next["tracks"]![i]["bus_id"]="g1"}
        try hydrate(s,next)
        XCTAssertEqual(s.liveRoutingDestinations,["t1":"g2"])
    }
    func testOldCompletionCannotClearNewBatchOrAnotherProject() throws {
        let s=try state();let old=retain(s,destinations:["t1":"g1"])
        let newer=retain(s,destinations:["t1":"g2"],end:false)
        s.recordRoutingCompletion(old,completed:old.operations.count);s.endRoutingSave(old)
        XCTAssertEqual(s.liveRoutingSave,newer);XCTAssertEqual(s.routingDrafts["A"],newer)
        s.clearLiveProject();try hydrate(s,graph("B",revision:0),id:"B",reset:true)
        let b=retain(s,destinations:["t2":"g1"],end:false)
        s.recordRoutingCompletion(newer,completed:newer.operations.count);s.endRoutingSave(newer)
        XCTAssertEqual(s.liveProjectId,"B");XCTAssertEqual(s.liveRoutingSave,b)
        XCTAssertEqual(s.routingDrafts["B"],b);XCTAssertEqual(s.liveRoutingDestinations,["t2":"g1"])
    }
    func testInvalidIncompleteCrossProjectAndStaleGraphsLeaveDraftUntouched() throws {
        let s=try state();retain(s,destinations:["t1":"g2"])
        let cached=s.routingDrafts["A"], visible=s.liveProjectGraphJSON
        var missing=graph(revision:6);missing.removeValue(forKey:"routing_edges")
        var foreign=graph(revision:6);foreign["tracks"]![0]["project_id"]="B"
        var broken=graph(revision:6);broken["tracks"]![0]["bus_id"]="missing"
        var cycle=graph(revision:6);cycle["buses"]![1]["parent_id"]="g2";cycle["buses"]![2]["parent_id"]="g1"
        for value in [missing,foreign,broken,cycle,graph(revision:4)] {
            XCTAssertThrowsError(try hydrate(s,value))
            XCTAssertEqual(s.routingDrafts["A"],cached);XCTAssertEqual(s.liveProjectGraphJSON,visible)
            XCTAssertEqual(s.liveRoutingDestinations,["t1":"g2"]);XCTAssertNil(s.liveRoutingDraftWarning)
        }
        XCTAssertThrowsError(try s.hydrateLiveProject(id:"A",name:"A",graphJSON:"not-json",resetPresentation:false))
        XCTAssertEqual(s.routingDrafts["A"],cached)
    }
    func testCommittedValuesDoNotWarnAndNoGeneralDraftPersistenceIsAdded() throws {
        let s=try state();retain(s,destinations:["t1":"g1"],enabled:["e1":false])
        var next=graph(revision:7);next["tracks"]![0]["bus_id"]="g1"
        next["routing_edges"]![0]["document"]=#"{"id":"e1","sourceId":"t1","destId":"g1","enabled":false}"#
        try hydrate(s,next)
        XCTAssertTrue(s.liveRoutingDestinations.isEmpty);XCTAssertTrue(s.liveRoutingEnabled.isEmpty)
        XCTAssertNil(s.routingDrafts["A"]);XCTAssertNil(s.liveRoutingDraftWarning)
        s.liveRoutingDestinations["t1"]="g2"
        try hydrate(s,next)
        XCTAssertTrue(s.liveRoutingDestinations.isEmpty,"No new auto-persistence for ordinary unsaved edits")
    }
    func testAllPrunedDraftCanAcknowledgeWithZeroCommandsAndWarningIsLocalized() throws {
        let s=try state();retain(s,destinations:["gone":"g1"],enabled:["gone":true])
        s.toastMessage="Keep this toast";let owner=s.beginToastOperation()
        try hydrate(s,graph(revision:6))
        XCTAssertNil(s.routingDrafts["A"]);XCTAssertTrue(s.liveRoutingDestinations.isEmpty);XCTAssertTrue(s.liveRoutingEnabled.isEmpty)
        XCTAssertTrue(s.liveRoutingDraftWarning?.contains("Đã bỏ") == true)
        s.language = .en;XCTAssertTrue(s.liveRoutingDraftWarning?.contains("Other valid changes were retained") == true)
        XCTAssertEqual(s.toastMessage,"Keep this toast");XCTAssertTrue(s.ownsToastOperation(owner))
        s.clearLiveProject();try hydrate(s,graph("B",revision:0),id:"B",reset:true)
        XCTAssertNil(s.liveRoutingDraftWarning)
        s.clearLiveProject();try hydrate(s,graph(revision:6),reset:true)
        XCTAssertNotNil(s.liveRoutingDraftWarning)
        var raw:String?;s.liveCommandHandler={_,p in raw=p["saveJson"]};LiveRoutingRows.save(s)
        let empty=try JSONDecoder().decode(LiveRoutingSave.self,from:Data(try XCTUnwrap(raw).utf8))
        XCTAssertTrue(empty.operations.isEmpty)
        s.recordRoutingCompletion(empty,completed:0);s.endRoutingSave(empty)
        XCTAssertNil(s.routingDrafts["A"]);XCTAssertNil(s.liveRoutingDraftWarning)
    }
    func testExistingLockedAndCycleGuardsStillKeepPendingChanges() throws {
        let s=try state();retain(s,destinations:["t1":"g2"],enabled:["e2":true])
        var next=graph(revision:6)
        next["routing_edges"]![1]["document"]=#"{"id":"e2","sourceId":"t2","destId":"g1","enabled":false,"locked":true}"#
        try hydrate(s,next)
        var calls=0;s.liveCommandHandler={_,_ in calls += 1};LiveRoutingRows.save(s)
        XCTAssertEqual(calls,0);XCTAssertEqual(s.liveRoutingEnabled["e2"],true);XCTAssertNil(s.liveRoutingDraftWarning)
        let cycleState=try state();retain(cycleState,destinations:["t1":"g1"])
        var cycleGraph=graph(revision:6)
        cycleGraph["routing_edges"] = [["id":"reverse","project_id":"A","document":#"{"id":"reverse","sourceId":"g1","destId":"t1","enabled":true}"#]]
        try hydrate(cycleState,cycleGraph)
        cycleState.liveCommandHandler={_,_ in calls += 1};LiveRoutingRows.save(cycleState)
        XCTAssertEqual(calls,0);XCTAssertEqual(cycleState.liveRoutingDestinations,["t1":"g1"])
        XCTAssertNil(cycleState.liveRoutingDraftWarning)
    }
    func testLaterHydrationFailureDoesNotPruneCachedDraft() throws {
        let s=try state();retain(s,destinations:["t1":"g1","gone":"g1"])
        let cached=s.routingDrafts["A"]
        var invalid=graph(revision:6)
        invalid["projects"]![0]["document"]=#"{"intent":{"goals":{"vocal":999}}}"#
        XCTAssertThrowsError(try hydrate(s,invalid,reset:true))
        XCTAssertEqual(s.routingDrafts["A"],cached)
        XCTAssertNil(s.liveRoutingDraftWarning)
        try hydrate(s,graph(revision:6),reset:true)
        XCTAssertEqual(s.liveRoutingDestinations,["t1":"g1"])
        XCTAssertNotNil(s.liveRoutingDraftWarning)
    }

}

@MainActor
final class FollowupRoutingAndNoticeTests: XCTestCase {
    func testBackgroundReadsPreservePendingMutationNotice() {
        let s = StudioUIState()
        let mutation = s.toastOperation(for: "project.save")
        for command in ["preset.list", "version.list", "queue.list", "model.list", "plugin.ui.detail", "project.inspect"] {
            XCTAssertEqual(s.toastOperation(for: command), mutation)
        }
        s.showError("project.saveFailed", owner: mutation)
        XCTAssertNotNil(s.toastMessage)
        let previous = s.toastMessage
        let next = s.toastOperation(for: "track.setGain")
        XCTAssertNotEqual(next, mutation)
        s.showError("version.listFailed", owner: mutation)
        XCTAssertEqual(s.toastMessage, previous)
    }
    func testLegacyEdgesHydrateCanonicalizeAndRetainDraft() throws {
        let helper = RoutingDraftRecoveryTests()
        let s = try helper.state()
        helper.retain(s, destinations: ["t2":"g2"], enabled: ["e1": false])
        var graph = helper.graph(revision: 6)
        graph["routing_edges"]![0]["document"] = #"{"id":"e1","src":"t1","dst":"g1","enabled":true,"locked":false}"#
        try helper.hydrate(s, graph)
        XCTAssertEqual(s.liveRoutingEnabled, ["e1": false])
        XCTAssertNil(s.liveRoutingDraftWarning)
        let edge = try XCTUnwrap(s.liveRoutingEdges.first { $0.id == "e1" })
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(edge.json.utf8)) as? [String: Any])
        XCTAssertEqual(json["sourceId"] as? String, "t1")
        XCTAssertEqual(json["destId"] as? String, "g1")
        XCTAssertNil(json["src"]); XCTAssertNil(json["locked"])
        XCTAssertEqual(Set(json.keys), Set(["id","sourceId","destId","type","gainDb","prePost","enabled"]))
    }
    func testExistingFootersDispatchSaveUndoAndPresetImport() {
        let s = StudioUIState(); var commands: [String] = []
        s.liveCommandHandler = { command, _ in commands.append(command) }
        DetailPageView.performPrimary(.a127_effect_locks, state: s)
        DetailPageView.performSecondary(.a129_routing_editor, state: s)
        DetailPageView.performSecondary(.a133_presets, state: s)
        XCTAssertEqual(commands, ["project.save", "preset.import"])
    }
}
