import AppKit
import SwiftUI
import StudioDesignSystem
import StudioBackend
import StudioFixtures
import StudioScreens

@MainActor final class Delegate:NSObject,NSApplicationDelegate {
    let state=StudioUIState()
    var database:DatabaseStore?
    var bridge:AudioEngineBridge?
    var router:IPCCommandRouter?
    var window:NSWindow?
    var revision=0
    var calls=0
    func emit(_ value:[String:Any]) {
        let data=try! JSONSerialization.data(withJSONObject:value,options:[.sortedKeys]);FileHandle.standardOutput.write(data);FileHandle.standardOutput.write(Data([10]))
    }
    func applicationDidFinishLaunching(_ note:Notification) { Task { do { try await run() } catch { emit(["error":error.localizedDescription]);NSApp.terminate(nil) } } }
    func run() async throws {
        let root=URL(fileURLWithPath:"/private/tmp/automix-f1f4-20261218/ui-data")
        let db=try DatabaseStore(dbURL:root.appendingPathComponent("studio.sqlite"));database=db
        let routing=try IPCCommandRouter(db:db,backupDirectory:root.appendingPathComponent("backups"));router=routing
        let worker=AudioEngineBridge(db:db);bridge=worker;await worker.registerHandlers(on:routing)
        let created=await routing.dispatch(IPCRequestEnvelope(command:"project.create",projectId:"F3",idempotencyKey:"create",jsonPayload:["name":.string("F3 QA"),"type":.string("multitrack")]))
        guard created.ok else { throw CocoaError(.coderInvalidValue) }
        await routing.securityStore.attachDatabase(db)
        let locator=await routing.securityStore.registerURL(URL(fileURLWithPath:"/private/tmp/automix-f1f4-20261218/ui-source.wav"))
        let imported=await routing.dispatch(IPCRequestEnvelope(command:"asset.import",projectId:"F3",expectedRevision:0,idempotencyKey:"import",jsonPayload:["fileTokens":.array([.string(locator)])]))
        guard imported.ok else { emit(["importError":imported.error?.messageKey ?? ""]);throw CocoaError(.fileReadCorruptFile) }
        let files=try JSONValue.decode(Data(imported.result!["filesJson"]!.utf8))
        let trackID=files.array!.first!["trackId"]!.string!
        revision=Int(imported.result?["revision"] ?? "")!
        try await db.execute("UPDATE tracks SET document=json_set(document,'$.offsetFrames',960000) WHERE id=?",params:[.text(trackID)])
        let effect=await routing.dispatch(IPCRequestEnvelope(command:"effect.setMode",projectId:"F3",expectedRevision:revision,idempotencyKey:"gain",jsonPayload:["effectId":.string(trackID+"::gain"),"mode":.string("manual")]))
        guard effect.ok else { emit(["effectError":effect.error?.messageKey ?? ""]);throw CocoaError(.coderInvalidValue) }
        revision=Int(effect.result?["revision"] ?? "")!
        StudioRenderEnvironment.isSnapshotMode=false
        try state.hydrateLiveProject(id:"F3",name:"F3 QA",graphJSON:try await db.projectArchive(projectID:"F3").json())
        state.liveSelectedTrackID=trackID;state.liveSelectedEffectID=effect.result?["effectId"];state.activeDialog = .a128_automation_point
        state.liveCommandHandler={ [weak self] command,payload in
            guard command=="automation.savePoint",let self else { return }
            self.calls+=1
            Task { @MainActor in
                let point:JSONValue = .object(["frame":.integer(Int64(payload["frame"]!)!),"value":.number(Double(payload["value"]!)!),"locked":.bool(payload["locked"]=="true")])
                let req=IPCRequestEnvelope(command:"automation.edit",projectId:"F3",expectedRevision:self.revision,idempotencyKey:UUID().uuidString,jsonPayload:["laneId":.string("qa-lane"),"operation":.string("add"),"point":point])
                let context=NativeAutomationEditContext(projectID:"F3",expectedRevision:self.revision,effectID:self.state.liveSelectedEffectID!,targetParam:"gain.db")
                let response=await routing.dispatchAutomationFromNative(req,context:context)
                self.emit(["saved":response.ok,"frame":payload["frame"] ?? "","calls":self.calls,"error":response.error?.messageKey ?? ""])
                do {
                    let reopened=try DatabaseStore(dbURL:root.appendingPathComponent("studio.sqlite"))
                    let rows=try await reopened.query("SELECT document FROM automation WHERE id='qa-lane'")
                    if case .text(let raw)=rows.first?.first { self.emit(["reopenedAutomation":raw]) }
                    let fk=try await reopened.query("PRAGMA foreign_key_check");self.emit(["foreignKeyErrors":fk.count])
                } catch { self.emit(["reopenError":error.localizedDescription]) }
            }
        }
        let host=NSHostingView(rootView:CustomDialogsPartB(state:state,artboard:.a128_automation_point).frame(width:1100,height:700))
        let win=NSWindow(contentRect:NSRect(x:100,y:100,width:1100,height:700),styleMask:[.titled,.closable],backing:.buffered,defer:false)
        win.title="AutoMix F3 QA";win.contentView=host;win.makeKeyAndOrderFront(nil);window=win;NSApp.activate(ignoringOtherApps:true)
        emit(["ready":true,"duration":state.liveProjectDurationSec,"pid":ProcessInfo.processInfo.processIdentifier,"db":root.appendingPathComponent("studio.sqlite").path])
    }
}
@main struct Main { @MainActor static func main() { let app=NSApplication.shared,delegate=Delegate();app.delegate=delegate;app.run() } }
