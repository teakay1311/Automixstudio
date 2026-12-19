import Foundation
import AppKit
import SwiftUI
import StudioDesignSystem
import StudioFixtures
@testable import StudioScreens
@testable import StudioBackend

@MainActor final class MountedEditor {
    var current: EffectEditorView?
    var window: NSWindow!
    init(state: StudioUIState, artboard: ArtboardID) {
        var editor = EffectEditorView(state: state, spec: EffectFixtures.byID[artboard]!)
        editor.onHydrateForTesting = { [weak self] in self?.current = $0 }
        let hosting = NSHostingView(rootView: editor.frame(width: 1440, height: 900))
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1440, height: 900), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false; window.contentView = hosting; window.orderBack(nil)
        pump()
        precondition(current != nil, "View did not mount")
    }
    func pump() { window.contentView?.layoutSubtreeIfNeeded(); RunLoop.current.run(until: Date().addingTimeInterval(0.05)) }
    func close() { window.close() }
}

@main struct IndependentReview {
    @MainActor static func main() async throws {
        StudioRenderEnvironment.isSnapshotMode = false
        let root = URL(fileURLWithPath: "/private/tmp/automix-legacy-save-review-20261219/probe-qa-\(UUID().uuidString)")
        let db = try DatabaseStore(dbURL: root.appendingPathComponent("studio.sqlite"))
        let router = try IPCCommandRouter(db: db, backupDirectory: root.appendingPathComponent("backups"))
        let bridge = AudioEngineBridge(db: db); await bridge.registerHandlers(on: router)
        let created = await router.dispatch(IPCRequestEnvelope(command: "project.create", projectId: "A", idempotencyKey: UUID().uuidString, jsonPayload: ["name": .string("Independent QA"), "type": .string("multitrack")]))
        precondition(created.ok)
        try await db.execute("INSERT INTO buses VALUES('master','A',NULL,'{\"kind\":\"master\"}')")
        for id in ["target", "key", "next", "null"] { try await db.execute("INSERT INTO buses VALUES(?,'A','master','{\"kind\":\"group\"}')", params: [.text(id)]) }
        var revision = 0
        var cases: [[String: Any]] = []
        for (kind, artboard) in [("offset_phase", ArtboardID.a87_phase), ("parallel_compression", .a90_parallel)] {
            let sourceKey = kind + ".source"
            let baseline: [String: JSONValue] = kind == "offset_phase"
                ? [sourceKey: .string("key"), kind + ".offsetFrames": .number(34.3456789), kind + ".autoAlign": .bool(false), kind + ".polarity": .string("invert_left")]
                : [sourceKey: .string("key"), kind + ".dryWet": .number(23.456789), kind + ".knee": .number(4.123456789), kind + ".makeup": .number(-2.3456789)]
            for storage in ["legacy", "mixed", "modern"] {
                for action in ["noop", "none", "literal-null", "next"] {
                    var doc: [String: JSONValue] = ["id": .string("fx"), "type": .string(kind), "mode": .string("manual"), "locked": .bool(false)]
                    if storage == "modern" { doc["params"] = .object(baseline) }
                    else {
                        doc["paramsJson"] = .string(try CanonicalJSON.serialize(JSONValue.object(baseline).foundation))
                        if storage == "mixed" { doc["params"] = .object([kind == "offset_phase" ? kind + ".autoAlign" : kind + ".dryWet": baseline[kind == "offset_phase" ? kind + ".autoAlign" : kind + ".dryWet"]!]) }
                    }
                    try await db.execute("DELETE FROM effects WHERE project_id='A'")
                    try await db.execute("INSERT INTO effects VALUES('fx','A',NULL,'target',?)", params: [.text(try CanonicalJSON.serialize(JSONValue.object(doc).foundation))])
                    let state = StudioUIState()
                    try state.hydrateLiveProject(id: "A", name: "QA", graphJSON: await db.projectArchive(projectID: "A").json())
                    state.liveSelectedEffectID = "fx"; state.currentRoute = .effectEditor(artboard, masterBusID: "target")
                    var commands: [(String, [String: String])] = []
                    state.liveCommandHandler = { commands.append(($0, $1)) }
                    let mounted = MountedEditor(state: state, artboard: artboard)
                    let sourceControl = EffectFixtures.byID[artboard]!.controls.first { StudioRegistryStore.shared.dspParameter(forArtboardID: artboard, label: $0.label)?.entry.id == sourceKey }!
                    var expected = baseline
                    if action != "noop" {
                        let label = action == "none" ? "Không có" : action == "literal-null" ? "null [null]" : "next [next]"
                        mounted.current!.selectSource(label, for: sourceControl)
                        expected[sourceKey] = action == "none" ? .null : .string(action == "literal-null" ? "null" : "next")
                    }
                    state.language = .en; mounted.pump(); state.language = .vi; mounted.pump()
                    mounted.current!.saveParameters(); mounted.close()
                    precondition(commands.count == 1 && commands[0].0 == "effect.setParams")
                    let patch = try JSONValue.decode(Data(commands[0].1["paramsJson"]!.utf8))
                    precondition(patch.object!.count == (action == "noop" ? 0 : 1))
                    let request = IPCRequestEnvelope(command: "effect.setParams", projectId: "A", expectedRevision: revision, idempotencyKey: UUID().uuidString, jsonPayload: ["effectId": .string("fx"), "params": patch])
                    let saved = await router.dispatch(request)
                    precondition(saved.ok, saved.error?.messageKey ?? "Unknown Save failure")
                    revision = Int(saved.result!["revision"]!)!
                    let replay = await router.dispatch(request); precondition(replay.ok && replay.result == saved.result)
                    let rows = try await db.query("SELECT document FROM effects WHERE id='fx'")
                    guard case .text(let raw) = rows[0][0] else { fatalError("Missing effect") }
                    let result = try JSONValue.decode(Data(raw.utf8))
                    precondition(result["params"] == .object(expected) && result["paramsJson"] == nil)
                    precondition(result["id"] == doc["id"] && result["mode"] == doc["mode"] && result["locked"] == doc["locked"])
                    let reread = try NativeEffectState.read(result, repoRoot: RegistryLoader.locateRepoRoot())
                    precondition(reread["params"] == .object(expected))
                    try RoutingGraph.validateDSPBindings(archive: await db.projectArchive(projectID: "A"))
                    cases.append(["effect": kind, "storage": storage, "action": action, "outgoingPatch": patch.foundation, "sourceAfter": expected[sourceKey]!.foundation, "untouchedTypedParamsPreserved": true, "replayWithoutExtraRevision": true])
                }
            }
        }
        // The extracted Save action still receives the permission flags used by the existing button.
        var related: [[String: Any]] = []
        for (artboard, group) in [(ArtboardID.a13_pitch_timing, "pitch"), (.a88_timing, "timing")] {
            for unlocked in [false, true] {
                let state = StudioUIState(); state.liveProjectId = "A"; state.liveSelectedTrackID = "track"
                state.currentRoute = .effectEditor(artboard)
                state.liveSelectionStartSec = 0; state.liveSelectionEndSec = 1
                var commands: [(String, [String: String])] = []; state.liveCommandHandler = { commands.append(($0, $1)) }
                let mounted = MountedEditor(state: state, artboard: artboard)
                let permissionControl = EffectFixtures.byID[artboard]!.controls.first { $0.kind == .toggle && (artboard == .a13_pitch_timing ? EffectParamCodec.foldVietnamese($0.label).contains("pitch") : EffectParamCodec.foldVietnamese($0.label).contains("bieu dien")) }!
                mounted.current!.setControlToggle(unlocked, for: permissionControl)
                mounted.current!.saveParameters(pitchUnlocked: unlocked, timingUnlocked: unlocked); mounted.close()
                // Before and after extraction, a locked Pitch form has no params and returns before dispatch.
                let expectsNoDispatch = artboard == .a13_pitch_timing && !unlocked
                let passed = expectsNoDispatch ? commands.isEmpty : (commands.last?.0 == "effect.setMode" && commands.last?.1["effectType"] == group && commands.last?.1["mode"] == (unlocked ? "manual" : "off"))
                related.append(["artboard": artboard.rawValue, "permission": unlocked, "resultMode": commands.last?.1["mode"] ?? "missing", "passed": passed, "toast": state.toastMessage ?? "", "expectedNoDispatch": expectsNoDispatch, "commands": commands.map { ["command": $0.0, "payload": $0.1] as [String: Any] }])
            }
        }
        let integrity = try await db.query("PRAGMA integrity_check"), foreign = try await db.query("PRAGMA foreign_key_check")
        precondition(integrity == [[.text("ok")]] && foreign.isEmpty)
        let output: [String: Any] = ["cases": cases, "relatedSaveActions": related, "sourceCasesPassed": cases.count, "relatedActionsPassed": related.filter { $0["passed"] as? Bool == true }.count, "integrity": "ok", "foreignKeyCount": 0, "qaDatabase": root.appendingPathComponent("studio.sqlite").path]
        try JSONSerialization.data(withJSONObject: output, options: [.prettyPrinted, .sortedKeys]).write(to: URL(fileURLWithPath: "/private/tmp/automix-legacy-save-review-20261219/independent-probe.json"))
        precondition(related.allSatisfy { $0["passed"] as? Bool == true }, "Related permission action failed; see JSON")
        print("INDEPENDENT_REVIEW sourceSaveCases=\(cases.count) relatedPermissionActions=\(related.filter { $0["passed"] as? Bool == true }.count) integrity=ok FK=0 allPassed=true")
    }
}
