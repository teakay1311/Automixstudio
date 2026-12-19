import Foundation
import StudioDesignSystem
import StudioFixtures
@testable import StudioScreens
@testable import StudioBackend

@main struct LegacySourceProbe {
    @MainActor static func main() async throws {
        StudioRenderEnvironment.isSnapshotMode=false
        let root=URL(fileURLWithPath:"/private/tmp/automix-residual-review-20261219/legacy-source-matrix-qa-\(UUID().uuidString)")
        let db=try DatabaseStore(dbURL:root.appendingPathComponent("studio.sqlite"))
        let router=try IPCCommandRouter(db:db,backupDirectory:root.appendingPathComponent("backups"))
        let bridge=AudioEngineBridge(db:db);await bridge.registerHandlers(on:router)
        var observations:[[String:Any]]=[]
        for storage in ["legacy","mixed","modern"] {
        for (index,kind) in ["offset_phase","parallel_compression"].enumerated() {
            let pid="\(storage)-\(index)",master=pid+"-master",target=pid+"-target",source=pid+"-key",eid=pid+"-fx"
            let create=await router.dispatch(IPCRequestEnvelope(command:"project.create",projectId:pid,idempotencyKey:UUID().uuidString,jsonPayload:["name":.string(pid),"type":.string("multitrack")]))
            precondition(create.ok)
            try await db.execute("INSERT INTO buses VALUES(?,?,NULL,?)",params:[.text(master),.text(pid),.text("{\"kind\":\"master\"}")])
            for id in [target,source] { try await db.execute("INSERT INTO buses VALUES(?,?,?,?)",params:[.text(id),.text(pid),.text(master),.text("{\"kind\":\"group\"}")]) }
            let key=kind+".source"
            let legacyJSON=try CanonicalJSON.serialize([key:source])
            var fields:[String:JSONValue] = ["type":.string(kind),"mode":.string("manual")]
            if storage == "modern" { fields["params"] = .object([key:.string(source)]) }
            else {
                fields["paramsJson"] = .string(legacyJSON)
                if storage == "mixed" { fields["params"] = .object([kind == "offset_phase" ? kind+".offsetFrames" : kind+".dryWet":.integer(1)]) }
            }
            let doc:JSONValue = .object(fields)
            try await db.execute("INSERT INTO effects(id,project_id,target_track_id,target_bus_id,document) VALUES(?,?,NULL,?,?)",params:[.text(eid),.text(pid),.text(target),.text(try CanonicalJSON.serialize(doc.foundation))])
            let before=try NativeEffectState.read(doc,repoRoot:RegistryLoader.locateRepoRoot())["params"]?[key]
            let archive=try await db.projectArchive(projectID:pid)
            try RoutingGraph.validateDSPBindings(archive:archive)
            let state=StudioUIState();state.language = .en
            try state.hydrateLiveProject(id:pid,name:pid,graphJSON:archive.json())
            state.liveSelectedEffectID=eid
            let artboard:ArtboardID=kind == "offset_phase" ? .a87_phase : .a90_parallel
            state.currentRoute = .effectEditor(artboard,masterBusID:target)
            let view=EffectEditorView(state:state,spec:EffectFixtures.byID[artboard]!)
            let payload=view.buildGroupedParamsJSON().first(where:{$0.groupID==kind})!
            let patch=try JSONValue.decode(Data(payload.json.utf8))
            let save=await router.dispatch(IPCRequestEnvelope(command:"effect.setParams",projectId:pid,expectedRevision:0,idempotencyKey:UUID().uuidString,jsonPayload:["effectId":.string(eid),"params":patch]))
            let rows=try await db.query("SELECT document FROM effects WHERE id=?",params:[.text(eid)])
            guard case .text(let raw)=rows[0][0] else { fatalError("Missing effect") }
            let saved=try JSONValue.decode(Data(raw.utf8))
            let after=try NativeEffectState.read(saved,repoRoot:RegistryLoader.locateRepoRoot())["params"]?[key]
            observations.append(["storage":storage,"kind":kind,"before":before!.foundation,"hydratedParams":state.liveEffects.first!.params,"outgoingSource":patch[key]!.foundation,"saveOK":save.ok,"saveError":save.error?.messageKey ?? "","after":after!.foundation,"sourceBusStillExists":!(try await db.query("SELECT id FROM buses WHERE id=?",params:[.text(source)])).isEmpty])
        }
        }
        let integrity=try await db.query("PRAGMA integrity_check"),foreign=try await db.query("PRAGMA foreign_key_check")
        let output:[String:Any]=["cases":observations,"integrity":String(describing:integrity),"foreignKeyCount":foreign.count,"root":root.path]
        let data=try JSONSerialization.data(withJSONObject:output,options:[.prettyPrinted,.sortedKeys])
        try data.write(to:URL(fileURLWithPath:"/private/tmp/automix-residual-review-20261219/legacy-source-result.json"))
        print(String(decoding:data,as:UTF8.self))
        precondition(observations.allSatisfy{$0["saveOK"] as? Bool == true})
    }
}
