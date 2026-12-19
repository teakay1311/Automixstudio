import AppKit
import Foundation
import StudioBackend

@MainActor final class Delegate: NSObject, NSApplicationDelegate {
    var database: DatabaseStore?
    func applicationDidFinishLaunching(_ notification: Notification) {
        Task { @MainActor in
            do { try await run() }
            catch { emit(["error":error.localizedDescription]);NSApp.terminate(nil) }
        }
    }
    func emit(_ value:[String:Any]) {
        let data=try! JSONSerialization.data(withJSONObject:value,options:[.sortedKeys])
        FileHandle.standardOutput.write(data);FileHandle.standardOutput.write(Data([10]))
    }
    func scopes(_ store:SecurityBookmarkStore) -> Int {
        (Mirror(reflecting:store).children.first { $0.label=="scopedResources" }?.value as? [String:URL])?.count ?? -1
    }
    func run() async throws {
        let phase=CommandLine.arguments.last ?? "pick"
        let home=FileManager.default.homeDirectoryForCurrentUser
        let root=home.appendingPathComponent("M7QA")
        try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true)
        let db=try DatabaseStore(dbURL:root.appendingPathComponent("qa.sqlite"),repoRoot:Bundle.main.resourceURL!)
        database=db
        let store=SecurityBookmarkStore();if phase=="pick" { await store.attachDatabase(db) }
        emit(["phase":phase,"pid":ProcessInfo.processInfo.processIdentifier,"home":home.path,"startupScopes":scopes(store)])
        if phase=="pick" {
            let panel=NSSavePanel();panel.title="AutoMix M7 Export QA"
            panel.nameFieldStringValue="output.txt";panel.prompt="Save QA file"
            panel.directoryURL=URL(fileURLWithPath:"/private/tmp/automix-f1f4-20261218/m7-export-target")
            NSApp.activate(ignoringOtherApps:true)
            panel.begin { response in
                Task { @MainActor in
                    guard response == .OK,let url=panel.url else { self.emit(["cancelled":true]);NSApp.terminate(nil);return }
                    do {
                        try Data("Disposable M7 export destination.\n".utf8).write(to:url)
                        let first=await store.registerExportDestination(url),second=await store.registerExportDestination(url)
                        let hash=try CanonicalJSON.sha256Hex(fileAt:url)
                        try Data(first.utf8).write(to:root.appendingPathComponent("token"))
                        self.emit(["picked":url.path,"tokensDistinct":first != second,"scopesAfterDuplicate":self.scopes(store),"sourceHash":hash])
                        let other=try DatabaseStore(dbURL:root.appendingPathComponent("other.sqlite"),repoRoot:Bundle.main.resourceURL!)
                        await store.attachDatabase(other)
                        self.emit(["scopesAfterDatabaseChange":self.scopes(store)])
                        let staged=await store.stageReferenceURL(url)
                        await store.finishReferenceURL(staged,committed:false)
                        let cancelled=await store.resolveURL(token:staged)
                        var ephemeral:SecurityBookmarkStore?=SecurityBookmarkStore()
                        weak var weakStore=ephemeral
                        _=await ephemeral!.registerURL(url)
                        ephemeral=nil
                        await Task.yield()
                        self.emit(["cancelledReferenceResolved":cancelled != nil,"scopeAfterCancel":self.scopes(store),"ephemeralStoreReleased":weakStore == nil])
                    } catch { self.emit(["error":error.localizedDescription]) }
                    NSApp.terminate(nil)
                }
            }
        } else {
            let token=try String(contentsOf:root.appendingPathComponent("token"),encoding:.utf8)
            let rows=try await db.query("SELECT document FROM settings WHERE key='security.bookmarks'")
            guard case .text(let raw)=rows.first?.first else { throw CocoaError(.fileReadNoSuchFile) }
            let doc=try JSONValue.decode(Data(raw.utf8))
            let encoded=doc["exportDestinations"]?[token]?["bookmark"]?.string ?? ""
            var stale=false
            _=try URL(resolvingBookmarkData:Data(base64Encoded:encoded)!,options:.withSecurityScope,relativeTo:nil,bookmarkDataIsStale:&stale)
            await store.attachDatabase(db)
            guard let resolved=await store.resolveExportDestination(token:token,filename:"output.txt") else { throw CocoaError(.fileReadNoSuchFile) }
            let after=try await db.query("SELECT document FROM settings WHERE key='security.bookmarks'")
            var refreshedStale=false
            if case .text(let refreshed)=after.first?.first, let value=try JSONValue.decode(Data(refreshed.utf8))["exportDestinations"]?[token]?["bookmark"]?.string { _=try URL(resolvingBookmarkData:Data(base64Encoded:value)!,options:.withSecurityScope,relativeTo:nil,bookmarkDataIsStale:&refreshedStale) }
            emit(["oldBookmarkWasStale":stale,"bookmarkDocumentChanged":rows != after,"resolved":resolved.path,"refreshedBookmarkStale":refreshedStale,"sourceHash":try CanonicalJSON.sha256Hex(fileAt:resolved),"restoredScopes":scopes(store)])
            NSApp.terminate(nil)
        }
    }
}
@main struct Main {
    @MainActor static func main() {
        let app=NSApplication.shared,delegate=Delegate();app.delegate=delegate;app.run()
    }
}
