import AppKit
import Foundation
import StudioBackend
import StudioDesignSystem
import StudioFixtures
import UniformTypeIdentifiers

/// Only legacy revision fallback may need presentation preserved across a Save-only CAS bump.
private struct LegacySaveRenderContext {
    let projectRevision: Int64
    let versionRevision: Int64
    private let publication: [String: JSONValue]
    private let versionIdentity: [String: JSONValue]

    init?(graphJSON: String?, projectID: String, selectedVersionID: String?) {
        guard let selectedVersionID, let graphJSON,
              let graph = try? JSONValue.decode(Data(graphJSON.utf8)),
              let project = graph["projects"]?.array?.first, project["id"] == .string(projectID),
              let projectRevision = project["revision"]?.integer, projectRevision >= 0,
              let rawDocument = project["document"]?.string,
              let document = try? JSONValue.decode(Data(rawDocument.utf8)).object else { return nil }
        let current = document["currentVersionId"], invalidated = document["renderStale"]
        guard current == nil || current == .null || current == .string(selectedVersionID),
              invalidated == nil || invalidated == .null || (invalidated == .bool(false) && current?.string == nil),
              let selected = graph["render_versions"]?.array?.first(where: { $0["id"] == .string(selectedVersionID) && $0["project_id"] == .string(projectID) })?.object,
              let rawVersion = selected["document"]?.string,
              let version = try? JSONValue.decode(Data(rawVersion.utf8)),
              let versionRevision = version["version"]?["projectRevision"]?.integer, versionRevision >= 0 else { return nil }
        if let snapshot = selected["snapshot_hash"], snapshot != .null, snapshot.string == nil { return nil }
        self.projectRevision = projectRevision; self.versionRevision = versionRevision
        publication = document.filter { ["currentVersionId", "renderStale"].contains($0.key) }
        versionIdentity = selected.filter { ["id", "project_id", "snapshot_hash"].contains($0.key) }
    }

    func hasSameSource(as other: Self) -> Bool {
        publication == other.publication && versionIdentity == other.versionIdentity && versionRevision == other.versionRevision
    }
}

private final class MeterLifetime: @unchecked Sendable {
    private let lock = NSLock()
    private var task: Task<Void, Never>?
    func replace(_ next: Task<Void, Never>?) {
        let previous = lock.withLock { let old = task; task = next; return old }
        previous?.cancel()
    }
    func cancel() { replace(nil) }
}

/// Live macOS backend controller connecting `StudioUIState` to SQLite, `IPCCommandRouter` (144/144),
/// `AudioPlayerService`, `QueueManager`, `AudioEngineBridge`, `ModelManager`,
/// `ProcessingExportCoordinator`, and `PluginCoordinator`.
/// Strictly inactive when `StudioRenderEnvironment.isSnapshotMode == true` so 150/150 SVG snapshots stay 100% static.
@MainActor
@Observable
final class StudioBackendController {
    private(set) var isStarted = false
    private(set) var activeProjectId: String?
    private(set) var activeProjectRevision: Int = 0

    private var db: DatabaseStore?
    private var router: IPCCommandRouter?
    private var player: AudioPlayerService?
    private var resourceManager: ResourceManager?
    private var stateMachines: StateMachineEngine?
    private var queueManager: QueueManager?
    private var audioBridge: AudioEngineBridge?
    private var modelManager: ModelManager?
    private var processingCoordinator: ProcessingExportCoordinator?
    private var pluginCoordinator: PluginCoordinator?
    private var notificationEngine: NotificationEngine?
    private var meterTask: Task<Void, Never>?
    private var appSupportDir: URL?
    private var projectSelectionToken = UUID()
    private var previewToken = UUID()
    private var intentActionToken = UUID()
    private var exportPresentationToken = UUID()
    private var historyBusy=false
    private var pluginSettingsRevision: Int64 = 0
    private var pluginLogSelection = UUID()
    private var settingsTail: Task<Void, Never>?
    private var mutationTail: Task<Void, Never>?
    private var legacySaveFreshness: (selection: UUID, context: LegacySaveRenderContext)?
    private var applicationSettingsRevision = 0
    private var applicationSettingsDocument: JSONValue?
    private let meterLifetime = MeterLifetime()
    private let loudnessLifetime = MeterLifetime()
    private var loudnessTask: Task<Void, Never>?
    private var loudnessRequest: PlaybackLoudnessRequest?
    private var loudnessGeneration: UUID?
    private struct PendingRoleProcessing {
        let context: UUID
        let selection: UUID
        let project: String
        let intent: JSONValue
        let baseIntent: JSONValue
        let profile: String
        let revision: Int
    }
    private var pendingRoleProcessing: PendingRoleProcessing?
    deinit { meterLifetime.cancel(); loudnessLifetime.cancel() }

    private var pluginListGeneration=UUID()
    private var activePluginEditorSessionID: String?

    func start(binding state: StudioUIState) async {
        guard !StudioRenderEnvironment.isSnapshotMode, !isStarted else { return }
        do {
            let appSupport:URL
            #if DEBUG
            if let qaRoot=ProcessInfo.processInfo.environment["AUTOMIX_QA_ROOT"] {
                appSupport=URL(fileURLWithPath:qaRoot,isDirectory:true).appendingPathComponent("native-app",isDirectory:true)
            } else {
                appSupport=FileManager.default.urls(for:.applicationSupportDirectory,in:.userDomainMask).first!.appendingPathComponent("AutoMixStudio",isDirectory:true)
            }
            #else
            appSupport=FileManager.default.urls(for:.applicationSupportDirectory,in:.userDomainMask).first!.appendingPathComponent("AutoMixStudio",isDirectory:true)
            #endif
            try FileManager.default.createDirectory(at: appSupport, withIntermediateDirectories: true)
            self.appSupportDir = appSupport
            let dbURL = appSupport.appendingPathComponent("studio.sqlite")
            let backupsURL = appSupport.appendingPathComponent("backups", isDirectory: true)

            let legalURL=Bundle.main.resourceURL?.appendingPathComponent("Legal/THIRD_PARTY_NOTICES.md")
            state.liveCodeLicenseSummary=(legalURL.flatMap { try? String(contentsOf:$0,encoding:.utf8) }) ?? (try? String(contentsOf:RegistryLoader.locateRepoRoot().appendingPathComponent("THIRD_PARTY_NOTICES.md"),encoding:.utf8)) ?? ""
            let dbStore = try DatabaseStore(dbURL: dbURL)
            let ipcRouter = try IPCCommandRouter(db: dbStore, backupDirectory: backupsURL)
            await ipcRouter.securityStore.attachDatabase(dbStore)
            do { try await dbStore.recoverStorageMove() }
            catch { state.showError(error.localizedDescription) }
            let audioPlayer = AudioPlayerService()
            let resMgr = ResourceManager()
            let fsm = try StateMachineEngine()
            let qMgr = QueueManager(db: dbStore, resourceManager: resMgr, fsm: fsm)
            let bridge = AudioEngineBridge(db: dbStore)
            let proc = try ProcessingExportCoordinator(db: dbStore, bridge: bridge, resources: resMgr)
            let models = ModelManager(db: dbStore, bridge: bridge)
            let plugins = PluginCoordinator(db: dbStore, bridge: bridge)
            let notifEngine = NotificationEngine()

            await qMgr.registerPlaybackAndQueueHandlers(on: ipcRouter, player: audioPlayer)
            await bridge.registerHandlers(on: ipcRouter)
            await proc.registerHandlers(on: ipcRouter)
            await models.registerHandlers(on: ipcRouter)
            await plugins.registerHandlers(on: ipcRouter)
            await plugins.setOnScansBecameIdle { [weak proc] in
                await proc?.scheduleNextRender()
            }

            self.db = dbStore
            self.router = ipcRouter
            self.player = audioPlayer
            self.resourceManager = resMgr
            self.stateMachines = fsm
            self.queueManager = qMgr
            self.audioBridge = bridge
            self.modelManager = models
            self.processingCoordinator = proc
            self.pluginCoordinator = plugins
            self.notificationEngine = notifEngine
            self.isStarted = true

            audioPlayer.onDeviceChange = { [weak self, weak state] in
                guard let self, let state else { return }
                Task { @MainActor in
                    await self.emitAndPersistNotification(code: "DEVICE_DISCONNECTED", scopeKey: "audio-device", state: state)
                }
            }

            do {
                try await refreshApplicationSettings(state: state)
                _ = try? await ipcRouter.cacheManager.evictIfNeeded()
            } catch {
                state.toastMessage = state.t("Không đọc được thiết lập ứng dụng; dữ liệu dự án được giữ nguyên.")
            }
            await refreshProjects(state: state)
            if state.liveProjects.isEmpty {
                let created = await ipcRouter.dispatch(IPCRequestEnvelope(
                    command: "project.create",
                    idempotencyKey: UUID().uuidString,
                    jsonPayload: ["name": .string(state.selectedProjectName), "type": .string("beat_vocal")]
                ))
                guard created.ok, let id = created.result?["projectId"] else { throw CocoaError(.fileWriteUnknown) }
                await refreshProjects(state: state)
                await openProject(id: id, state: state)
            } else {
                let saved = try await dbStore.query("SELECT document FROM settings WHERE key='project.lastOpened'")
                let remembered: String? = if let row = saved.first, case .text(let json) = row[0], let object = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: String] { object["projectId"] } else { nil }
                let project = state.liveProjects.first { $0.id == remembered } ?? state.liveProjects[0]
                await openProject(id: project.id, state: state)
            }

            // Wire live callbacks (serialize project-mutating commands FIFO so multi-group saves & slider drags never race CAS revisions)
            state.liveCommandHandler = { [weak self, weak state] command, extraPayload in
                guard let self, let state else { return }
                let reviewedModel = (command == "model.install" || command == "model.remove") ? state.selectedModelRow : nil
                let isSerializedMutation = command.hasPrefix("effect.")
                    || command.hasPrefix("eq.")
                    || command.hasPrefix("automation.")
                    || command.hasPrefix("track.")
                    || command.hasPrefix("mixer.") || command == "routing.edit" || command == "routing.saveDraft"
                    || [
                        "project.save", "project.rename", "project.delete", "processing.start",
                        "edit.undo", "edit.redo",
                        "intent.apply", "reference.apply", "preset.apply", "version.restore",
                        "pitch.allow", "timing.allow",
                        "plugin.ui.setParams", "plugin.ui.setEffectMode", "plugin.ui.setLocks",
                        "plugin.ui.addEffect", "plugin.ui.replaceEffect", "plugin.ui.removeEffect",
                        "plugin.ui.reorderEffect", "plugin.ui.relink", "plugin.ui.resolveRequired",
                        "plugin.ui.setProjectPolicy", "plugin.setProjectPolicy",
                        "plugin.ui.editorOpen", "plugin.ui.editorClose",
                    ].contains(command)
                if isSerializedMutation {
                    let previous = self.mutationTail
                    let expectedSelection = self.projectSelectionToken
                    self.mutationTail = Task { @MainActor [weak self] in
                        await previous?.value
                        guard let self, self.projectSelectionToken == expectedSelection else { return }
                        await self.handleUICommand(command, extraPayload: extraPayload, state: state)
                    }
                } else {
                    // Register transport intent in click order, before scheduling
                    // a Task that could run after the next seek or region edit.
                    if self.handleTimelineEdit(command, payload: extraPayload, state: state) { return }
                    if self.isTransportRequest(command) {
                        guard let request = self.prepareTransport(command, payload: extraPayload, state: state) else { return }
                        Task { @MainActor in await self.dispatchTransport(request, state: state) }
                        return
                    }
                    Task { @MainActor in
                        await self.handleUICommand(command, extraPayload: extraPayload, state: state, reviewedModel: reviewedModel)
                    }
                }
            }
            state.onRequestImportAudio = { [weak self, weak state] in
                guard let state else { return }
                self?.presentImportAudioPanel(state: state)
            }
            state.onRequestExportAudio = { [weak self, weak state] in
                guard let state else { return }
                self?.presentExportAudioPanel(state: state)
            }
            state.onRequestExportDiagnostics = { [weak self, weak state] in
                guard let state else { return }
                self?.presentExportDiagnosticsPanel(state: state)
            }

            // Respect discoveryConsent (§1): only list already-catalogued plugins on launch (never auto-discover!)
            await refreshQueue(state:state)
            await refreshPluginSettings(state: state)
            await refreshPluginListOnly(state: state)
            await pollPluginBatchStatus(state: state)
            await handleUICommand("model.list", extraPayload: [:], state: state)
            await handleUICommand("runtime.check", extraPayload: [:], state: state)
            await refreshSystemMetricsAndNotifications(state: state)
            startMeterLoop(state: state)
        } catch {
            state.toastMessage = "Backend init error: \(error.localizedDescription)"
        }
    }

    private func startMeterLoop(state: StudioUIState) {
        meterTask?.cancel()
        meterTask = Task { @MainActor [weak self, weak state] in
            var nextQueuePoll = ContinuousClock.now
            while !Task.isCancelled {
                guard self != nil, state != nil else { return }
                let delay: UInt64 = state?.isPlaying == true ? 50_000_000 : 500_000_000
                do { try await Task.sleep(nanoseconds: delay) } catch { return }
                guard let state, !Task.isCancelled, let updated = await self?.updateMeter(state: state, nextQueuePoll: nextQueuePoll) else { return }
                nextQueuePoll = updated
            }
        }
        meterLifetime.replace(meterTask)
    }

    private func updateMeter(state: StudioUIState, nextQueuePoll: ContinuousClock.Instant) async -> ContinuousClock.Instant {
        var nextQueuePoll = nextQueuePoll
        if let player {
                let m = player.lastMeter
                if state.isPlaying != m.isPlaying { state.isPlaying = m.isPlaying }
                if state.livePlaybackTotalFrames != m.totalFrames { state.livePlaybackTotalFrames = m.totalFrames }
                if m.totalFrames > 0 {
                    let progress = min(1.0, max(0.0, Double(m.currentFrame) / Double(m.totalFrames)))
                    if state.livePlayheadProgress != progress { state.livePlayheadProgress = progress }
                    let curS = Double(m.currentFrame) / max(1.0, m.sampleRate)
                    let totS = Double(m.totalFrames) / max(1.0, m.sampleRate)
                    let label = "\(Self.formatMMSS(curS)) / \(Self.formatMMSS(totS))"
                    if state.liveTimeLabel != label { state.liveTimeLabel = label }
                }
                if state.liveMeterPeakDB != m.peakDB { state.liveMeterPeakDB = m.peakDB }
                if ContinuousClock.now >= nextQueuePoll {
                    nextQueuePoll = .now.advanced(by: .seconds(1))
                    let hasActiveJobs = state.queueJobs.contains {
                        !["completed", "partial", "failed", "cancelled", "succeeded"].contains($0.runtimeState ?? "")
                    }
                    if state.currentRoute == .queue || hasActiveJobs || state.pluginBatchStatus != .idle {
                        await self.refreshQueue(state:state)
                    }
                    if state.pluginBatchStatus != .idle {
                        await self.pollPluginBatchStatus(state: state)
                    }
                }
        }
        return nextQueuePoll
    }

    private func syncPlayback(_ state: StudioUIState) {
        guard let player else { return }
        let meter = player.lastMeter
        state.trackSoloStates = player.auditionTrackID.map { [$0: true] } ?? [:]
        state.abSelection = player.selectedStream.rawValue
        state.isTimeSynced = player.timeSyncEnabled
        state.isPlaying = meter.isPlaying
        state.livePlaybackTotalFrames = meter.totalFrames
        state.livePlayheadProgress = meter.totalFrames > 0 ? Double(meter.currentFrame) / Double(meter.totalFrames) : 0
        let rate = max(1, meter.sampleRate)
        state.liveTimeLabel = "\(Self.formatMMSS(Double(meter.currentFrame) / rate)) / \(Self.formatMMSS(Double(meter.totalFrames) / rate))"
        if loudnessGeneration != player.fileGeneration {
            loudnessLifetime.cancel()
            if let previous = loudnessRequest { player.cancelLoudnessMeasurement(previous) }
            loudnessGeneration = player.fileGeneration; loudnessRequest = nil
        }
        if let previous = loudnessRequest, !player.isCurrentLoudnessRequest(previous) {
            loudnessLifetime.cancel(); loudnessRequest = nil
        }
        if let bridge = audioBridge, let project = activeProjectId,
           let request = player.beginLoudnessMeasurement() {
            loudnessRequest = request
            let generation = player.fileGeneration, selection = projectSelectionToken
            let version = player.previewProjectID == nil ? state.liveSelectedVersionID : nil
            let resources = resourceManager
            let task = Task { @MainActor [weak self, weak state] in
                var acquired = false
                do {
                    if !request.isVerification, let resources {
                        while !acquired {
                            try Task.checkCancellation()
                            acquired = await resources.acquireHeavyJobSlot()
                            if !acquired { try await Task.sleep(for: .milliseconds(250)) }
                        }
                    }
                    if !request.isVerification, let resources, await resources.evaluatePressure() != .normal {
                        throw DatabaseError.invalidMutation("playback.resourcePressure")
                    }
                    let budgetGB = self?.applicationSettingsDocument?["performance"]?["budgetGB"]?.integer ?? 4
                    let budget = max(4, min(8, budgetGB)) * 1_073_741_824
                    let result = request.isVerification
                        ? await bridge.verifyPlaybackPair(request)
                        : try await bridge.measurePlaybackPair(request, projectID: project, versionID: version, memoryBudgetBytes: budget)
                    if acquired { await resources?.releaseHeavyJobSlot(); acquired = false }
                    try Task.checkCancellation()
                    guard let self, let state, self.projectSelectionToken == selection,
                          player.fileGeneration == generation else { player.cancelLoudnessMeasurement(request); return }
                    player.finishLoudnessMeasurement(request, result: result)
                    self.syncPlayback(state)
                } catch {
                    if acquired { await resources?.releaseHeavyJobSlot() }
                    if Task.isCancelled { player.cancelLoudnessMeasurement(request); return }
                    guard let self, let state, self.projectSelectionToken == selection,
                          player.fileGeneration == generation else { player.cancelLoudnessMeasurement(request); return }
                    player.finishLoudnessMeasurement(request, result: .unavailable)
                    self.syncPlayback(state)
                }
            }
            loudnessTask = task; loudnessLifetime.replace(task)
        }
        state.liveLoudnessStatus = player.loudnessStatus
        state.liveLoudnessReason = player.loudnessReason
    }

    private static func formatMMSS(_ sec: Double) -> String {
        let s = max(0, Int(sec.rounded()))
        return String(format: "%02d:%02d", s / 60, s % 60)
    }

    private var runtimeCheckGeneration = 0
    private var modelRefreshGeneration = 0

    private enum ModelRefresh { case updated, failed, superseded }

    @discardableResult
    private func refreshModels(_ router: IPCCommandRouter, state: StudioUIState,
                               owner: Int, selection: UUID) async -> ModelRefresh {
        modelRefreshGeneration += 1
        let generation = modelRefreshGeneration
        let resp = await router.dispatch(IPCRequestEnvelope(command: "model.list", jsonPayload: [:]))
        // An older response cannot replace newer rows or their refresh status.
        guard generation == modelRefreshGeneration else { return .superseded }
        guard resp.ok, let raw = resp.result?["modelsJson"],
              let rows = try? JSONDecoder().decode([[String: String]].self, from: Data(raw.utf8)) else {
            state.applyModelList(nil, notifyFailure: owner == state.modelNoticeOwner && selection == projectSelectionToken)
            return .failed
        }
        state.applyModelList(rows)
        if let project = activeProjectId, projectSelectionToken == selection {
            let verified = (try? await db?.snapshotPluginContextAndModels(projectID: project).hasVerifiedSeparationModel) ?? false
            guard generation == modelRefreshGeneration, projectSelectionToken == selection, activeProjectId == project else { return .superseded }
            state.liveHasSeparationModel = verified
        }
        return .updated
    }

    // A tab or panel change is not a playback source change.
    private func playContext(_ state: StudioUIState) -> @MainActor @Sendable () -> Bool {
        let selection = projectSelectionToken, project = activeProjectId, version = state.liveSelectedVersionID
        let track = state.liveTracks.first(where: { $0.id == state.liveSelectedTrackID }) ?? state.liveTracks.first
        let source = (track?.id, track?.assetId, track?.sha256, track?.path)
        return { [weak self, weak state, weak player] in
            guard let self, let state, let player, self.player === player,
                  self.projectSelectionToken == selection, self.activeProjectId == project,
                  state.liveSelectedVersionID == version else { return false }
            let current = state.liveTracks.first(where: { $0.id == state.liveSelectedTrackID }) ?? state.liveTracks.first
            return source == (current?.id, current?.assetId, current?.sha256, current?.path)
        }
    }

    func handleTimelineEdit(_ command: String, payload: [String: String], state: StudioUIState) -> Bool {
        guard command == "timeline.setSelection" || command == "timeline.clearSelection" else { return false }
        var range: ClosedRange<Int64>?
        if command == "timeline.setSelection" {
            let sr = Double(state.liveProjectSampleRate)
            // Preserve a present-but-invalid value; flatMap would silently reuse old bounds.
            let start = payload["startSec"].map(Double.init) ?? state.liveSelectionStartSec
            let finish = payload["endSec"].map(Double.init) ?? state.liveSelectionEndSec
            guard sr > 0, let s = start, let e = finish,
                  let first = Int64(exactly: (s * sr).rounded()), first >= 0,
                  let end = Int64(exactly: (e * sr).rounded()), end > first else {
                state.showError("playback.emptySelection"); return true
            }
            guard player != nil else { state.showError("playback.playFailed"); return true }
            range = first...end
        }
        previewToken = UUID()
        if player?.exitPreview() != nil { syncPlayback(state) }
        player?.setSelectionLoop(range)
        state.liveSelectionStartSec = range.map { Double($0.lowerBound) / Double(state.liveProjectSampleRate) }
        state.liveSelectionEndSec = range.map { Double($0.upperBound) / Double(state.liveProjectSampleRate) }
        return true
    }

    private func isTransportRequest(_ command: String) -> Bool {
        ["playback.play", "audio.retryPlayback", "playback.playSelection", "playback.seek", "playback.pause"].contains(command)
    }

    private func prepareTransport(_ command: String, payload: [String: String], state: StudioUIState) -> IPCRequestEnvelope? {
        guard let player else { return nil }
        if command == "playback.pause" {
            previewToken = UUID()
            let request = player.scopePause(IPCRequestEnvelope(command: command, jsonPayload: [:]),
                                            current: playContext(state))
            state.isPlaying = player.isPlaying
            return request
        }
        guard let project = activeProjectId else { return nil }
        if command == "playback.seek" {
            guard let frame = payload["frame"].flatMap(Int64.init), frame >= 0 else { return nil }
            previewToken = UUID()
            return player.scopeSeek(IPCRequestEnvelope(command: command, projectId: project,
                jsonPayload: ["frame": .integer(frame)]), current: playContext(state))
        }
        let track = state.liveTracks.first(where: { $0.id == state.liveSelectedTrackID }) ?? state.liveTracks.first
        guard let assetId = payload["assetId"] ?? track?.assetId, !assetId.isEmpty else {
            state.toastMessage = state.t("Chưa có nguồn âm thanh để phát.")
            return nil
        }
        var body: [String: JSONValue] = ["assetId": .string(assetId)]
        var selection: AudioPlayerService.PlaybackSelection?
        if command == "playback.playSelection",
           state.liveSelectionStartSec != nil || state.liveSelectionEndSec != nil {
            let rate = max(1, state.liveProjectSampleRate)
            guard let s = state.liveSelectionStartSec, let e = state.liveSelectionEndSec,
                  let start = Int64(exactly: (s * Double(rate)).rounded()), start >= 0,
                  let end = Int64(exactly: (e * Double(rate)).rounded()), end > start else {
                state.showError("playback.emptySelection")
                return nil
            }
            let candidate = AudioPlayerService.PlaybackSelection(frames: start...end, rate: rate)
            guard player.canPlaySelection(candidate) else {
                state.showError("playback.emptySelection")
                return nil
            }
            selection = candidate
        } else if let ff = payload["fromFrame"].flatMap(Int64.init), ff >= 0 {
            body["fromFrame"] = .integer(ff)
        }
        previewToken = UUID()
        return player.scopePlay(IPCRequestEnvelope(command: "playback.play", projectId: project, jsonPayload: body),
                                selection: selection, current: playContext(state))
    }

    private func dispatchTransport(_ request: IPCRequestEnvelope, state: StudioUIState) async {
        guard let router, let player, player.isCurrentPlayback(request) else { return }
        let resp = await router.dispatch(request)
        guard player.isCurrentPlayback(request) else { return }
        syncPlayback(state)
        if resp.ok {
            state.isPlaying = player.isPlaying
        } else {
            state.showError(resp.error?.messageKey ?? "playback.playFailed")
        }
    }

    func noticeOwner(for command: String, payload: [String: String] = [:], state: StudioUIState) -> Int {
        switch command {
        case "import.addFile", "ui.chooseFile", "export.chooseFolder", "preset.import", "qc.exportReport":
            return state.captureToastOperation()
        case "export.start" where payload["destPath"] == nil:
            return state.captureToastOperation()
        case "diagnostics.export" where payload["path"] == nil:
            return state.captureToastOperation()
        default:
            return state.toastOperation(for: command)
        }
    }

    func handleUICommand(_ command: String, extraPayload: [String: String] = [:], state: StudioUIState,
                         reviewedModel: [String: String]? = nil) async {
        guard let router else { return }
        if command == "track.setRoles", let context = extraPayload["roleConfirmation"] {
            guard state.liveRoleContext?.uuidString == context, state.activeDialog == .a31_track_classify,
                  let attempt = state.liveRoleAttempt,
                  extraPayload["roleConfirmationAttempt"] == attempt.uuidString, !state.liveRoleApplying else { return }
            // Consume before any await: clicks already queued cannot borrow a refreshed revision.
            state.liveRoleAttempt = nil
            await confirmRoleDraft(attempt: attempt, neutral: extraPayload["neutral"] == "true", state: state)
            return
        }
        let toastOwner = noticeOwner(for: command, payload: extraPayload, state: state)
        let selection = projectSelectionToken

        if handleTimelineEdit(command, payload: extraPayload, state: state) { return }
        if isTransportRequest(command) {
            if let request = prepareTransport(command, payload: extraPayload, state: state) {
                await dispatchTransport(request, state: state)
            }
            return
        }
        if ["reference.preview", "playback.setAudition"].contains(command) {
            previewToken = UUID()
        }

        // A stem version may have a verified B but no unambiguous original.
        // Never label the processed stream as A when the native player has no A.
        if command == "playback.selectAB", let side = extraPayload["side"],
           state.liveSelectedVersionID != nil, let player,
           (side == "A" && !player.hasOriginal) || (side == "B" && !player.hasProcessed) {
            state.abSelection = player.selectedStream.rawValue
            state.toastMessage = state.t(side == "A" ? "Không có bản gốc đã xác minh cho phiên bản này." : "Phiên bản này không có bản B.")
            return
        }

        // Special high-level UI workflows
        switch command {
        case "import.addFile", "ui.chooseFile":
            presentImportAudioPanel(state: state)
            return
        case "export.chooseFolder":
            presentExportAudioPanel(state: state)
            return
        case "export.cancel":
            guard let project = activeProjectId, let context = state.liveExports[project] else { return }
            state.claimExportNotice(context, owner: toastOwner)
            let response = await router.dispatch(IPCRequestEnvelope(command: "export.cancel", projectId: project, idempotencyKey: UUID().uuidString, jsonPayload: ["exportId": .string(context.id)]))
            guard activeProjectId == project, projectSelectionToken == selection, state.liveExports[project]?.id == context.id else { return }
            if response.result?["cancelled"] == "true" {
                state.finishLiveExport(context, outcome: .cancelled, selectionIsCurrent: context.selection == selection, noticeOwner: toastOwner)
            }
            else if !response.ok { state.showError(response.error?.messageKey ?? "export.failed", owner: toastOwner) }
            return
        case "routing.saveDraft":
            guard let raw = extraPayload["saveJson"], raw.utf8.count <= 1_048_576,
                  let save = try? JSONDecoder().decode(LiveRoutingSave.self, from: Data(raw.utf8)),
                  save.projectID == activeProjectId, save.id == state.liveRoutingSave?.id else { return }
            let result = await router.saveRoutingDraft(save, isCurrent: { [weak self, weak state] in
                self?.activeProjectId == save.projectID && self?.projectSelectionToken == selection && state?.liveRoutingSave?.id == save.id
            })
            state.recordRoutingCompletion(save, completed: result.completed)
            defer { state.endRoutingSave(save) }
            guard activeProjectId == save.projectID, projectSelectionToken == selection else { return }
            let refreshed = await refreshCurrentProject(state: state)
            guard activeProjectId == save.projectID, projectSelectionToken == selection, state.liveRoutingSave?.id == save.id else { return }
            if result.error != nil || !refreshed {
                state.showError("routing.partial|\(result.completed)|\(save.operations.count)|\(result.error?.messageKey ?? "routing.refreshFailed")", owner: toastOwner)
            } else if !save.operations.isEmpty, state.ownsToastOperation(toastOwner) {
                state.toastMessage = state.language == .vi ? "Đã lưu \(result.completed) thay đổi Routing." : "Saved \(result.completed) routing changes."
            }
            return
        case "export.start" where extraPayload["destPath"] == nil:
            presentExportAudioPanel(state: state)
            return
        case "diagnostics.export" where extraPayload["path"] == nil:
            presentExportDiagnosticsPanel(state: state)
            return
        case "qc.exportReport":
            guard let db, let project = activeProjectId, let version = state.liveSelectedVersionID ?? state.liveMixResult?.versionId, !state.liveQCGates.isEmpty else { return }
            let selection = projectSelectionToken
            let panel = NSSavePanel(); panel.nameFieldStringValue = "QC-\(version).json"; panel.allowedContentTypes = [.json]
            guard panel.runModal() == .OK, let destination = panel.url, projectSelectionToken == selection else { return }
            let owner = state.beginToastOperation()
            do {
                _ = try await DiagnosticsExporter.exportQC(db: db, projectID: project, versionID: version, to: destination)
                if projectSelectionToken == selection, state.ownsToastOperation(owner) { state.toastMessage = state.t("Đã xuất báo cáo QC của phiên bản đã chọn.") }
            } catch { if projectSelectionToken == selection { state.showError(error.localizedDescription, owner: owner) } }
            return
        case "processing.preview":
            guard let pid = activeProjectId else { return }
            guard !state.liveTracks.isEmpty else {
                state.toastMessage = state.t("Hãy nhập ít nhất 1 tệp âm thanh trước khi Mix & Master.")
                return
            }
            guard let player else { return }
            let versionID = state.liveSelectedVersionID
            let generation = player.fileGeneration, rate = state.liveProjectSampleRate
            let token = UUID(), revision = activeProjectRevision
            previewToken = token
            let start = state.liveSelectionStartSec, end = state.liveSelectionEndSec
            guard let db, let current = try? await db.projectIntent(projectID: pid) else {
                if projectSelectionToken == selection, previewToken == token { state.showError("processing.intentUnavailable", owner: toastOwner) }
                return
            }
            guard projectSelectionToken == selection, previewToken == token, player.fileGeneration == generation else { return }
            guard current.revision == revision, activeProjectRevision == revision else {
                state.showError("project.staleRevision", owner: toastOwner); return
            }
            var body: [String: JSONValue] = ["intent": current.intent]
            if start != nil || end != nil {
                let sr = Double(rate)
                guard let start, let end, sr > 0,
                      let first = Int64(exactly: (start * sr).rounded()), first >= 0,
                      let last = Int64(exactly: (end * sr).rounded()), last > first else {
                    state.toastMessage = state.t("Vùng chọn không hợp lệ."); return
                }
                body["region"] = .object(["startFrame": .integer(first), "endFrame": .integer(last)])
            }
            state.toastMessage = state.t(start == nil ? "Đang tạo bản nghe thử 15 giây…" : "Đang tạo bản nghe thử vùng chọn…")
            let resp = await router.dispatch(IPCRequestEnvelope(
                command: "processing.preview",
                projectId: pid,
                expectedRevision: activeProjectRevision,
                idempotencyKey: UUID().uuidString,
                jsonPayload: body
            ))
            guard projectSelectionToken == selection, previewToken == token, player.fileGeneration == generation,
                  activeProjectId == pid, activeProjectRevision == revision, state.liveProjectSampleRate == rate,
                  state.liveSelectedVersionID == versionID,
                  state.liveSelectionStartSec == start, state.liveSelectionEndSec == end else { return }
            if resp.ok, let previewPath = resp.result?["previewPath"], !previewPath.isEmpty {
                do {
                    try player.loadPreview(response: resp, projectID: pid, revision: revision, sampleRate: rate,
                        startFrame: body["region"]?["startFrame"]?.integer ?? 0,
                        endFrame: body["region"]?["endFrame"]?.integer, startPlayback: true)
                    player.selectMatchedAB(.processed, enabled: state.isLoudnessMatched, timeSync: state.isTimeSynced)
                    syncPlayback(state)
                    state.toastMessage = state.t("Đang phát bản nghe thử nhanh.")
                } catch {
                    if player.fileGeneration != generation { syncPlayback(state) }
                    state.showError(error.localizedDescription, owner: toastOwner)
                }
            } else {
                state.showError(resp.error?.messageKey ?? "processing.previewFailed", owner: toastOwner)
            }
            return
        case "reference.pick":
            let panel = NSOpenPanel()
            panel.allowsMultipleSelection = false
            panel.canChooseDirectories = false
            panel.allowedContentTypes = [.audio]
            panel.message = state.t("Chọn file tham chiếu")
            if panel.runModal() == .OK, let url = panel.url, projectSelectionToken == selection, state.activeDialog == .a34_reference {
                state.liveReferencePath = url.path
                state.toastMessage = "\(state.t("Đã chọn tham chiếu")): \(url.lastPathComponent)"
            }
            return
        case "reference.preview":
            guard let refPath = state.liveReferencePath, !refPath.isEmpty else {
                state.toastMessage = state.t("Chưa chọn file tham chiếu")
                return
            }
            if state.isPlaying {
                player?.pause()
                state.isPlaying = false
            } else {
                do {
                    try player?.loadFiles(originalURL: URL(fileURLWithPath: refPath), processedURL: nil)
                    syncPlayback(state)
                    try player?.play()
                    state.isPlaying = true
                } catch {
                    state.showError(error.localizedDescription, owner: toastOwner)
                }
            }
            return
        case "reference.apply":
            await saveProcessingDialog(reference: true, payload: extraPayload, state: state)
            return
        case "intent.apply" where extraPayload["advanced"] == "true":
            await saveProcessingDialog(reference: false, payload: extraPayload, state: state)
            return
        case "processing.start":
            await runMixAndMaster(state: state, profile: extraPayload["styleTarget"] ?? extraPayload["profile"] ?? state.liveSelectedMasteringProfile)
            return
        case "analysis.run":
            if state.liveTracks.isEmpty {
                state.toastMessage = state.t("Chưa có file âm thanh để phân tích.")
            } else {
                let project = activeProjectId
                let error = await analyzeProjectTracks(state: state, noticeOwner: toastOwner)
                guard activeProjectId == project, projectSelectionToken == selection else { return }
                if let error { state.showError(error, owner: toastOwner) }
                else if state.ownsToastOperation(toastOwner) { state.toastMessage = state.t("Đã hoàn tất phân tích âm thanh.") }
            }
            return
        case "project.save":
            guard let pid = activeProjectId else { state.toastMessage = state.t("Chưa chọn dự án để lưu."); return }
            let requestedRevision = activeProjectRevision, route = state.currentRoute
            let selectedVersion = state.liveSelectedVersionID
            let wasStale = state.liveRenderStale, wasHistorical = state.viewingHistoricalVersion
            let legacyBefore = !wasStale && !wasHistorical
                ? LegacySaveRenderContext(graphJSON: state.liveProjectGraphJSON, projectID: pid, selectedVersionID: selectedVersion) : nil
            let legacyWasFresh = legacyBefore.map { before in
                before.versionRevision == before.projectRevision || (
                    legacySaveFreshness?.selection == selection && legacySaveFreshness?.context.projectRevision == before.projectRevision
                    && legacySaveFreshness?.context.hasSameSource(as: before) == true)
            } ?? false
            let resp = await router.dispatch(IPCRequestEnvelope(
                command: "project.save",
                projectId: pid,
                expectedRevision: requestedRevision,
                idempotencyKey: UUID().uuidString,
                jsonPayload: ["projectId": .string(pid)]
            ))
            guard activeProjectId == pid, projectSelectionToken == selection else { return }
            if resp.ok {
                guard let committedRevision = resp.result?["revision"].flatMap(Int.init) else {
                    state.showError("project.saveFailed", owner: toastOwner); return
                }
                guard activeProjectRevision == requestedRevision else { return }
                activeProjectRevision = committedRevision
                let refreshed = await refreshCurrentProject(state: state, noticeOwner: toastOwner)
                guard refreshed, activeProjectId == pid, state.liveProjectId == pid, projectSelectionToken == selection,
                      activeProjectRevision == committedRevision, state.liveProjectRevision == committedRevision else { return }
                legacySaveFreshness = nil
                var sameWorkspace = state.currentRoute == route
                if case .results = route, case .results = state.currentRoute { sameWorkspace = true }
                // Hydrated publication wins; preserve only proven legacy freshness invalidated by Save's revision bump.
                if let legacyBefore, legacyWasFresh, state.liveRenderStale, sameWorkspace,
                   state.liveSelectedVersionID == selectedVersion, state.viewingHistoricalVersion == wasHistorical,
                   legacyBefore.projectRevision == Int64(requestedRevision),
                   requestedRevision < Int.max, committedRevision == requestedRevision + 1,
                   let legacyAfter = LegacySaveRenderContext(graphJSON: state.liveProjectGraphJSON, projectID: pid, selectedVersionID: selectedVersion),
                   legacyAfter.projectRevision == Int64(committedRevision), legacyBefore.hasSameSource(as: legacyAfter) {
                    state.liveRenderStale = false
                    if case .results = state.currentRoute { state.currentRoute = .results(stale: false) }
                    // Carry only this verified source/selection across consecutive Save-only revision bumps.
                    legacySaveFreshness = (selection, legacyAfter)
                }
                if state.ownsToastOperation(toastOwner) { state.toastMessage = state.t("Đã lưu dự án.") }
            } else {
                state.showError(resp.error?.messageKey ?? "project.saveFailed", owner: toastOwner)
            }
            return
        case "project.rename":
            guard let pid = activeProjectId, let newName = extraPayload["name"], !newName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            if let reviewedRevision = extraPayload["revision"].flatMap(Int.init), reviewedRevision != activeProjectRevision {
                state.toastMessage = state.t("Dự án đã thay đổi; hãy xác nhận lại."); return
            }
            let resp = await router.dispatch(IPCRequestEnvelope(
                command: "project.rename",
                projectId: pid,
                expectedRevision: activeProjectRevision,
                idempotencyKey: UUID().uuidString,
                jsonPayload: ["name": .string(newName)]
            ))
            guard projectSelectionToken == selection else { return }
            if resp.ok {
                if let rev = resp.result?["revision"].flatMap(Int.init) { activeProjectRevision = rev }
                await refreshProjects(state: state)
                await refreshCurrentProject(state: state)
                state.toastMessage = state.t("Đã đổi tên dự án.")
            } else {
                state.showError(resp.error?.messageKey ?? "project.renameFailed", owner: toastOwner)
            }
            return
        case "project.delete":
            guard let pid = extraPayload["projectId"] ?? activeProjectId, !pid.isEmpty else { return }
            if let reviewedRevision = extraPayload["revision"].flatMap(Int.init), (pid != activeProjectId || reviewedRevision != activeProjectRevision) {
                state.toastMessage = state.t("Dự án đã thay đổi; hãy xác nhận lại."); return
            }
            var expectedRev = pid == activeProjectId ? activeProjectRevision : 0
            if pid != activeProjectId, let db,
               let row = try? await db.query("SELECT revision FROM projects WHERE id = ?;", params: [.text(pid)]).first,
               case .int(let r) = row.first {
                expectedRev = Int(r)
            }
            let tok = await router.securityStore.registerConfirmation(action: "project.delete", entityID: pid, contentHash: pid)
            let resp = await router.dispatch(IPCRequestEnvelope(
                command: "project.delete",
                projectId: pid,
                expectedRevision: expectedRev,
                idempotencyKey: UUID().uuidString,
                jsonPayload: ["projectId": .string(pid), "confirmationToken": .string(tok)]
            ))
            guard projectSelectionToken == selection else { return }
            if resp.ok {
                await pluginCoordinator?.cancelNativeEditors(projectID: pid)
                if activeProjectId == pid { activePluginEditorSessionID = nil; state.livePluginEditorEffectID = nil }
                await refreshProjects(state: state)
                guard projectSelectionToken == selection else { return }
                if activeProjectId == pid {
                    previewToken = UUID()
                    try? player?.loadFiles(originalURL: nil, processedURL: nil)
                    activeProjectId = nil
                    state.clearLiveProject()
                    if let nextProj = state.liveProjects.first {
                        await openProject(id: nextProj.id, state: state)
                    }
                }
                state.toastMessage = state.t("Đã xóa dự án.")
            } else {
                state.showError(resp.error?.messageKey ?? "project.deleteFailed", owner: toastOwner)
            }
            return
        case "storage.measureCache":
            do { state.liveCacheBytes = try await db?.managedCacheBytes() } catch { state.showError(error.localizedDescription, owner: toastOwner) }
            return
        case "storage.clearCache":
            let tok = await router.securityStore.registerConfirmation(action: "storage.clearCache", entityID: "cache", contentHash: "clearCache")
            let resp = await router.dispatch(IPCRequestEnvelope(
                command: "storage.clearCache",
                idempotencyKey: UUID().uuidString,
                jsonPayload: ["confirmationToken": .string(tok)]
            ))
            await refreshSystemMetricsAndNotifications(state: state)
            if resp.ok {
                state.liveCacheBytes = try? await db?.managedCacheBytes()
                state.toastMessage = String(format: state.t("Đã dọn %@ mục · %@"), resp.result?["removed"] ?? "0", ByteCountFormatter.string(fromByteCount: Int64(resp.result?["freedBytes"] ?? "0") ?? 0, countStyle: .file))
            } else { state.showError(resp.error?.messageKey ?? "storage.clearCacheFailed", owner: toastOwner) }
            return
        case "queue.add":
            guard let db, let pid = extraPayload["projectId"] ?? activeProjectId, !pid.isEmpty else { return }
            do {
                let current = try await db.projectIntent(projectID: pid)
                let reviewedRevision = extraPayload["revision"].flatMap(Int.init)
                guard reviewedRevision == nil || reviewedRevision == current.revision else { throw DatabaseError.casConflict(entity: "project:\(pid)", expected: reviewedRevision!) }
                let currentIntent = current.intent
                let resp = await router.dispatch(IPCRequestEnvelope(
                    command: "queue.add",
                    projectId: pid,
                    expectedRevision: reviewedRevision,
                    idempotencyKey: UUID().uuidString,
                    jsonPayload: ["projectIds": .array([.string(pid)]), "intent": currentIntent]
                ))
                await refreshQueue(state: state)
                if resp.ok { state.toastMessage = state.t("Đã thêm dự án vào hàng đợi.") } else { state.showError(resp.error?.messageKey ?? "queue.addFailed", owner: toastOwner) }
            } catch {
                state.showError(error.localizedDescription, owner: toastOwner)
            }
            return
        case "project.open":
            if let id = extraPayload["projectId"] { await openProject(id: id, state: state) }
            return
        case "project.backup", "project.restoreBackup":
            guard let pid = activeProjectId else { return }
            let selection = projectSelectionToken, revision = activeProjectRevision
            do {
                if command == "project.backup" {
                    let result = await router.dispatch(IPCRequestEnvelope(command: command, projectId: pid, expectedRevision: revision, idempotencyKey: UUID().uuidString, jsonPayload: ["projectId": .string(pid)]))
                    guard projectSelectionToken == selection else { return }
                    if result.ok { state.toastMessage = state.t("Đã tạo bản sao lưu.") } else { state.showError(result.error?.messageKey ?? "operation.failed", owner: toastOwner) }
                } else {
                    let panel = NSOpenPanel(); panel.canChooseDirectories = false; panel.allowsMultipleSelection = false
                    panel.directoryURL = await router.backupManager.backupDirectory
                    panel.allowedContentTypes = [UTType(filenameExtension: "sqlite") ?? .data]
                    guard panel.runModal() == .OK, let url = panel.url else { return }
                    let id = url.lastPathComponent, managed = try await router.backupManager.resolveBackup(id: id)
                    guard managed.path == url.standardizedFileURL.resolvingSymlinksInPath().path else { throw DatabaseError.invalidMutation("backup.invalidID") }
                    let hash = try await router.backupManager.restoreConfirmationHash(projectID: pid, backupID: id, expectedRevision: revision)
                    guard projectSelectionToken == selection, activeProjectRevision == revision else { return }
                    let alert = NSAlert(); alert.messageText = state.t("Khôi phục bản nháp từ backup?")
                    alert.informativeText = state.selectedProjectName + "\n" + id + "\n" + state.t("File nguồn, phiên bản render và lịch sử hiện có được giữ nguyên.")
                    alert.addButton(withTitle: state.t("Hủy")); alert.addButton(withTitle: state.t("Khôi phục"))
                    guard alert.runModal() == .alertSecondButtonReturn, projectSelectionToken == selection else { return }
                    let token = await router.securityStore.registerConfirmation(action: command, entityID: pid, contentHash: hash)
                    let result = await router.dispatch(IPCRequestEnvelope(command: command, projectId: pid, expectedRevision: revision, idempotencyKey: UUID().uuidString,
                        jsonPayload: ["projectId": .string(pid), "backupId": .string(id), "confirmationToken": .string(token)]))
                    guard projectSelectionToken == selection else { return }
                    guard result.ok, let graph = result.result?["graphJson"], let next = result.result?["revision"].flatMap(Int.init) else { state.showError(result.error?.messageKey ?? "operation.failed", owner: toastOwner); return }
                    try state.hydrateLiveProject(id: pid, name: state.selectedProjectName, graphJSON: graph)
                    activeProjectRevision = next
                    try player?.loadFiles(originalURL: state.liveTracks.first.map { URL(fileURLWithPath: $0.path) }, processedURL: nil)
                    syncPlayback(state)
                    state.isPlaying = false
                    await refreshHistory(state: state); await refreshProjects(state: state)
                    if projectSelectionToken == selection { state.toastMessage = state.t("Đã khôi phục bản nháp; cần xử lý lại trước khi xuất bản mới.") }
                }
            } catch { if projectSelectionToken == selection { state.showError(error.localizedDescription, owner: toastOwner) } }
            return
        case "track.remove":
            guard let db, let pid = activeProjectId, extraPayload["projectId"] == pid,
                  let id = extraPayload["trackId"], state.liveTracks.contains(where: { $0.id == id }),
                  let revision = extraPayload["revision"].flatMap(Int.init), revision == activeProjectRevision else { state.toastMessage = state.t("Dự án đã thay đổi; hãy chọn lại track cần xóa."); return }
            let selection = projectSelectionToken
            do {
                let hash = try await db.assetRemovalConfirmationHash(projectID: pid, trackID: id, expectedRevision: revision)
                guard projectSelectionToken == selection, activeProjectRevision == revision else { return }
                // The native remove dialog already obtained the user's explicit scoped confirmation.
                let token = await router.securityStore.registerConfirmation(action: "asset.remove", entityID: id, contentHash: hash)
                let response = await router.dispatch(IPCRequestEnvelope(command: "asset.remove", projectId: pid, expectedRevision: revision, idempotencyKey: UUID().uuidString,
                    jsonPayload: ["trackId": .string(id), "confirmationToken": .string(token)]))
                guard projectSelectionToken == selection else { return }
                await refreshCurrentProject(state: state)
                guard projectSelectionToken == selection else { return }
                if response.ok {
                    try player?.loadFiles(originalURL: state.liveTracks.first.map { URL(fileURLWithPath: $0.path) }, processedURL: nil)
                    syncPlayback(state)
                    state.isPlaying = false; state.toastMessage = state.t("Đã xóa track khỏi bản nháp; file nguồn và lịch sử được giữ nguyên.")
                } else { state.showError(response.error?.messageKey ?? "operation.failed", owner: toastOwner) }
            } catch { if projectSelectionToken == selection { state.showError(error.localizedDescription, owner: toastOwner) } }
            return
        case "project.create":
            let projType = extraPayload["type"] ?? "beat_vocal"
            let resp = await router.dispatch(IPCRequestEnvelope(
                command: "project.create",
                idempotencyKey: UUID().uuidString,
                jsonPayload: [
                    "name": .string(extraPayload["name"] ?? state.selectedProjectName),
                    "type": .string(projType),
                ]
            ))
            guard projectSelectionToken == selection else { return }
            if resp.ok {
                await refreshProjects(state: state)
                guard projectSelectionToken == selection else { return }
                if let id = resp.result?["projectId"] {
                    await openProject(id: id, state: state)
                    if activeProjectId == id { state.currentRoute = .overview(state.liveOverviewVariant) }
                }
            } else {
                state.showError(resp.error?.messageKey ?? "project.createFailed", owner: toastOwner)
            }
            return
        case "project.search":
            let q = extraPayload["query"] ?? ""
            let resp = await router.dispatch(IPCRequestEnvelope(command: "project.search", jsonPayload: ["query": .string(q)]))
            if resp.ok, let raw = resp.result?["projectsJson"], let data = raw.data(using: .utf8), let items = try? JSONDecoder().decode([StudioProjectItem].self, from: data) {
                state.liveSearchResults = items
            }
            return
        case "storage.move":
            let rawKind = extraPayload["kind"] ?? "project"
            let kind: String = switch rawKind {
            case "projects": "project"
            case "models": "model"
            case "exports": "export"
            default: ["project", "model", "export", "cache"].contains(rawKind) ? rawKind : "project"
            }
            let panel = NSOpenPanel()
            panel.canChooseFiles = false
            panel.canChooseDirectories = true
            panel.allowsMultipleSelection = false
            guard panel.runModal() == .OK, let url = panel.url else { return }
            let token = await router.securityStore.registerURL(url)
            let resp = await router.dispatch(IPCRequestEnvelope(
                command: "storage.move",
                expectedRevision: applicationSettingsRevision,
                idempotencyKey: UUID().uuidString,
                jsonPayload: ["kind": .string(kind), "destinationToken": .string(token)]
            ))
            if resp.ok {
                try? await refreshApplicationSettings(state: state)
                await refreshSystemMetricsAndNotifications(state: state)
                state.toastMessage = String(format: state.t("Đã cập nhật thư mục %@: %@"), kind, url.lastPathComponent)
            } else {
                state.showError(resp.error?.messageKey ?? "storage.moveFailed", owner: toastOwner)
            }
            return
        case "runtime.check":
            runtimeCheckGeneration += 1
            let generation = runtimeCheckGeneration
            state.liveRuntimeReport = [:]
            let notice = state.noticeRevision
            let r1 = await router.dispatch(IPCRequestEnvelope(command: "runtime.check", jsonPayload: [:]))
            guard generation == runtimeCheckGeneration else { return }
            let report = r1.ok ? (r1.result ?? [:]) : [:]
            state.liveRuntimeReport = report
            guard notice == state.noticeRevision else { return }
            guard ["pythonReady", "pluginWorkerReady"].allSatisfy({ key in
                report[key] == "true" || report[key] == "false"
            }) else {
                state.toastMessage = state.language == .vi ? "Chưa xác minh được môi trường." : "Runtime status unverified."
                return
            }
            state.toastMessage = report["pythonReady"] == "true" && report["pluginWorkerReady"] == "true"
                ? state.t("Môi trường Python & PluginWorker sẵn sàng.")
                : state.t("Một số thành phần runtime chưa sẵn sàng.")
            return
        case "app.quitSafely":
            await pluginCoordinator?.cancelNativeEditors()
            activePluginEditorSessionID = nil; state.livePluginEditorEffectID = nil
            let tok = await router.securityStore.registerConfirmation(action: "app.quitSafely", entityID: "app", contentHash: "quit")
            let resp = await router.dispatch(IPCRequestEnvelope(
                command: "app.quitSafely",
                idempotencyKey: UUID().uuidString,
                jsonPayload: ["confirmationToken": .string(tok)]
            ))
            state.toastMessage = resp.result?["safeToQuit"] == "true" ? state.t("Có thể thoát ứng dụng an toàn.") : state.t("Đang có tác vụ xử lý chạy nền.")
            return
        case "model.list":
            await refreshModels(router, state: state, owner: state.modelNoticeOwner, selection: selection)
            return
        case "model.verify":
            guard let mid=extraPayload["modelId"],let version=extraPayload["version"],
                  state.currentModelRows.contains(where:{ $0["modelId"]==mid && $0["version"]==version }) else { return }
            let owner=state.beginModelNotice()
            let response=await router.dispatch(IPCRequestEnvelope(command:"model.verify",idempotencyKey:UUID().uuidString,jsonPayload:["modelId":.string(mid),"version":.string(version)]))
            if projectSelectionToken==selection {
                if response.ok { state.toastMessage=state.t(response.result?["state"] == "VERIFIED" ? state.t("Đã xác minh model."):state.t("Model chưa vượt qua kiểm tra toàn vẹn.")) }
                else { state.showError(response.error?.messageKey ?? "model.verificationFailed") }
            }
            await refreshModels(router,state:state,owner:owner,selection:selection)
            return
        case "model.install", "model.remove":
            guard let row = reviewedModel, state.currentModelRows.contains(row),
                  let mid = extraPayload["modelId"], mid == row["modelId"],
                  let version = extraPayload["version"], version == row["version"],
                  !mid.isEmpty, !version.isEmpty else {
                state.toastMessage = state.t("Chọn lại model cần xác nhận.")
                return
            }
            let owner = state.beginModelNotice()
            let route = state.currentRoute
            var payload: [String: JSONValue] = ["modelId": .string(mid), "version": .string(version)]
            if command == "model.remove" {
                guard let hash = try? ModelManager.removalHash(row) else {
                    state.toastMessage = state.t("Chọn lại model cần xác nhận.")
                    return
                }
                let token = await router.securityStore.registerConfirmation(action: command, entityID: mid, contentHash: hash)
                guard selection == projectSelectionToken, route == state.currentRoute,
                      state.currentModelRows.contains(row) else { return }
                payload["confirmationToken"] = .string(token)
            }
            let resp = await router.dispatch(IPCRequestEnvelope(command: command, idempotencyKey: UUID().uuidString, jsonPayload: payload))
            if selection == projectSelectionToken {
                state.showModelResult(.action(removing: command == "model.remove", id: mid, version: version,
                                              succeeded: resp.ok, errorKey: resp.error?.messageKey), owner: owner)
            }
            await refreshModels(router, state: state, owner: owner, selection: selection)
            return
        case "model.installRecommended":
            guard StudioRegistryStore.shared.recommendedModels != nil else {
                state.showModelResult(.catalogUnavailable, owner: state.beginModelNotice())
                return
            }
            let owner = state.beginModelNotice()
            let resp = await router.dispatch(IPCRequestEnvelope(
                command: "model.installRecommended",
                idempotencyKey: UUID().uuidString,
                jsonPayload: [:]
            ))
            let noInstall = resp.ok && resp.result?["mode"] == "dsp_fallback" && resp.result?["installed"] == "0"
            if selection == projectSelectionToken {
                state.showModelResult(.transfer(.checkRecommended, succeeded: noInstall,
                                                errorKey: resp.error?.messageKey), owner: owner)
            }
            await refreshModels(router, state: state, owner: owner, selection: selection)
            return
        case "plugin.ui.detail":
            guard let iid = extraPayload["installationId"], !iid.isEmpty else { return }
            let resp = await router.dispatch(IPCRequestEnvelope(command: "plugin.detail", jsonPayload: ["installationId": .string(iid)]))
            if resp.ok, let res = resp.result, let idx = state.pluginItems.firstIndex(where: { $0.id == iid }) {
                var updated = state.pluginItems[idx]
                if let pol = res["policy"], !pol.isEmpty {
                    updated.policy = Self.displayPluginPolicy(pol)
                }
                if let caps = res["verifiedCapabilities"], !caps.isEmpty {
                    updated.verifiedCapabilities = caps
                }
                if let scan = res["scanState"], !scan.isEmpty {
                    updated.scanState = scan
                    updated.knowledgeStatus = scan == "completed" ? "Đã lưu cục bộ" : scan
                }
                if let avail = res["availability"], !avail.isEmpty {
                    updated.availability = avail
                }
                if let revision = res["revision"].flatMap(Int.init) { updated.revision = revision }
                state.pluginItems[idx] = updated
            }
            return
        case "diagnostics.inspect":
            let resp = await router.dispatch(IPCRequestEnvelope(command: "diagnostics.inspect", jsonPayload: [:]))
            if resp.ok {
                state.liveDiagnosticsLog = resp.result?["report"] ?? ""
                state.toastMessage = state.t("Đã tải nhật ký chẩn đoán hệ thống.")
            } else {
                state.showError(resp.error?.messageKey ?? "diagnostics.failed", owner: toastOwner)
            }
            return
        case "notification.readAll", "notification.read", "notification.dismiss":
            let body: [String: JSONValue] = extraPayload["notificationId"].map { ["notificationId": .string($0)] } ?? [:]
            _ = await router.dispatch(IPCRequestEnvelope(command: command, idempotencyKey: UUID().uuidString, jsonPayload: body))
            await refreshSystemMetricsAndNotifications(state: state)
            return
        case "pitch.allow", "timing.allow":
            guard let pid = activeProjectId else { return }
            let kind = command == "pitch.allow" ? "pitch" : "timing"
            let tr = state.liveTracks.first(where: { $0.id == (extraPayload["trackId"] ?? state.liveSelectedTrackID) }) ?? state.liveTracks.first
            guard let track = tr, !track.sha256.isEmpty else {
                state.toastMessage = String(format: state.t("Chưa có track hợp lệ để cấp quyền %@."), kind)
                return
            }
            let startF = Int64(extraPayload["startFrame"] ?? "0") ?? 0
            let endF = max(startF, Int64(extraPayload["endFrame"] ?? String(Int(max(1.0, track.durationSec * Double(track.sampleRate))))) ?? 1)
            let resp = await router.dispatch(IPCRequestEnvelope(
                command: "consent.set",
                projectId: pid,
                expectedRevision: activeProjectRevision,
                idempotencyKey: UUID().uuidString,
                jsonPayload: [
                    "trackId": .string(track.id),
                    "kind": .string(kind),
                    "region": .object(["startFrame": .integer(startF), "endFrame": .integer(endF)]),
                    "allowed": .bool(true),
                    "sourceHash": .string(track.sha256),
                ]
            ))
            guard projectSelectionToken == selection else { return }
            if resp.ok, let rev = resp.result?["revision"].flatMap(Int.init) {
                activeProjectRevision = rev
                await refreshCurrentProject(state: state)
                state.toastMessage = String(format: state.t("Đã cấp quyền %@ cho %@."), kind, track.name)
            } else {
                state.showError(resp.error?.messageKey ?? "consent.failed", owner: toastOwner)
            }
            return
        case "intent.parse", "intent.apply":
            await handleIntentCommand(command,extraPayload:extraPayload,state:state)
            return
        case "intent.reset":
            for key in ["vocal","bass","space","punch"] { state.setIntentGoal(key,value:50) }
            state.liveIntentDraftJSON=nil;state.liveIntentSourceText=""
            state.toastMessage=state.t("Đã đặt mục tiêu về 50%; áp dụng để lưu thay đổi.")
            return
        case "edit.undo","edit.redo":
            await moveHistory(redo:command=="edit.redo",state:state)
            return
        case "settings.update", "settings.reset":
            let previous = settingsTail
            settingsTail = Task { @MainActor [weak self] in
                await previous?.value
                await self?.performApplicationSettingsCommand(command, payload: extraPayload, state: state)
            }
            return
        case "preset.import","preset.list","preset.save","preset.apply","preset.rename","preset.delete","preset.replace":
            await handlePresetCommand(command,payload:extraPayload,state:state)
            return
        case "version.list", "version.select", "version.restore":
            await handleVersionCommand(command, payload: extraPayload, state: state)
            return
        case "queue.openResult":
            guard let db, let jobID = extraPayload["jobId"], let projectID = extraPayload["projectId"], let versionID = extraPayload["versionId"] else { return }
            do {
                let job = try await db.renderJob(jobID, projectID: projectID)
                guard ["completed", "partial"].contains(job.state), job.document["versionId"] == .string(versionID) else { throw DatabaseError.invalidMutation("queue.resultNotAvailable") }
                await openProject(id: projectID, state: state)
                guard activeProjectId == projectID else { return }
                await handleVersionCommand("version.select", payload: ["versionId": versionID], state: state)
            } catch { state.showError(error.localizedDescription, owner: toastOwner) }
            return
        case "plugin.ui.setDiscoveryConsent", "plugin.ui.setAutoEnabled":
            let discovery = command == "plugin.ui.setDiscoveryConsent"
            guard let value = extraPayload[discovery ? "allowed" : "enabled"], ["true", "false"].contains(value) else { return }
            let result = await router.dispatch(IPCRequestEnvelope(command: discovery ? "plugin.setDiscoveryConsent" : "plugin.setAutoEnabled", idempotencyKey: UUID().uuidString,
                jsonPayload: [discovery ? "allowed" : "enabled": .bool(value == "true"), "expectedRevision": .integer(pluginSettingsRevision)]))
            await refreshPluginSettings(state: state)
            if result.ok { state.toastMessage = state.t("Đã lưu thiết lập plugin.") } else { state.showError(result.error?.messageKey ?? "plugin.settingsFailed", owner: toastOwner) }
            if result.ok && discovery && value == "true" {
                await discoverAndRefreshPlugins(state: state)
            }
            return
        case "plugin.ui.addRoot", "plugin.ui.removeRoot":
            let token: String
            if command == "plugin.ui.addRoot" {
                let panel = NSOpenPanel(); panel.canChooseFiles = false; panel.canChooseDirectories = true; panel.allowsMultipleSelection = false
                if let hint = extraPayload["directoryHint"], !hint.isEmpty { panel.directoryURL = URL(fileURLWithPath: (hint as NSString).expandingTildeInPath, isDirectory: true) }
                guard panel.runModal() == .OK, let url = panel.url else { return }
                token = await router.securityStore.registerURL(url)
            } else {
                guard let selected = extraPayload["locatorToken"], state.pluginScanRoots.contains(selected) else { return }
                token = selected
            }
            let result = await router.dispatch(IPCRequestEnvelope(command: command == "plugin.ui.addRoot" ? "plugin.addRoot" : "plugin.removeRoot", idempotencyKey: UUID().uuidString,
                jsonPayload: ["locatorToken": .string(token), "expectedRevision": .integer(pluginSettingsRevision)]))
            await refreshPluginSettings(state: state)
            if result.ok { state.toastMessage = state.t("Đã cập nhật thư mục quét plugin.") } else { state.showError(result.error?.messageKey ?? "operation.failed", owner: toastOwner) }
            return
        case "plugin.ui.discover", "plugin.discover":
            await discoverAndRefreshPlugins(state: state)
            return
        case "plugin.ui.list", "plugin.list":
            await refreshPluginListOnly(state: state)
            return
        case "plugin.ui.scan":
            if let iid = extraPayload["installationId"], !iid.isEmpty {
                let hydratedRev = state.pluginItems.first(where: { $0.id == iid })?.revision ?? 0
                let rev = Int64(extraPayload["expectedRevision"] ?? "\(hydratedRev)") ?? Int64(hydratedRev)
                let resp = await router.dispatch(IPCRequestEnvelope(
                    command: "plugin.scan",
                    idempotencyKey: UUID().uuidString,
                    jsonPayload: ["installationId": .string(iid), "expectedRevision": .integer(rev)]
                ))
                if resp.ok { state.toastMessage = String(format: state.t("Đã quét plugin: %@"), resp.result?["support"] ?? "manual") } else { state.showError(resp.error.flatMap { $0.messageKey.isEmpty ? nil : $0.messageKey } ?? "plugin.scanFailed", owner: toastOwner) }
                await refreshPluginListOnly(state: state)
            } else {
                state.toastMessage = state.t("Hãy chọn plugin trong thư viện trước khi quét.")
            }
            return
        case "plugin.ui.setPolicy":
            guard let iid = extraPayload["installationId"], !iid.isEmpty,
                  let policy = extraPayload["policy"], !policy.isEmpty else { return }
            let hydratedRev = state.pluginItems.first(where: { $0.id == iid })?.revision ?? 0
            let rev = Int64(extraPayload["expectedRevision"] ?? "\(hydratedRev)") ?? Int64(hydratedRev)
            let resp = await router.dispatch(IPCRequestEnvelope(
                command: "plugin.setPolicy",
                idempotencyKey: UUID().uuidString,
                jsonPayload: ["installationId": .string(iid), "policy": .string(policy), "expectedRevision": .integer(rev)]
            ))
            await refreshPluginListOnly(state: state)
            if resp.ok { state.toastMessage = state.t("Đã cập nhật chính sách plugin.") } else { state.showError(resp.error?.messageKey ?? "plugin.setPolicyFailed", owner: toastOwner) }
            return
        case "plugin.ui.forgetProfile":
            guard let iid = extraPayload["installationId"], !iid.isEmpty else { return }
            let hydratedRev = state.pluginItems.first(where: { $0.id == iid })?.revision ?? 0
            let rev = Int64(extraPayload["expectedRevision"] ?? "\(hydratedRev)") ?? Int64(hydratedRev)
            let tok = await router.securityStore.registerConfirmation(action: "plugin.forgetProfile", entityID: iid, contentHash: iid)
            let resp = await router.dispatch(IPCRequestEnvelope(
                command: "plugin.forgetProfile",
                idempotencyKey: UUID().uuidString,
                jsonPayload: ["installationId": .string(iid), "expectedRevision": .integer(rev), "confirmationToken": .string(tok)]
            ))
            await refreshPluginListOnly(state: state)
            if resp.ok { state.toastMessage = state.t("Đã xóa hồ sơ auto của plugin.") } else { state.showError(resp.error?.messageKey ?? "plugin.forgetProfileFailed", owner: toastOwner) }
            return
        case "plugin.ui.batchStart":
            let rawScope = extraPayload["scope"] ?? "unscanned"
            let validScope = ["selected", "unscanned", "stale", "all"].contains(rawScope) ? rawScope : "unscanned"
            let ids = validScope == "selected" ? Array(state.selectedPluginIDs).sorted() : []
            let resp = await router.dispatch(IPCRequestEnvelope(
                command: "plugin.batchStart",
                idempotencyKey: UUID().uuidString,
                jsonPayload: [
                    "scope": .string(validScope),
                    "installationIds": .array(ids.map(JSONValue.string)),
                    "inventoryRevision": .integer(pluginSettingsRevision),
                ]
            ))
            if resp.ok {
                let queued = Int(resp.result?["queuedJobs"] ?? "0") ?? 0
                state.pluginBatchStatus = queued > 0 ? .running(done: 0, total: queued, currentName: "Đang quét…") : .idle
                state.toastMessage = String(format: state.t("Đã bắt đầu quét hàng loạt (%@ plugin)."), String(queued))
            } else {
                state.showError(resp.error?.messageKey ?? "plugin.batchStartFailed", owner: toastOwner)
            }
            return
        case "plugin.ui.batchPause", "plugin.ui.batchResume", "plugin.ui.batchCancel":
            let cmd = "plugin." + command.dropFirst("plugin.ui.".count)
            var bid = extraPayload["batchId"]
            var rev: Int64 = Int64(extraPayload["expectedRevision"] ?? "") ?? 0
            if (bid == nil || bid?.isEmpty == true), let db {
                let filter = cmd == "plugin.batchResume" ? "state = 'paused'" : "state IN ('queued','running','paused')"
                if let rows = try? await db.query("SELECT batch_id, revision FROM plugin_scan_batches WHERE \(filter) ORDER BY rowid DESC LIMIT 1"),
                   let row = rows.first, row.count == 2,
                   case .text(let foundId) = row[0], case .int(let foundRev) = row[1] {
                    bid = foundId
                    rev = foundRev
                }
            } else if let resolvedId = bid, !resolvedId.isEmpty, extraPayload["expectedRevision"] == nil, let db {
                if let rows = try? await db.query("SELECT revision FROM plugin_scan_batches WHERE batch_id = ? LIMIT 1", params: [.text(resolvedId)]),
                   case .int(let foundRev) = rows.first?.first {
                    rev = foundRev
                }
            }
            guard let resolvedBid = bid, !resolvedBid.isEmpty else { return }
            let resp = await router.dispatch(IPCRequestEnvelope(
                command: cmd,
                idempotencyKey: UUID().uuidString,
                jsonPayload: ["batchId": .string(resolvedBid), "expectedRevision": .integer(rev)]
            ))
            if resp.ok {
                if cmd == "plugin.batchCancel" { state.pluginBatchStatus = .idle }
                else if cmd == "plugin.batchPause", case .running(let d, let t, let c) = state.pluginBatchStatus { state.pluginBatchStatus = .paused(done: d, total: t, currentName: c) }
                else if cmd == "plugin.batchResume", case .paused(let d, let t, let c) = state.pluginBatchStatus { state.pluginBatchStatus = .running(done: d, total: t, currentName: c) }
            }
            await refreshPluginListOnly(state: state)
            return
        case "plugin.ui.batchGet":
            var bid = extraPayload["batchId"]
            if (bid == nil || bid?.isEmpty == true), let db,
               let rows = try? await db.query("SELECT batch_id FROM plugin_scan_batches ORDER BY rowid DESC LIMIT 1"),
               case .text(let foundId) = rows.first?.first {
                bid = foundId
            }
            guard let resolvedBid = bid, !resolvedBid.isEmpty else { return }
            _ = await router.dispatch(IPCRequestEnvelope(command: "plugin.batchGet", jsonPayload: ["batchId": .string(resolvedBid)]))
            return
        case "plugin.ui.jobs":
            var cursor: String?, seen = Set<String>(), jobs: [String: [String: String]] = [:]
            repeat {
                let response = await router.dispatch(IPCRequestEnvelope(command: "plugin.jobs", jsonPayload: ["cursor": cursor.map(JSONValue.string) ?? .null, "limit": .integer(200)]))
                guard response.ok, let raw = response.result?["jobsJson"], let rows = try? JSONValue.decode(Data(raw.utf8)).array else { state.showError(response.error?.messageKey ?? "plugin.jobsFailed", owner: toastOwner);return }
                for row in rows { if let id = row["jobId"]?.string, let object = row.object { jobs[id] = object.mapValues(\.legacyString) } }
                cursor = response.result?["nextCursor"]
                if let cursor, !seen.insert(cursor).inserted { state.showError("plugin.jobs.invalidCursor", owner: toastOwner); return }
            } while cursor != nil
            state.livePluginJobs = jobs
            await refreshQueue(state: state)
            return
        case "plugin.ui.jobPause", "plugin.ui.jobResume", "plugin.ui.jobCancel":
            let cmd = "plugin." + command.dropFirst("plugin.ui.".count)
            var jid = extraPayload["jobId"]
            var rev: Int64 = Int64(extraPayload["expectedRevision"] ?? "") ?? 0
            if let db {
                let iid = extraPayload["installationId"] ?? jid ?? ""
                if let rows = try? await db.query(
                    "SELECT job_id, revision FROM plugin_scan_jobs WHERE (job_id = ? OR installation_id = ?) AND state NOT IN ('succeeded','failed','cancelled','skipped') ORDER BY rowid DESC LIMIT 1",
                    params: [.text(jid ?? ""), .text(iid)]
                ), let row = rows.first, row.count == 2,
                   case .text(let foundId) = row[0], case .int(let foundRev) = row[1] {
                    jid = foundId
                    rev = foundRev
                }
            }
            guard let resolvedJid = jid, !resolvedJid.isEmpty else { return }
            let resp = await router.dispatch(IPCRequestEnvelope(
                command: cmd,
                idempotencyKey: UUID().uuidString,
                jsonPayload: ["jobId": .string(resolvedJid), "expectedRevision": .integer(rev)]
            ))
            await refreshPluginListOnly(state: state)
            await refreshQueue(state: state)
            if !resp.ok { state.showError(resp.error.flatMap { $0.messageKey.isEmpty ? nil : $0.messageKey } ?? "operation.failed", owner: toastOwner) }
            return
        case "plugin.ui.diagnose":
            guard let iid = extraPayload["installationId"], !iid.isEmpty else { return }
            let hydratedRev = state.pluginItems.first(where: { $0.id == iid })?.revision ?? 0
            let rev = Int64(extraPayload["expectedRevision"] ?? "\(hydratedRev)") ?? Int64(hydratedRev)
            let rawStrict = Int64(extraPayload["strictness"] ?? "6") ?? 6
            let strict = max(Int64(6), min(Int64(10), rawStrict))
            let resp = await router.dispatch(IPCRequestEnvelope(
                command: "plugin.diagnose",
                idempotencyKey: UUID().uuidString,
                jsonPayload: ["installationId": .string(iid), "expectedRevision": .integer(rev), "strictness": .integer(strict)]
            ))
            await refreshQueue(state: state)
            if resp.ok { state.toastMessage = state.t("Đã xếp hàng kiểm tra sâu plugin; kết quả sẽ có trong nhật ký.") } else { state.showError(resp.error?.messageKey ?? "plugin.diagnoseFailed", owner: toastOwner) }
            return
        case "plugin.ui.setProjectPolicy", "plugin.setProjectPolicy":
            guard let pid = activeProjectId else { return }
            let rawPolicy = extraPayload["policy"] ?? "inherit"
            let validPolicy = ["inherit", "auto", "hybrid", "manual"].contains(rawPolicy) ? rawPolicy : "inherit"
            let resp = await router.dispatch(IPCRequestEnvelope(
                command: "plugin.setProjectPolicy",
                projectId: pid,
                expectedRevision: activeProjectRevision,
                idempotencyKey: UUID().uuidString,
                jsonPayload: ["policy": .string(validPolicy)]
            ))
            guard projectSelectionToken == selection else { return }
            if resp.ok {
                if let rev = resp.result?["revision"].flatMap(Int.init) { activeProjectRevision = rev }
                await refreshCurrentProject(state: state)
                state.toastMessage = state.t("Đã cập nhật chính sách plugin dự án.")
            } else {
                state.showError(resp.error?.messageKey ?? "plugin.setProjectPolicyFailed", owner: toastOwner)
            }
            return
        case "model.pause", "model.pauseDownload":
            guard !state.modelListRefreshFailed else { return }
            let mid = extraPayload["modelId"] ?? state.liveSelectedModelID ?? ""
            guard !mid.isEmpty else { return }
            let owner = state.beginModelNotice()
            let resp = await router.dispatch(IPCRequestEnvelope(
                command: "model.pause",
                idempotencyKey: UUID().uuidString,
                jsonPayload: ["modelId": .string(mid)]
            ))
            if selection == projectSelectionToken {
                state.showModelResult(.transfer(.pause, succeeded: resp.ok, errorKey: resp.error?.messageKey), owner: owner)
            }
            await refreshModels(router, state: state, owner: owner, selection: selection)
            return
        case "processing.fallback", "processing.fallbackDSP", "processing.reviewStems", "stem.accept":
            let cmd = (command == "processing.fallback" || command == "processing.fallbackDSP") ? "processing.fallback" : "processing.reviewStems"
            let jid = extraPayload["jobId"] ?? state.liveActiveJobID ?? ""
            if cmd == "processing.fallback", jid.isEmpty {
                await handleIntentCommand("intent.apply", extraPayload: ["task": "master_only", "processAfterApply": "true"], state: state)
                return
            }
            guard !jid.isEmpty else { return }
            var body: [String: JSONValue] = ["jobId": .string(jid)]
            if let choice = extraPayload["choice"], !choice.isEmpty { body["choice"] = .string(choice) }
            if let cp = extraPayload["checkpointId"], !cp.isEmpty { body["checkpointId"] = .string(cp) }
            if let tok = extraPayload["confirmationToken"], !tok.isEmpty { body["confirmationToken"] = .string(tok) }
            if let mid = extraPayload["modelId"], !mid.isEmpty { body["modelId"] = .string(mid) }
            let resp = await router.dispatch(IPCRequestEnvelope(
                command: cmd,
                projectId: activeProjectId,
                expectedRevision: activeProjectRevision,
                idempotencyKey: UUID().uuidString,
                jsonPayload: body
            ))
            await refreshQueue(state: state)
            if !resp.ok { state.showError(resp.error.flatMap { $0.messageKey.isEmpty ? nil : $0.messageKey } ?? "processing.failed", owner: toastOwner) }
            return
        case "plugin.ui.picker":
            guard let pid = activeProjectId,
                  let targetId = extraPayload["targetId"], !targetId.isEmpty else { return }
            let effType = extraPayload["effectType"] ?? "parametric_eq"
            let mode = extraPayload["mode"] ?? "manual"
            _ = await router.dispatch(IPCRequestEnvelope(
                command: "plugin.picker",
                projectId: pid,
                expectedRevision: activeProjectRevision,
                jsonPayload: ["targetId": .string(targetId), "effectType": .string(effType), "mode": .string(mode)]
            ))
            await refreshPluginListOnly(state: state)
            return
        case "plugin.ui.addEffect":
            guard let pid = activeProjectId,
                  let targetId = extraPayload["targetId"], !targetId.isEmpty,
                  let iid = extraPayload["installationId"], !iid.isEmpty else { return }
            let mode = extraPayload["mode"] ?? "manual"
            let reqFlag = (extraPayload["required"] ?? "false") == "true"
            let insertIdx = Int64(extraPayload["insertIndex"] ?? "0") ?? 0
            let resp = await router.dispatch(IPCRequestEnvelope(
                command: "plugin.addEffect",
                projectId: pid,
                expectedRevision: activeProjectRevision,
                idempotencyKey: UUID().uuidString,
                jsonPayload: [
                    "targetId": .string(targetId),
                    "installationId": .string(iid),
                    "capabilityId": extraPayload["capabilityId"].map(JSONValue.string) ?? .null,
                    "mode": .string(mode),
                    "required": .bool(reqFlag),
                    "insertIndex": .integer(insertIdx),
                ]
            ))
            guard projectSelectionToken == selection else { return }
            if resp.ok {
                if let rev = resp.result?["revision"].flatMap(Int.init) { activeProjectRevision = rev }
                if let eid = resp.result?["effectId"] { state.liveSelectedEffectID = eid }
                await refreshCurrentProject(state: state)
                if let editorTitle = extraPayload["openGenericEditor"], !editorTitle.isEmpty {
                    state.activePluginModal = .genericEditor(pluginName: editorTitle)
                }
                state.toastMessage = state.t("Đã gắn plugin vào dự án.")
            } else {
                state.showError(resp.error?.messageKey ?? "plugin.addEffectFailed", owner: toastOwner)
            }
            return
        case "plugin.ui.relink":
            guard let pid = activeProjectId,
                  let eid = extraPayload["effectId"], !eid.isEmpty,
                  let iid = extraPayload["installationId"], !iid.isEmpty else { return }
            let resp = await router.dispatch(IPCRequestEnvelope(
                command: "plugin.relink",
                projectId: pid,
                expectedRevision: activeProjectRevision,
                idempotencyKey: UUID().uuidString,
                jsonPayload: ["effectId": .string(eid), "installationId": .string(iid)]
            ))
            guard projectSelectionToken == selection else { return }
            if resp.ok, let rev = resp.result?["revision"].flatMap(Int.init) {
                activeProjectRevision = rev
                await refreshCurrentProject(state: state)
            }
            if resp.ok { state.toastMessage = state.t("Đã liên kết lại plugin.") } else { state.showError(resp.error?.messageKey ?? "operation.failed", owner: toastOwner) }
            return
        case "plugin.ui.setEffectMode", "plugin.ui.setParams", "plugin.ui.setLocks", "plugin.ui.reorderEffect", "plugin.ui.removeEffect", "plugin.ui.replaceEffect", "plugin.ui.editorOpen", "plugin.ui.editorClose", "plugin.ui.resolveRequired":
            let nativeEditorAction = ["plugin.ui.editorOpen", "plugin.ui.editorClose"].contains(command)
            if nativeEditorAction { state.livePluginEditorPending = true }
            defer {
                if nativeEditorAction, projectSelectionToken == selection { state.livePluginEditorPending = false }
                if command == "plugin.ui.setParams", projectSelectionToken == selection, let editID = extraPayload["editToken"],
                   state.livePluginPendingParameterSaves.contains(editID) { state.livePluginCompletedParameterSaves.insert(editID) }
            }
            guard let pid = activeProjectId else { return }
            let cmd = "plugin." + command.dropFirst("plugin.ui.".count)
            var body: [String: JSONValue] = [:]
            if cmd != "plugin.editorClose" && cmd != "plugin.resolveRequired" {
                guard let eid = extraPayload["effectId"], !eid.isEmpty else { return }
                body["effectId"] = .string(eid)
            }
            if cmd == "plugin.setEffectMode" { body["mode"] = .string(extraPayload["mode"] ?? "manual") }
            else if cmd == "plugin.setParams" {
                if let raw = extraPayload["valuesJson"] {
                    guard let values = (try? JSONValue.decode(Data(raw.utf8)))?.object, !values.isEmpty,
                          values.allSatisfy({ !$0.key.isEmpty && $0.value.number.map { $0.isFinite && (0...1).contains($0) } == true }) else {
                        state.showError("plugin.invalidNativeParam", owner: toastOwner); return
                    }
                    body["values"] = .object(values)
                } else {
                    guard let p = extraPayload["paramId"], !p.isEmpty,
                      let v = extraPayload["value"].flatMap(Double.init), v.isFinite else { return }
                    body["values"] = .object([p: .number(min(1.0, max(0.0, v)))])
                }
            } else if cmd == "plugin.setLocks" {
                let effect = state.liveEffects.first { $0.id == extraPayload["effectId"] }
                let parameter = extraPayload["parameterPath"]
                body["locked"] = .bool(parameter == nil ? (extraPayload["locked"] ?? "false") == "true" : effect?.pluginLocked == true)
                body["required"] = .bool(extraPayload["required"].map { $0 == "true" } ?? effect?.pluginRequired ?? false)
                var locks = effect?.nativeParamLocks ?? Set<String>()
                if let parameter { if extraPayload["locked"] == "true" { locks.insert(parameter) } else { locks.remove(parameter) } }
                body["nativeParamLocks"] = .array(locks.sorted().map(JSONValue.string))
            } else if cmd == "plugin.reorderEffect" {
                body["insertIndex"] = .integer(Int64(extraPayload["insertIndex"] ?? "0") ?? 0)
            } else if cmd == "plugin.removeEffect" {
                guard let eid = extraPayload["effectId"], !eid.isEmpty else { return }
                let tok = await router.securityStore.registerConfirmation(action: "plugin.removeEffect", entityID: eid, contentHash: pid)
                body["confirmationToken"] = .string(tok)
            } else if cmd == "plugin.replaceEffect" {
                guard let eid = extraPayload["effectId"], !eid.isEmpty,
                      let iid = extraPayload["installationId"], !iid.isEmpty else { return }
                let tok = await router.securityStore.registerConfirmation(action: "plugin.replaceEffect", entityID: eid, contentHash: iid)
                body["installationId"] = .string(iid)
                body["capabilityId"] = extraPayload["capabilityId"].map(JSONValue.string) ?? .null
                body["confirmationToken"] = .string(tok)
            } else if cmd == "plugin.editorClose" {
                guard let sid = extraPayload["editorSessionId"] ?? activePluginEditorSessionID, !sid.isEmpty else { return }
                body = ["editorSessionId": .string(sid), "apply": .bool((extraPayload["apply"] ?? "true") == "true")]
            } else if cmd == "plugin.resolveRequired" {
                let rawChoice = extraPayload["choice"] ?? "native"
                let validChoice: String = switch rawChoice {
                case "read_only": "bypass"
                case "native_dsp": "native"
                default: ["retry", "native", "bypass", "cancel"].contains(rawChoice) ? rawChoice : "native"
                }
                body = ["resolutionId": .string(extraPayload["resolutionId"] ?? "res"), "choice": .string(validChoice)]
            }
            let resp = await router.dispatch(IPCRequestEnvelope(
                command: cmd,
                projectId: pid,
                expectedRevision: activeProjectRevision,
                idempotencyKey: UUID().uuidString,
                jsonPayload: body
            ))
            guard projectSelectionToken == selection else { return }
            if resp.ok {
                if cmd == "plugin.editorOpen", let sid = resp.result?["editorSessionId"] {
                    if resp.result?["nativeEditorOpened"] == "true" {
                        guard let modal = state.activePluginModal, case .genericEditor = modal,
                              state.liveSelectedEffectID == extraPayload["effectId"] else {
                            await pluginCoordinator?.cancelNativeEditors(projectID: pid)
                            return
                        }
                        activePluginEditorSessionID = sid
                        state.livePluginEditorEffectID = extraPayload["effectId"]
                    }
                } else if cmd == "plugin.editorClose" {
                    activePluginEditorSessionID = nil
                    state.livePluginEditorEffectID = nil
                    if resp.result?["renderStale"] == "true" {
                        state.liveRenderStale = true
                        await refreshCurrentProject(state: state)
                    }
                }
                if let rev = resp.result?["revision"].flatMap(Int.init) {
                    activeProjectRevision = rev
                    await refreshCurrentProject(state: state)
                }
                if cmd == "plugin.replaceEffect" {
                    state.pendingReplaceEffectID = nil
                    if let editorTitle = extraPayload["openGenericEditor"], !editorTitle.isEmpty {
                        state.activePluginModal = .genericEditor(pluginName: editorTitle)
                    }
                }
            } else {
                if cmd == "plugin.editorClose", resp.error?.messageKey == "plugin.editorSessionExpired" {
                    activePluginEditorSessionID = nil; state.livePluginEditorEffectID = nil
                }
                state.showError(resp.error.flatMap { $0.messageKey.isEmpty ? nil : $0.messageKey } ?? "operation.failed", owner: toastOwner)
            }
            return
        case "effect.setMode", "effect.setParams", "effect.reset", "effect.lock", "eq.addBand", "eq.removeBand":
            guard let pid = activeProjectId else { return }
            let trackId = extraPayload["trackId"] ?? state.liveSelectedTrackID ?? state.liveTracks.first?.id ?? ""
            let rawEffectId = extraPayload["effectId"] ?? extraPayload["effectType"] ?? "parametric_eq"
            let persistedMatch = state.liveEffects.first(where: { $0.id == rawEffectId })
            let effectId: String
            guard !trackId.isEmpty || persistedMatch != nil else { state.showError("effect.targetAndRevisionRequired", owner: toastOwner); return }
            if let persistedMatch, let requestedTarget = extraPayload["trackId"], persistedMatch.targetId != requestedTarget {
                state.showError("effect.targetAndRevisionRequired", owner: toastOwner); return
            }
            if persistedMatch != nil || rawEffectId.contains("::") {
                effectId = rawEffectId
            } else {
                effectId = "\(trackId)::\(rawEffectId)"
            }
            let ipcCmd: String
            var body: [String: JSONValue] = ["effectId": .string(effectId)]
            switch command {
            case "effect.setMode":
                ipcCmd = "effect.setMode"
                body["mode"] = .string(extraPayload["mode"] ?? "manual")
            case "effect.setParams":
                ipcCmd = "effect.setParams"
                if let bandID = extraPayload["bandId"] { body["bandId"] = .string(bandID) }
                if let raw = extraPayload["paramsJson"], let decoded = try? JSONValue.decode(Data(raw.utf8)), case .object = decoded {
                    body["params"] = decoded
                } else {
                    body["params"] = .object([:])
                }
            case "effect.reset":
                ipcCmd = "effect.reset"
                let tok = await router.securityStore.registerConfirmation(action: "effect.reset", entityID: effectId, contentHash: pid)
                body["confirmationToken"] = .string(tok)
            case "effect.lock":
                ipcCmd = "effect.lock"
                guard let paramPath = extraPayload["parameterPath"], !paramPath.isEmpty else { return }
                body["parameterPath"] = .string(paramPath)
                body["locked"] = .bool((extraPayload["locked"] ?? "true") == "true")
            case "eq.addBand":
                ipcCmd = "effect.bandAdd"
                let freq = Double(extraPayload["frequency"] ?? "320") ?? 320.0
                let gain = Double(extraPayload["gain"] ?? "-2.0") ?? -2.0
                let q = Double(extraPayload["q"] ?? "1.2") ?? 1.2
                let ftype = extraPayload["filterType"] ?? "bell"
                body["params"] = .object([
                    "parametric_eq.frequency": .number(freq),
                    "parametric_eq.gain": .number(gain),
                    "parametric_eq.q": .number(q),
                    "parametric_eq.filterType": .string(ftype),
                ])
            default:
                ipcCmd = "effect.bandRemove"
                guard let bandId = extraPayload["bandId"], !bandId.isEmpty else {
                    state.toastMessage = state.t("Chưa có dải EQ hợp lệ để xóa.")
                    return
                }
                body["bandId"] = .string(bandId)
            }
            let resp = await router.dispatch(IPCRequestEnvelope(
                command: ipcCmd,
                projectId: pid,
                expectedRevision: activeProjectRevision,
                idempotencyKey: UUID().uuidString,
                jsonPayload: body
            ))
            guard projectSelectionToken == selection else { return }
            if resp.ok {
                if let rev = resp.result?["revision"].flatMap(Int.init) { activeProjectRevision = rev }
                if let eid = resp.result?["effectId"] { state.liveSelectedEffectID = eid }
                await refreshCurrentProject(state: state)
                state.toastMessage = command == "effect.reset" ? state.t("Đã khôi phục thông số mặc định.") : state.t("Đã lưu thay đổi hiệu ứng.")
            } else {
                state.showError(resp.error.flatMap { $0.messageKey.isEmpty ? nil : $0.messageKey } ?? "operation.failed", owner: toastOwner)
            }
            return
        case "automation.deletePoint", "automation.resetSegment", "automation.savePoint":
            guard let pid = activeProjectId else { return }
            let rawOp = extraPayload["operation"] ?? (command == "automation.savePoint" ? "upsert" : (command == "automation.resetSegment" ? "reset" : "remove"))
            var frame = extraPayload["frame"].flatMap(Int64.init) ?? 0
            let hasExplicitFrame = extraPayload["frame"].flatMap(Int64.init) != nil
            let val = Double(extraPayload["value"] ?? "0") ?? 0.0
            let locked = (extraPayload["locked"] ?? "false") == "true"
            let trackId = extraPayload["trackId"] ?? state.liveSelectedTrackID ?? state.liveTracks.first?.id ?? ""
            let targetParam = extraPayload["targetParam"] ?? "gain.db"
            let targetGroup = targetParam.split(separator: ".").first.map(String.init) ?? "gain"
            var effectId = state.liveEffects.first(where: { $0.id == extraPayload["effectId"] && $0.type == targetGroup })?.id
                ?? state.liveEffects.first(where: { $0.targetId == trackId && $0.type == targetGroup })?.id
            var createdEffect = false
            if effectId == nil, !trackId.isEmpty {
                let candidateId = "\(trackId)::\(targetGroup)"
                let createResp = await router.dispatch(IPCRequestEnvelope(
                    command: "effect.setMode",
                    projectId: pid,
                    expectedRevision: activeProjectRevision,
                    idempotencyKey: UUID().uuidString,
                    jsonPayload: ["effectId": .string(candidateId), "mode": .string("manual")]
                ))
                if createResp.ok, projectSelectionToken == selection, let rev = createResp.result?["revision"].flatMap(Int.init) {
                    activeProjectRevision = rev
                    effectId = createResp.result?["effectId"] ?? candidateId
                    createdEffect = true
                }
                guard projectSelectionToken == selection else { return }
            }
            guard let resolvedEffectId = effectId else {
                state.toastMessage = state.t("Chưa có hiệu ứng mục tiêu cho automation.")
                return
            }
            let laneId = extraPayload["laneId"] ?? "lane-\(resolvedEffectId)-\(targetParam)"
            var op = rawOp == "delete" ? "remove" : rawOp
            if op == "remove", !hasExplicitFrame, let db,
               let rows = try? await db.query("SELECT document FROM automation WHERE id=?", params: [.text(laneId)]),
               case .text(let rawDoc) = rows.first?.first,
               let doc = try? JSONValue.decode(Data(rawDoc.utf8)),
               let lastFrame = doc["points"]?.array?.last?["frame"]?.integer {
                frame = lastFrame
            }
            if op == "upsert" {
                var frameExists = false
                if let db,
                   let rows = try? await db.query("SELECT document FROM automation WHERE id=?", params: [.text(laneId)]),
                   case .text(let rawDoc) = rows.first?.first,
                   let doc = try? JSONValue.decode(Data(rawDoc.utf8)),
                   let pts = doc["points"]?.array {
                    frameExists = pts.contains(where: { $0["frame"]?.integer == frame })
                }
                op = frameExists ? "update" : "add"
            } else if !["add", "update", "remove", "reset"].contains(op) {
                op = "add"
            }
            let req = IPCRequestEnvelope(
                command: "automation.edit",
                projectId: pid,
                expectedRevision: activeProjectRevision,
                idempotencyKey: UUID().uuidString,
                jsonPayload: [
                    "laneId": .string(laneId),
                    "operation": .string(op),
                    "point": .object(["frame": .integer(frame), "value": .number(val), "locked": .bool(locked)]),
                ]
            )
            let ctx = NativeAutomationEditContext(projectID: pid, expectedRevision: activeProjectRevision, effectID: resolvedEffectId, targetParam: targetParam)
            let resp = await router.dispatchAutomationFromNative(req, context: ctx)
            guard projectSelectionToken == selection else { return }
            if resp.ok {
                if let rev = resp.result?["revision"].flatMap(Int.init) { activeProjectRevision = rev }
                if op == "add" || op == "update" { state.liveLastAutomationFrame = frame }
                else if op == "remove" || op == "reset" { state.liveLastAutomationFrame = nil }
                await refreshCurrentProject(state: state)
                state.toastMessage = state.t("Đã cập nhật automation.")
            } else {
                if createdEffect { await refreshCurrentProject(state: state) }
                state.showError(resp.error?.messageKey ?? "automation.editFailed", owner: toastOwner)
            }
            return
        case "queue.editDialog":
            guard let id = extraPayload["jobId"], let db else { return }
            do {
                let job = try await db.renderJob(id)
                guard job.state == "queued", let intent = job.document["spec"]?["intent"] else { throw DatabaseError.invalidMutation("queue.onlyPendingEdit") }
                state.liveQueuedIntentJSON = try CanonicalJSON.serialize(intent.foundation)
                state.liveQueuedAutoExport = job.document["outputRequirements"]?["enabled"] == .bool(true)
                state.liveEditingQueueJobID = id
                state.activeDialog = .a136_batch_job
            } catch { state.showError(error.localizedDescription, owner: toastOwner) }
            return
        case "queue.saveJob":
            guard let db, let jid = extraPayload["jobId"], !jid.isEmpty else { return }
            let targetPid = state.queueJobs.first(where: { $0.id == jid })?.projectID ?? activeProjectId
            guard let pid = targetPid, !pid.isEmpty else { return }
            do {
                let job = try await db.renderJob(jid, projectID: pid)
                guard job.state == "queued", let snapshotIntent = job.document["spec"]?["intent"] else { throw DatabaseError.invalidMutation("queue.notEditable") }
                var currentIntent = snapshotIntent
                if var intentObj = currentIntent.object {
                    if let mode = extraPayload["mode"], ["fast", "smart", "professional"].contains(mode) {
                        intentObj["mode"] = .string(mode)
                    }
                    if let style = extraPayload["styleTarget"], !style.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        intentObj["styleTarget"] = .string(style)
                    }
                    currentIntent = .object(intentObj)
                }
                let snapshotRows = try await db.query("SELECT document FROM snapshots WHERE hash=?",params:[.text(job.snapshotHash)])
                guard case .text(let snapshotRaw) = snapshotRows.first?.first else { throw DatabaseError.invalidMutation("queue.snapshotMissing") }
                let frozenRate = try JSONValue.decode(Data(snapshotRaw.utf8))["project"]?["sampleRate"]?.integer ?? 48000
                var output = job.document["outputRequirements"] ?? .object(["enabled":.bool(false)])
                if extraPayload["autoExport"] == "true" {
                    if output["spec"] == nil {
                        let task = currentIntent["task"]?.string ?? "mix_master"
                        let token: String, filename: String, format: String
                        if task == "separate_only" {
                            let panel = NSOpenPanel();panel.canChooseFiles=false;panel.canChooseDirectories=true;panel.allowsMultipleSelection=false
                            guard panel.runModal() == .OK, let url = panel.url else { return }
                            token = await router.securityStore.registerURL(url); filename="AutoMix_stems.wav";format="wav"
                        } else {
                            let panel = NSSavePanel(); panel.allowedContentTypes = [.wav,.mp3,.mpeg4Audio]; panel.nameFieldStringValue = "AutoMix.wav"
                            guard panel.runModal() == .OK, let url = panel.url else { return }
                            let ext = url.pathExtension.lowercased()
                            format = ext == "mp3" ? "mp3" : (["m4a","aac"].contains(ext) ? "aac" : "wav")
                            token = await router.securityStore.registerExportDestination(url);filename=url.lastPathComponent
                        }
                        let outputType = task == "separate_only" ? "separated_stems" : (task == "mix_only" ? "premaster" : (task == "restore_only" ? "restored_audio" : "master"))
                        output = .object(["enabled":.bool(true),"spec":.object(["outputTypes":.array([.string(outputType)]),"format":.string(format),"rate":.integer(["mp3","aac"].contains(format) ? min(frozenRate,48000) : frozenRate),"channels":.integer(2),"bitDepth":.integer(24),"destinationToken":.string(token),"filename":.string(filename),"collisionPolicy":.string("ask")])])
                    } else { var value = output.object!;value["enabled"] = .bool(true); output = .object(value) }
                } else { output = .object(["enabled":.bool(false)]) }
                let resp = await router.dispatch(IPCRequestEnvelope(
                    command: "queue.edit",
                    projectId: pid,
                    expectedRevision: pid == activeProjectId ? activeProjectRevision : nil,
                    idempotencyKey: UUID().uuidString,
                    jsonPayload: ["jobId": .string(jid), "intent": currentIntent, "outputRequirements":output]
                ))
                await refreshQueue(state: state)
                if resp.ok { state.toastMessage = state.t("Đã cập nhật công việc hàng đợi.") } else { state.showError(resp.error?.messageKey ?? "queue.editFailed", owner: toastOwner) }
            } catch {
                state.showError(error.localizedDescription, owner: toastOwner)
            }
            return
        case "plugin.ui.log":
            guard let installation = extraPayload["installationId"], installation == state.livePluginLogInstallationID else { return }
            let selection = UUID(); pluginLogSelection = selection
            let result = await router.dispatch(IPCRequestEnvelope(command: "plugin.log", jsonPayload: ["installationId": .string(installation), "diagnosticId": .null]))
            guard pluginLogSelection == selection, state.livePluginLogInstallationID == installation else { return }
            if result.ok, let diagnostic = result.result?["diagnosticId"], let text = result.result?["summary"] {
                state.livePluginLogDiagnosticID = diagnostic
                state.livePluginLogText = text + (result.result?["truncated"] == "true" ? "\n… Nhật ký dài; xuất tệp để xem đầy đủ." : "")
            } else {
                state.livePluginLogDiagnosticID = nil
                state.livePluginLogText = "Chưa đọc được nhật ký đã kiểm chứng cho plugin này."
            }
            return
        case "plugin.ui.exportLog":
            guard let diagnostic = extraPayload["diagnosticId"], !diagnostic.isEmpty, diagnostic == state.livePluginLogDiagnosticID else { return }
            let panel = NSSavePanel(); panel.nameFieldStringValue = "plugin-diagnostic.log"; panel.allowedContentTypes = [.plainText]
            guard panel.runModal() == .OK, let url = panel.url, state.livePluginLogDiagnosticID == diagnostic else { return }
            let token = await router.securityStore.registerExportDestination(url)
            let result = await router.dispatch(IPCRequestEnvelope(command: "plugin.exportLog", idempotencyKey: UUID().uuidString,
                jsonPayload: ["diagnosticId": .string(diagnostic), "destinationToken": .string(token)]))
            if result.ok { state.toastMessage = String(format: state.t("Đã xuất nhật ký: %@"), url.lastPathComponent) } else { state.showError(result.error?.messageKey ?? "plugin.logExportFailed", owner: toastOwner) }
            return
        case "plugin.ui.closeDetail", "plugin.ui.copyLog", "plugin.ui.selectRows":
            // Pure local UI actions (no backend IPC needed)
            return
        default:
            break
        }

        let commandProject = activeProjectId
        let mapped = mapUICommand(command, extraPayload: extraPayload, state: state)
        let controlsJob = ["processing.pause", "processing.resume", "processing.cancel", "processing.retry"].contains(mapped.command)
        let targetProject = controlsJob ? state.queueJobs.first(where: { $0.id == mapped.payload["jobId"] })?.projectID ?? commandProject : commandProject
        let request:IPCRequestEnvelope
        if ["track.setGain","track.setPan","track.setMute","track.setOffset","track.setRole","track.setRouting","playback.setAudition","playback.selectAB","playback.setMonitorGain"].contains(mapped.command) || mapped.command.hasPrefix("queue.") || ["processing.pause", "processing.resume", "processing.cancel", "processing.retry"].contains(mapped.command) {
            var body=mapped.payload.mapValues(JSONValue.string)
            for key in ["gainDb","pan","loudnessMatchDB"] { if let value=mapped.payload[key].flatMap(Double.init),value.isFinite { body[key] = .number(value) } }
            if let value=mapped.payload["offsetFrames"].flatMap(Int64.init) { body["offsetFrames"] = .integer(value) }
            if mapped.command == "queue.reorder", let raw = mapped.payload["orderedJobIds"], let ids = try? JSONValue.decode(Data(raw.utf8)).array { body["orderedJobIds"] = .array(ids) }
            if let raw=mapped.payload["renderMute"],["true","false"].contains(raw) { body["renderMute"] = .bool(raw=="true") }
            if let raw=mapped.payload["timeSync"],["true","false"].contains(raw) { body["timeSync"] = .bool(raw=="true") }
            request=IPCRequestEnvelope(command:mapped.command,projectId:targetProject,expectedRevision:controlsJob ? nil : activeProjectRevision,idempotencyKey:UUID().uuidString,jsonPayload:body)
        } else {
            var body = mapped.payload.mapValues(JSONValue.string)
            if ["project.saveCopy", "project.relink", "project.inspect"].contains(mapped.command), let pid = commandProject { body["projectId"] = .string(pid) }
            request=IPCRequestEnvelope(command:mapped.command,projectId:commandProject,expectedRevision:activeProjectRevision,idempotencyKey:UUID().uuidString,jsonPayload:body)
        }
        var scoped = player?.scopePlayback(request) ?? request
        if mapped.command == "playback.selectAB" { scoped.nativeLoudnessMatching = state.isLoudnessMatched }
        let requiresFeedback = mapped.command == "appUpdate.check" || mapped.command == "runtime.install"
        let noticeRevision = requiresFeedback ? state.beginManualNotice() : nil
        let resp = await router.dispatch(scoped)
        if mapped.command.hasPrefix("queue.") || ["processing.pause", "processing.resume", "processing.cancel", "processing.retry"].contains(mapped.command) { await refreshQueue(state: state) }
        guard activeProjectId == commandProject, projectSelectionToken == selection else { return }
        if let noticeRevision {
            guard state.noticeRevision == noticeRevision else { return }
            if resp.ok, let message = StudioStrings.manualNotice(command: mapped.command,
                    status: resp.result?["status"], language: state.language) {
                state.toastMessage = message
                return
            }
        }
        if mapped.command == "playback.setAudition" || mapped.command == "playback.selectAB" {
            guard let player, player.isCurrentPlayback(scoped) else { return }
            syncPlayback(state)
        }
        if resp.ok {
            if let revStr = resp.result?["revision"], let rev = Int(revStr) {
                activeProjectRevision = rev
            }
            if mapped.command.hasPrefix("track.") || mapped.command.hasPrefix("effect.") || mapped.command=="routing.edit" || mapped.command=="automation.edit" || mapped.command=="project.rename" {
                await refreshCurrentProject(state:state)
            }
            if mapped.command == "playback.pause" || mapped.command == "playback.stop" { state.isPlaying = false }
            if mapped.command == "version.list", let vj = resp.result?["versionsJson"] {
                parseVersionsJson(vj, state: state, toastOwner: toastOwner)
            }
        } else if let err = resp.error {
            if mapped.command.hasPrefix("track.") { await refreshCurrentProject(state:state) }
            state.showError(err.messageKey, owner: toastOwner)
        }
    }

    private func mapUICommand(_ raw: String, extraPayload: [String: String], state: StudioUIState) -> (command: String, payload: [String: String]) {
        var payload = extraPayload
        if ["job.cancel","processing.cancel","processing.pause","processing.resume"].contains(raw),payload["jobId"]==nil { payload["jobId"]=state.liveActiveJobID }
        if raw.hasPrefix("plugin.ui.") {
            let stripped = "plugin." + raw.dropFirst("plugin.ui.".count)
            return (stripped, payload)
        }
        switch raw {
        case "project.save":
            if payload["name"] == nil { payload["name"] = state.selectedProjectName }
            return ("project.save", payload)
        case "mixer.mute", "track.mute":
            return ("track.setMute", payload)
        case "mixer.pan":
            return ("track.setPan", payload)
        case "mixer.solo", "track.solo":
            return ("playback.setAudition", payload)
        case "eq.addBand":
            return ("effect.bandAdd", payload)
        case "eq.removeBand":
            return ("effect.bandRemove", payload)
        case "automation.deletePoint", "automation.resetSegment", "automation.savePoint":
            return ("automation.edit", payload)
        case "processing.fallbackDSP":
            return ("processing.fallback", payload)
        case "job.cancel":
            return ("processing.cancel", payload)
        case "pitch.allow":
            payload["kind"] = "pitch"
            payload["allowed"] = "true"
            return ("consent.set", payload)
        case "timing.allow":
            payload["kind"] = "timing"
            payload["allowed"] = "true"
            return ("consent.set", payload)
        case "track.remove":
            return ("asset.remove", payload)
        case "model.pauseDownload":
            return ("model.pause", payload)
        case "model.lifecycleAction":
            return ("model.list", payload)
        case "notification.markRead":
            return ("notification.read", payload)
        case "queue.saveJob":
            return ("queue.edit", payload)
        case "stem.accept":
            return ("processing.reviewStems", payload)
        case "intent.reset":
            return ("intent.parse", ["text": ""])
        case "import.confirm", "import.confirmRoles":
            return ("ui.dismiss", payload)
        case "dialog.confirm", "state.viewDetails", "detail.rowAction", "table.select",
             "export.overwrite", "export.saveNewName", "export.saveCodec", "export.restored", "export.reveal":
            return ("ui.navigate", payload)
        default:
            return (raw, payload)
        }
    }

    @discardableResult private func refreshPresets(state:StudioUIState, noticeOwner: Int? = nil) async -> Bool {
        guard let router else { return false }
        let noticeOwner = noticeOwner ?? state.captureToastOperation()
        let result=await router.dispatch(IPCRequestEnvelope(command:"preset.list",jsonPayload:[:]))
        guard result.ok,let raw=result.result?["presetsJson"],let rows=try? JSONValue.decode(Data(raw.utf8)).array else { state.showError(result.error?.messageKey ?? "preset.listFailed", owner: noticeOwner);return false }
        state.livePresets=rows.compactMap { row in
            guard let id=row["id"]?.string,let name=row["name"]?.string else { return nil }
            return LivePresetItem(id:id,name:name,detail:"\(row["intent"]?["task"]?.string ?? "") · \(row["intent"]?["styleTarget"]?.string ?? "")")
        }
        return true
    }

    private func handlePresetCommand(_ command:String,payload:[String:String],state:StudioUIState) async {
        let toastOwner = state.captureToastOperation()
        guard let router,let db else { return }
        if command=="preset.list" { await refreshPresets(state:state);return }
        if command == "preset.import" {
            let panel = NSOpenPanel(); panel.allowedContentTypes = [.json]; panel.allowsMultipleSelection = false
            guard panel.runModal() == .OK, let url = panel.url else { return }
            let owner = state.beginToastOperation()
            let accessing = url.startAccessingSecurityScopedResource()
            defer { if accessing { url.stopAccessingSecurityScopedResource() } }
            do {
                guard ((try FileManager.default.attributesOfItem(atPath:url.path)[.size] as? NSNumber)?.int64Value ?? Int64.max) <= 1_048_576 else { throw DatabaseError.invalidMutation("preset.importTooLarge") }
                let value = try JSONValue.decode(Data(contentsOf:url))
                let clean = try await db.sanitizeImportedPreset(value)
                guard let name = clean["name"]?.string else { return }
                let response = await router.dispatch(IPCRequestEnvelope(command:"preset.save",idempotencyKey:UUID().uuidString,jsonPayload:["name":.string(name),"intent":clean["intent"] ?? .null,"importedPreset":clean]))
                if response.ok {
                    let refreshed = await refreshPresets(state:state, noticeOwner:owner)
                    if refreshed, state.ownsToastOperation(owner) { state.toastMessage=state.t("Đã nhập cấu hình.") }
                }
                else { state.showError(response.error?.messageKey ?? "preset.importFailed", owner:owner) }
            } catch { state.showError(error.localizedDescription, owner:owner) }
            return
        }
        guard !state.livePresetBusy else { return }
        state.livePresetBusy=true
        defer { state.livePresetBusy=false }
        let projectID=activeProjectId,selection=projectSelectionToken,revision=activeProjectRevision
        do {
            let presetID=payload["presetId"] ?? payload["id"]
            var body:[String:JSONValue] = [:]
            if let presetID { body["presetId"] = .string(presetID) }
            if command=="preset.save" || command=="preset.replace" {
                guard let pid=projectID,let name=payload["name"],!name.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty else { state.toastMessage=state.t("Nhập tên cấu hình và chọn dự án.");return }
                let current=try await db.projectIntent(projectID:pid)
                guard projectSelectionToken==selection,current.revision==revision else { state.showError("project.staleRevision", owner: toastOwner);return }
                var intent=current.intent.object!
                if state.liveIntentDraftRevision==revision,let draft=state.liveIntentDraftJSON,let value=try JSONValue.decode(Data(draft.utf8)).object,state.liveIntentStatus=="INTENT_OK" || state.liveIntentStatus=="DRAFT_CHANGED" { intent=value }
                if state.liveIntentGoalsDirty { intent["goals"] = .object(state.liveIntentGoals.mapValues { .integer(Int64($0)) }) }
                body["name"] = .string(name);body["intent"] = .object(intent)
            }
            if command=="preset.rename" {
                guard let presetID else { state.toastMessage=state.t("Chọn cấu hình cần đổi tên.");return }
                let alert=NSAlert();alert.messageText=state.t("Đổi tên cấu hình")
                let field=NSTextField(string:state.livePresets.first { $0.id==presetID }?.name ?? "")
                field.frame=NSRect(x:0,y:0,width:300,height:24);alert.accessoryView=field
                alert.addButton(withTitle:state.t("Lưu"));alert.addButton(withTitle:state.t("Hủy"))
                guard alert.runModal() == .alertFirstButtonReturn else { return }
                body["name"] = .string(field.stringValue)
            }
            if command=="preset.replace" || command=="preset.delete" {
                guard let presetID else { state.toastMessage=state.t("Chọn cấu hình cần thay đổi.");return }
                let hash=try await db.presetContentHash(id:presetID)
                let alert=NSAlert();alert.messageText=command=="preset.delete" ? state.t("Xóa cấu hình?"):state.t("Thay thế cấu hình?")
                alert.informativeText=state.livePresets.first { $0.id==presetID }?.name ?? presetID
                alert.addButton(withTitle:state.t("Hủy"));alert.addButton(withTitle:state.t(command=="preset.delete" ? "Xóa":"Thay thế"))
                guard alert.runModal() == .alertSecondButtonReturn else { return }
                body["confirmationToken"] = .string(await router.securityStore.registerConfirmation(action:command,entityID:presetID,contentHash:hash))
            }
            var response=await router.dispatch(IPCRequestEnvelope(command:command,projectId:projectID,expectedRevision:revision,idempotencyKey:UUID().uuidString,jsonPayload:body))
            if command=="preset.save",response.error?.messageKey=="preset.nameConflict",let name=body["name"]?.string {
                await refreshPresets(state:state)
                let key=name.trimmingCharacters(in:.whitespacesAndNewlines).precomposedStringWithCanonicalMapping.lowercased()
                if let existing=state.livePresets.first(where: { $0.name.precomposedStringWithCanonicalMapping.lowercased()==key }) {
                    let hash=try await db.presetContentHash(id:existing.id)
                    let alert=NSAlert();alert.messageText=state.t("Cấu hình đã tồn tại")
                    alert.informativeText=String(format: state.t("Thay thế cấu hình “%@” bằng mục tiêu và thông số đang lưu?"), existing.name)
                    alert.addButton(withTitle:state.t("Hủy"));alert.addButton(withTitle:state.t("Thay thế"))
                    guard alert.runModal() == .alertSecondButtonReturn,projectSelectionToken==selection else { return }
                    body["presetId"] = .string(existing.id)
                    body["confirmationToken"] = .string(await router.securityStore.registerConfirmation(action:"preset.replace",entityID:existing.id,contentHash:hash))
                    response=await router.dispatch(IPCRequestEnvelope(command:"preset.replace",projectId:projectID,expectedRevision:revision,idempotencyKey:UUID().uuidString,jsonPayload:body))
                }
            }
            guard response.ok else { state.showError(response.error?.messageKey ?? "preset.failed");return }
            if command=="preset.apply",projectSelectionToken==selection,let pid=projectID,let graph=response.result?["graphJson"],let next=response.result?["revision"].flatMap(Int.init) {
                let route=state.currentRoute
                player?.stop()
                try state.hydrateLiveProject(id:pid,name:state.selectedProjectName,graphJSON:graph)
                try? player?.loadFiles(originalURL: state.liveTracks.first.map { URL(fileURLWithPath: $0.path) }, processedURL: nil)
                syncPlayback(state)
                state.isPlaying = false
                activeProjectRevision=next
                if case .results=route { state.currentRoute = .results(stale:true) } else { state.currentRoute=route }
            }
            if command=="preset.save" || command=="preset.replace" { state.activeDialog=nil }
            state.toastMessage=state.t("Đã cập nhật cấu hình.")
            await refreshHistory(state:state)
            await refreshPresets(state:state)
        } catch { state.showError(error.localizedDescription) }
    }

    private func saveProcessingDialog(reference: Bool, payload: [String: String], state: StudioUIState) async {
        let toastOwner = state.captureToastOperation()
        let dialog: ArtboardID = reference ? .a34_reference : .a33_advanced_processing
        guard state.activeDialog == dialog, let db, let router, let pid = activeProjectId,
              !state.liveIntentApplying else { return }
        let selection = projectSelectionToken, revision = activeProjectRevision
        guard payload["projectId"] == pid, payload["revision"] == String(revision) else {
            state.showError("project.staleRevision", owner: toastOwner); return
        }
        state.liveIntentApplying = true
        defer { if projectSelectionToken == selection { state.liveIntentApplying = false } }
        do {
            let current = try await db.projectIntent(projectID: pid)
            guard projectSelectionToken == selection, state.activeDialog == dialog else { return }
            guard current.revision == revision, var draft = current.intent.object else {
                state.showError("project.staleRevision", owner: toastOwner); return
            }
            let context: NativeIntentEdit
            if reference {
                guard let path = state.liveReferencePath, !path.isEmpty, path == payload["path"],
                      let strength = payload["strength"].flatMap(Int64.init), (0...100).contains(strength),
                      let preserve = payload["preserveDynamics"].flatMap(Bool.init) else {
                    state.toastMessage = state.t("Chưa chọn file tham chiếu"); return
                }
                let token = await router.securityStore.stageReferenceURL(URL(fileURLWithPath: path))
                draft["referenceStrength"] = .integer(strength)
                context = .reference(fileToken: token, preserveDynamics: preserve)
            } else {
                guard let policy = payload["policy"], let raw = payload["modes"],
                      let intensity = payload["intensity"].flatMap(Int64.init), (0...100).contains(intensity) else {
                    state.showError("intent.applyFailed"); return
                }
                let modes = try JSONDecoder().decode([String: String].self, from: Data(raw.utf8))
                draft["intensity"] = .integer(intensity)
                context = .advanced(policy: policy, modes: modes)
            }
            guard projectSelectionToken == selection, state.activeDialog == dialog else {
                if case let .reference(token, _) = context { await router.securityStore.finishReferenceURL(token, committed: false) }
                return
            }
            let request = IPCRequestEnvelope(command: "intent.apply", projectId: pid, expectedRevision: revision,
                idempotencyKey: UUID().uuidString, jsonPayload: ["intent": .object(draft)])
            let result = await router.dispatchIntentFromNative(request, edit: context)
            if case let .reference(token, _) = context { await router.securityStore.finishReferenceURL(token, committed: result.ok) }
            guard projectSelectionToken == selection else { return }
            guard result.ok, let next = result.result?["revision"].flatMap(Int.init),
                  let json = result.result?["intentJson"] else {
                state.showError(result.error?.messageKey ?? "intent.applyFailed")
                return
            }
            activeProjectRevision = next
            try state.setIntentDraft(json: json, status: "INTENT_OK", sourceText: "", revision: next)
            await refreshCurrentProject(state: state)
            guard projectSelectionToken == selection, state.activeDialog == dialog else { return }
            guard state.liveProjectRevision == next else { state.showError("project.staleRevision", owner: toastOwner); return }
            state.activeDialog = nil
            state.toastMessage = state.t(reference ? "Đã áp dụng nhạc tham chiếu" : "Đã lưu thiết lập xử lý nâng cao")
        } catch {
            if projectSelectionToken == selection { state.showError(error.localizedDescription) }
        }
    }

    private func handleIntentCommand(_ command:String,extraPayload:[String:String],state:StudioUIState) async {
        let toastOwner = state.captureToastOperation()
        guard let router,let pid=activeProjectId,!state.liveIntentApplying else { return }
        let revision=activeProjectRevision,selection=projectSelectionToken,token=UUID()
        intentActionToken=token
        let applying=command=="intent.apply"
        let text=extraPayload["text"] ?? ""
        var editedGoals: [String: Int]?
        if applying { state.liveIntentApplying=true }
        defer { if projectSelectionToken==selection && intentActionToken==token { state.liveIntentApplying=false } }
        do {
            let draft:JSONValue
            if applying, extraPayload["task"] != nil, let db {
                let current = try await db.projectIntent(projectID: pid)
                guard projectSelectionToken == selection, intentActionToken == token else { return }
                guard current.revision == revision else { state.showError("project.staleRevision", owner: toastOwner); return }
                draft = current.intent
            } else if applying,state.liveProjectId==pid,let json=state.liveIntentDraftJSON,state.liveIntentSourceText==text,state.liveIntentDraftRevision==revision,state.liveIntentStatus=="INTENT_OK" || state.liveIntentStatus=="DRAFT_CHANGED" {
                // Slider edits belong only to this draft. New text uses persisted goals.
                if state.liveIntentGoalsDirty { editedGoals=state.liveIntentGoals }
                draft=try JSONValue.decode(Data(json.utf8))
            } else {
                let input=text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty
                    ? ["vocal","bass","space","punch"].map { "\($0) \(state.liveIntentGoals[$0] ?? 50)%" }.joined(separator:", ") : text
                let parsed=await router.dispatch(IPCRequestEnvelope(command:"intent.parse",projectId:pid,jsonPayload:["text":.string(input),"locale":.string(state.language == .vi ? "vi":"en")]))
                guard projectSelectionToken==selection,intentActionToken==token else { return }
                guard activeProjectRevision==revision else { state.showError("project.staleRevision", owner: toastOwner);return }
                guard parsed.ok,let json=parsed.result?["intentJson"] else { state.showError(parsed.error?.messageKey ?? "intent.parseFailed");return }
                let status=parsed.result?["status"] ?? "INTENT_UNSUPPORTED"
                guard status == "INTENT_OK" else {
                    state.toastMessage = String(format: state.t("Yêu cầu cần làm rõ: %@"), status)
                    return
                }
                try state.setIntentDraft(json:json,status:status,sourceText:text,revision:revision)
                draft=try JSONValue.decode(Data(json.utf8))
            }
            guard projectSelectionToken==selection,intentActionToken==token else { return }
            guard applying else { state.toastMessage=String(format: state.t("Đã phân tích yêu cầu: %@"), state.liveIntentStatus ?? "");return }
            guard var intent=draft.object else { throw CocoaError(.coderReadCorrupt) }
            if let task = extraPayload["task"] {
                guard ["mix_master", "mix_only", "master_only", "restore_only", "separate_only"].contains(task) else {
                    state.showError("intent.applyFailed"); return
                }
                intent["task"] = .string(task)
            } else if let editedGoals { intent["goals"] = .object(editedGoals.mapValues { .integer(Int64($0)) }) }
            let response=await router.dispatch(IPCRequestEnvelope(command:"intent.apply",projectId:pid,expectedRevision:revision,idempotencyKey:UUID().uuidString,jsonPayload:["intent":.object(intent)]))
            guard projectSelectionToken==selection,intentActionToken==token else { return }
            guard response.ok,let next=response.result?["revision"].flatMap(Int.init),let json=response.result?["intentJson"] else { state.showError(response.error?.messageKey ?? "intent.applyFailed");return }
            activeProjectRevision=next
            try state.setIntentDraft(json:json,status:"INTENT_OK",sourceText:text,revision:next)
            state.liveSelectedMasteringProfile=intent["styleTarget"]?.string ?? state.liveSelectedMasteringProfile
            if extraPayload["task"] != nil, state.currentRoute == .tableOrDetail(.a92_processing_modes) {
                state.currentRoute = .overview(state.liveOverviewVariant)
            }
            state.toastMessage=state.t("Đã lưu tinh chỉnh.")
            await refreshCurrentProject(state:state)
            guard projectSelectionToken==selection else { return }
            if extraPayload["processAfterApply"]=="true" { await runMixAndMaster(state:state,profile:state.liveSelectedMasteringProfile,intentJSON:json) }
        } catch { if projectSelectionToken==selection && intentActionToken==token { state.showError(error.localizedDescription) } }
    }

    private func roleChoices(_ graph: JSONValue) throws -> [LiveRoleChoice] {
        try (graph["tracks"]?.array ?? []).compactMap { row in
            guard let id = row["id"]?.string, let raw = row["document"]?.string else { throw DatabaseError.scopeMismatch }
            let doc = try JSONValue.decode(Data(raw.utf8))
            if doc["renderMute"] == .bool(true) || doc["muted"] == .bool(true) || doc["muted"]?.integer == 1 { return nil }
            return LiveRoleChoice(id: id, name: doc["name"]?.string ?? id,
                role: doc["role"]?.string ?? "other", locked: doc["roleLocked"] == .bool(true) || doc["roleLocked"]?.integer == 1)
        }
    }

    private func reloadRoleDraft(state: StudioUIState) async throws {
        guard let db, let pid = activeProjectId, pid == state.liveRoleProjectID else { throw DatabaseError.scopeMismatch }
        let context = state.liveRoleContext, selection = projectSelectionToken
        let graph = try JSONValue.decode(Data(try await db.projectArchive(projectID: pid).json().utf8))
        guard activeProjectId == pid, projectSelectionToken == selection, state.liveRoleContext == context else { throw DatabaseError.scopeMismatch }
        let choices = try roleChoices(graph), ids = Set(choices.map(\.id))
        state.liveRoleDraft = state.liveRoleDraft.filter { ids.contains($0.key) }
        state.liveRoleEdited.formIntersection(ids)
        for row in choices where state.liveRoleDraft[row.id] == nil { state.liveRoleDraft[row.id] = row.role }
        state.liveRoleChoices = choices
        state.liveRoleRevision = graph["projects"]?.array?.first?["revision"]?.integer.flatMap(Int.init(exactly:))
        state.liveRoleNeedsReload = false
    }

    /// Returns immediately after opening the dialog; never hold mutationTail for user input.
    func prepareRoleConfirmation(intent: JSONValue, profile: String, state: StudioUIState) async throws -> Bool {
        guard let db, let pid = activeProjectId, ["mix_only", "mix_master"].contains(intent["task"]?.string ?? "") else { return false }
        if state.activeDialog == .a31_track_classify, state.liveRoleProjectID == pid { return true }
        let selection = projectSelectionToken, revision = activeProjectRevision
        let graph = try JSONValue.decode(Data(try await db.projectArchive(projectID: pid).json().utf8))
        guard projectSelectionToken == selection, activeProjectId == pid else { throw DatabaseError.scopeMismatch }
        guard graph["projects"]?.array?.first?["type"] == .string("beat_vocal") else { return false }
        let choices = try roleChoices(graph)
        guard choices.contains(where: { !$0.locked }) else { return false }
        let current = try await db.projectIntent(projectID: pid)
        guard projectSelectionToken == selection, activeProjectRevision == revision, current.revision == revision,
              graph["projects"]?.array?.first?["revision"]?.integer == Int64(revision) else {
            throw DatabaseError.invalidMutation("project.staleRevision")
        }
        try ProjectIntent.validate(intent, repoRoot: RegistryLoader.locateRepoRoot())
        let registry = try JSONValue.decode(Data(contentsOf: RegistryLoader.locateRepoRoot().appendingPathComponent("registries/role_profiles.json")))
        let context = UUID()
        state.liveRoleChoices = choices; state.liveRoleDraft = Dictionary(uniqueKeysWithValues: choices.map { ($0.id,$0.role) })
        state.liveRoleEdited = []; state.liveRoleOptions = registry.object?.keys.sorted() ?? []
        state.liveRoleProjectID = pid; state.liveRoleRevision = revision; state.liveRoleContext = context
        state.liveRoleAttempt = UUID(); state.liveRoleNeedsReload = false
        state.liveRoleApplying = false; state.liveRoleCommitted = false; state.liveRoleMessage = nil
        pendingRoleProcessing = PendingRoleProcessing(context: context, selection: selection, project: pid,
            intent: intent, baseIntent: current.intent, profile: profile, revision: revision)
        state.activeDialog = .a31_track_classify
        return true
    }

    private func confirmRoleDraft(attempt: UUID, neutral: Bool, state: StudioUIState) async {
        guard let router, let db, let pid = activeProjectId, state.liveRoleProjectID == pid,
              let context = state.liveRoleContext, let revision = state.liveRoleRevision, !state.liveRoleApplying else { return }
        let selection = projectSelectionToken
        state.liveRoleApplying = true; state.liveRoleMessage = nil
        defer { if state.liveRoleContext == context {
            state.liveRoleApplying = false
            state.liveRoleAttempt = UUID()
        } }
        do {
            if !state.liveRoleCommitted && state.liveRoleNeedsReload {
                guard await refreshCurrentProject(state: state) else { throw DatabaseError.invalidMutation("operation.failed") }
                try await reloadRoleDraft(state: state)
                if state.liveRoleContext == context {
                    state.liveRoleMessage = "Dự án hoặc vai trò đã thay đổi. Các lựa chọn còn hợp lệ được giữ lại; hãy kiểm tra và xác nhận lại."
                }
                return // Reload never implies a new approval to write.
            }
            if !state.liveRoleCommitted {
                let edits: [JSONValue] = state.liveRoleChoices.filter { !$0.locked }.map { row in
                    let role = neutral && !state.liveRoleEdited.contains(row.id) ? "other" : state.liveRoleDraft[row.id] ?? row.role
                    return .object(["trackId": .string(row.id), "role": .string(role)])
                }
                if !edits.isEmpty {
                    let response = await router.dispatch(IPCRequestEnvelope(command: "track.setRoles", projectId: pid,
                        expectedRevision: revision, idempotencyKey: attempt.uuidString, jsonPayload: ["roles": .array(edits)]))
                    guard projectSelectionToken == selection, state.liveRoleContext == context else { return }
                    guard response.ok, let next = response.result?["revision"].flatMap(Int.init) else {
                        state.liveRoleNeedsReload = true
                        if await refreshCurrentProject(state: state) { try await reloadRoleDraft(state: state) }
                        if state.liveRoleContext == context {
                            state.liveRoleMessage = "Dự án hoặc vai trò đã thay đổi. Các lựa chọn còn hợp lệ được giữ lại; hãy kiểm tra và xác nhận lại."
                        }
                        return
                    }
                    activeProjectRevision = next; state.liveRoleRevision = next
                }
                state.liveRoleCommitted = true
            }
            guard await refreshCurrentProject(state: state), projectSelectionToken == selection,
                  state.liveRoleContext == context else {
                if state.liveRoleContext == context { state.liveRoleMessage = "Đã lưu vai trò, nhưng chưa tải lại dự án. Hãy tải lại." }
                return
            }
            let current = try await db.projectIntent(projectID: pid)
            guard projectSelectionToken == selection, state.liveRoleContext == context else { return }
            let pending = pendingRoleProcessing
            if let pending, pending.context == context {
                guard pending.selection == selection, pending.project == pid, current.intent == pending.baseIntent,
                      current.revision == activeProjectRevision else {
                    state.liveRoleMessage = "Đã lưu vai trò. Ý đồ xử lý đã thay đổi; hãy đóng hộp thoại và thực hiện lại thao tác."
                    return
                }
                try ProjectIntent.validate(pending.intent, repoRoot: RegistryLoader.locateRepoRoot())
                if state.liveIntentDraftRevision == pending.revision { state.liveIntentDraftRevision = current.revision }
            }
            pendingRoleProcessing = nil
            state.liveRoleApplying = false; state.cancelRoleDraft()
            if let pending, pending.context == context {
                let json = try CanonicalJSON.serialize(pending.intent.foundation)
                await runMixAndMaster(state: state, profile: pending.profile, intentJSON: json)
            }
        } catch {
            if projectSelectionToken == selection, state.liveRoleContext == context {
                state.liveRoleMessage = state.liveRoleCommitted
                    ? "Đã lưu vai trò, nhưng chưa tải lại dự án. Hãy tải lại."
                    : (state.liveRoleNeedsReload ? "Chưa tải lại được vai trò. Các lựa chọn chưa lưu được giữ lại; hãy tải lại."
                       : "Không thể lưu vai trò. Các lựa chọn chưa lưu được giữ lại.")
            }
        }
    }

    func runMixAndMaster(state: StudioUIState, profile: String = "balanced", intentJSON:String? = nil) async {
        guard let router else { return }
        guard !state.liveTracks.isEmpty else {
            state.toastMessage = state.t("Hãy nhập ít nhất 1 tệp âm thanh trước khi Mix & Master.")
            return
        }
        guard let projectId=activeProjectId, let db else { return }
        let selection = projectSelectionToken
        state.toastMessage = state.t("Đang xếp lịch xử lý") + " (\(profile))…"
        let toastOwner = state.captureToastOperation()
        let resolvedIntent: JSONValue
        if let intentJSON, let decoded = try? JSONValue.decode(Data(intentJSON.utf8)) {
            resolvedIntent = decoded
        } else if let current = try? await db.projectIntent(projectID: projectId) {
            var obj = current.intent.object ?? [:]
            let normStyle = profile.lowercased()
            if !normStyle.isEmpty {
                obj["styleTarget"] = .string(normStyle)
                if (try? ProjectIntent.validate(.object(obj), repoRoot: RegistryLoader.locateRepoRoot())) == nil {
                    obj["styleTarget"] = current.intent["styleTarget"] ?? .string("balanced")
                }
            }
            resolvedIntent = .object(obj)
        } else {
            state.showError("processing.intentUnavailable", owner: toastOwner)
            return
        }
        do {
            if try await prepareRoleConfirmation(intent: resolvedIntent, profile: profile, state: state) {
                if state.ownsToastOperation(toastOwner) { state.toastMessage = nil }
                return
            }
        } catch {
            if projectSelectionToken == selection { state.showError(error.localizedDescription, owner: toastOwner) }
            return
        }
        guard processingCoordinator != nil, projectSelectionToken == selection else { return }
        let request = IPCRequestEnvelope(
            command: "processing.start",
            projectId: projectId,
            expectedRevision: activeProjectRevision,
            idempotencyKey: UUID().uuidString,
            jsonPayload: ["intent": resolvedIntent]
        )
        let accepted=await router.dispatch(request)
        guard accepted.ok,let jobId=accepted.result?["jobId"] else {
            if projectSelectionToken == selection { state.showError(accepted.error?.messageKey ?? "processing.failed") }
            return
        }
        if projectSelectionToken == selection { state.liveActiveJobID=jobId }
        await refreshQueue(state:state)
        // Release mutationTail immediately after enqueue; wait for render completion asynchronously.
        Task { @MainActor [weak self] in
            await self?.awaitMixAndMasterCompletion(jobId: jobId, projectId: projectId, selection: selection, state: state)
        }
    }

    private func awaitMixAndMasterCompletion(jobId: String, projectId: String, selection: UUID, state: StudioUIState) async {
        guard let processingCoordinator else { return }
        let resp: IPCResponseEnvelope
        do { resp = try await processingCoordinator.waitForJob(jobId, projectID: projectId) }
        catch {
            if projectSelectionToken == selection {
                if state.liveActiveJobID == jobId { state.liveActiveJobID = nil }
                state.showError(error.localizedDescription)
            }
            await refreshQueue(state: state)
            return
        }
        await refreshQueue(state: state)
        guard activeProjectId == projectId else { return }
        let currentSelection = projectSelectionToken
        guard let db, let job = try? await db.renderJob(jobId, projectID: projectId),
              job.document["spec"]?["revision"]?.integer == Int64(activeProjectRevision) else { return }
        if state.liveActiveJobID == jobId { state.liveActiveJobID = nil }
        guard resp.ok, let verId = resp.result?["versionId"] else {
            state.showError(resp.error?.messageKey ?? "processing.noOutput"); return
        }
        await handleVersionCommand("version.list", payload: [:], state: state)
        guard projectSelectionToken == currentSelection else { return }
        await handleVersionCommand("version.select", payload: ["versionId": verId], state: state, openResults: state.liveOpenResultOnCompletion)
    }

    private func refreshQueue(state: StudioUIState) async {
        guard let queueManager else { return }
        let noticeOwner = state.captureToastOperation()
        do {
            let selection = projectSelectionToken, project = activeProjectId
            let jobs = try await queueManager.listJobs()
            guard projectSelectionToken == selection else { return }
            state.queueJobs = jobs
            if let db {
                let events=try await db.query("SELECT job_id,document FROM job_events WHERE rowid IN (SELECT MAX(rowid) FROM job_events GROUP BY job_id)")
                guard projectSelectionToken==selection else { return }
                var progress:[String:Double]=[:]
                for row in events {
                    guard case .text(let id)=row[0],case .text(let raw)=row[1],let value=try JSONValue.decode(Data(raw.utf8))["progress"]?.number,value.isFinite else { continue }
                    progress[id]=min(1,max(0,value))
                }
                state.liveJobProgressByID=progress
                let held=try await db.query("SELECT 1 FROM jobs WHERE state IN ('queued','paused') AND json_extract(document,'$.recoveryHold')=1 LIMIT 1")
                guard projectSelectionToken==selection else { return }
                state.liveQueueNeedsReview = !held.isEmpty
            }
            let activeJob = jobs.first { $0.projectID == project && $0.kind == .audio && ["running", "preflight", "pausing", "cancelling"].contains($0.runtimeState ?? "") }
                ?? jobs.first { $0.projectID == project && $0.kind == .audio && ["queued", "paused", "waitingForConsent", "waitingForModel"].contains($0.runtimeState ?? "") }
            state.liveActiveJobID = activeJob?.id
            if let activeJob {
                state.liveJobStageLabel = activeJob.subtitle
                state.liveJobProgress = 0
                if let db, let row = try await db.query("SELECT document FROM job_events WHERE job_id=? ORDER BY seq DESC LIMIT 1",params:[.text(activeJob.id)]).first, case .text(let raw) = row[0] {
                    let event = try JSONValue.decode(Data(raw.utf8))
                    guard projectSelectionToken == selection, state.liveActiveJobID == activeJob.id else { return }
                    if let progress = event["progress"]?.number, progress.isFinite { state.liveJobProgress = min(1,max(0,progress)) }
                }
            } else {
                state.liveJobStageLabel = "running"
                state.liveJobProgress = 0.0
            }
            if let db {
                let rows = try await db.query("SELECT json_extract(document,'$.paused') FROM settings WHERE key='queue.control'")
                if let first = rows.first?.first {
                    state.liveQueuePaused = (first == .int(1))
                }
            }
        } catch { state.showError(error.localizedDescription, owner: noticeOwner) }
    }

    private func parseVersionsJson(_ json: String, state: StudioUIState, toastOwner: Int) {
        guard let data = json.data(using: .utf8),
              let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: String]],
              arr.allSatisfy({ !($0["versionId"] ?? "").isEmpty && $0["snapshotHash"] != nil }),
              Set(arr.compactMap { $0["versionId"] }).count == arr.count else { state.showError("version.invalidHistory", owner: toastOwner); return }
        state.liveVersions = arr.map { item in
            let id = item["versionId"]!
            return LiveVersionItem(id: id, label: id, detail: String(item["snapshotHash"]!.prefix(12)))
        }
        if !state.liveVersions.contains(where: { $0.id == state.liveSelectedVersionID }) { state.liveSelectedVersionID = nil }
    }

    private func handleVersionCommand(_ command: String, payload: [String: String], state: StudioUIState, openResults: Bool = true) async {
        guard let router, let db, let pid = activeProjectId else { return }
        let selection = projectSelectionToken, revision = activeProjectRevision
        let noticeOwner = state.captureToastOperation()
        if command == "version.list" {
            let response = await router.dispatch(IPCRequestEnvelope(command: command, projectId: pid))
            guard projectSelectionToken == selection else { return }
            if response.ok, let json = response.result?["versionsJson"] { parseVersionsJson(json, state: state, toastOwner: noticeOwner) }
            else { state.showError(response.error?.messageKey ?? "version.listFailed", owner: noticeOwner) }
            return
        }
        guard !state.liveVersionBusy, let id = payload["versionId"] else { return }
        state.liveVersionBusy = true
        previewToken = UUID()
        defer { state.liveVersionBusy = false }
        do {
            if command == "version.restore" {
                let hash = try await db.versionRestoreConfirmationHash(versionID: id, projectID: pid, expectedRevision: revision)
                guard projectSelectionToken == selection else { return }
                let alert = NSAlert(); alert.messageText = state.t("Khôi phục recipe phiên bản?")
                alert.informativeText = id + "\n" + state.t("Thay thế các thiết lập của bản nháp hiện tại. File nguồn và lịch sử render/QC được giữ nguyên. Bản nháp cần xử lý lại.")
                alert.addButton(withTitle: state.t("Hủy")); alert.addButton(withTitle: state.t("Khôi phục"))
                guard alert.runModal() == .alertSecondButtonReturn, projectSelectionToken == selection else { return }
                let token = await router.securityStore.registerConfirmation(action: command, entityID: id, contentHash: hash)
                let response = await router.dispatch(IPCRequestEnvelope(command: command, projectId: pid, expectedRevision: revision, idempotencyKey: UUID().uuidString, jsonPayload: ["versionId": .string(id), "confirmationToken": .string(token)]))
                guard projectSelectionToken == selection else { return }
                guard response.ok, let graph = response.result?["graphJson"], let next = response.result?["revision"].flatMap(Int.init), let intent = response.result?["intentJson"] else {
                    state.showError(response.error?.messageKey ?? "version.restoreFailed"); return
                }
                try player?.loadFiles(originalURL: nil, processedURL: nil)
                syncPlayback(state)
                state.isPlaying = false; state.liveMixResult = nil; state.liveLastMasterPath = nil; state.liveQCGates = []; state.liveSelectedVersionID = nil
                try state.hydrateLiveProject(id: pid, name: state.selectedProjectName, graphJSON: graph, resetPresentation: false)
                activeProjectRevision = next
                try state.setIntentDraft(json: intent, status: "INTENT_OK", sourceText: "", revision: next)
                await refreshHistory(state: state)
                state.toastMessage = state.t("Đã khôi phục recipe; bản nháp cần xử lý lại.")
            } else {
                let response = await router.dispatch(IPCRequestEnvelope(command: "version.select", projectId: pid, jsonPayload: ["versionId": .string(id)]))
                guard response.ok, let raw = response.result?["document"], let result = try JSONValue.decode(Data(raw.utf8))["renderResult"] else {
                    if projectSelectionToken == selection { state.showError(response.error?.messageKey ?? "version.resultMissing") }; return
                }
                let files = try await db.verifiedVersionAudioOutputs(versionID: id, projectID: pid)
                let current = try await db.projectArchive(projectID: pid)
                guard case .text(let projectDocument) = current.tables["projects"]?.first?["document"] else { throw DatabaseError.scopeMismatch }
                let root = try JSONValue.decode(Data(projectDocument.utf8))
                let version = try JSONValue.decode(Data(raw.utf8))["version"]
                guard case .int(let revision) = current.tables["projects"]?.first?["revision"] else {
                    throw DatabaseError.scopeMismatch
                }
                guard projectSelectionToken == selection, let player else { return }
                try player.loadFiles(originalURL: files.original.map { URL(fileURLWithPath: $0) }, processedURL: files.processed.map { URL(fileURLWithPath: $0) })
                let stream: PlaybackStreamKind = files.processed == nil ? .original : .processed
                state.liveSelectedVersionID = id; state.liveLastMasterPath = files.processed
                state.updateRenderStatus(selectedID: id, currentID: root["currentVersionId"]?.string,
                                         invalidated: root["renderStale"]?.bool, projectRevision: Int(revision),
                                         versionRevision: version?["projectRevision"]?.integer.flatMap(Int.init(exactly:)))
                state.liveMixResult = LiveMixResultItem(versionId: id, mixPath: files.original ?? "", masterPath: files.processed ?? "", achievedLUFS: result["achievedLUFS"]?.foundation as? Double, truePeakDBTP: result["truePeakDBTP"]?.foundation as? Double, qcOverall: result["qcOverall"]?.string ?? "not_measured", profile: result["master"]?["profile"]?.string ?? "")
                player.selectMatchedAB(stream, enabled: state.isLoudnessMatched, timeSync: state.isTimeSynced)
                syncPlayback(state)
                let outputsObj = result["outputs"]?.object ?? [:]
                let extractPeaks: (JSONValue?) -> [Double] = { entry in
                    (entry?["peaks64"]?.array ?? []).compactMap { $0.number }
                }
                state.liveMixPeaks = extractPeaks(outputsObj["mix"])
                state.liveMasterPeaks = extractPeaks(outputsObj["master"])
                state.liveQCGates = (result["qc"]?["gates"]?.array ?? []).map { gate in
                    LiveQCGateItem(id: gate["id"]?.string ?? "", value: gate["value"]?.legacyString ?? "", status: gate["status"]?.string ?? "not_measured", threshold: gate["threshold"]?.legacyString ?? "", detail: gate["detail"]?.string ?? "")
                }
                if openResults { state.currentRoute = .results(stale: state.liveRenderStale) }
                state.toastMessage = state.t("Đã nạp âm thanh phiên bản ") + id + "."
            }
        } catch { if projectSelectionToken == selection { state.showError(error.localizedDescription) } }
    }

    private func refreshProjects(state: StudioUIState) async {
        guard let router else { return }
        let resp = await router.dispatch(IPCRequestEnvelope(command: "project.search", jsonPayload: ["query": .string("")]))
        if resp.ok, let json = resp.result?["projectsJson"], let data = json.data(using: .utf8), let projects = try? JSONDecoder().decode([StudioProjectItem].self, from: data) {
            state.liveProjects = projects
        }
    }

    private func openProject(id: String, state: StudioUIState) async {
        guard let router else { return }
        pendingRoleProcessing = nil
        let token = UUID(); projectSelectionToken = token
        state.toastMessage = nil
        await pluginCoordinator?.cancelNativeEditors()
        guard projectSelectionToken == token else { return }
        activePluginEditorSessionID = nil; state.livePluginEditorEffectID = nil
        // Both nil opens no files and clears stale audio even if the new project fails to open.
        try? player?.loadFiles(originalURL: nil, processedURL: nil)
        state.clearLiveProject()
        activeProjectId = nil; activeProjectRevision = 0
        let response = await router.dispatch(IPCRequestEnvelope(command: "project.open", jsonPayload: ["projectId": .string(id)]))
        guard projectSelectionToken == token else { return }
        guard response.ok, let result = response.result, let name = result["name"], let graph = result["graphJson"], let revision = result["revision"].flatMap(Int.init) else {
            state.showError(response.error?.messageKey ?? "project.open.failed"); return
        }
        do {
            try state.hydrateLiveProject(id: id, name: name, graphJSON: graph)
            activeProjectId = id; activeProjectRevision = revision
            state.liveHasSeparationModel = (try? await db?.snapshotPluginContextAndModels(projectID: id).hasVerifiedSeparationModel) ?? false
            await refreshHistory(state:state)
            guard projectSelectionToken==token else { return }
            let archived = try JSONValue.decode(Data(graph.utf8))
            if let document = archived["projects"]?.array?.first?["document"]?.string,
               let currentVersion = try JSONValue.decode(Data(document.utf8))["currentVersionId"]?.string,
               state.liveVersions.contains(where: { $0.id == currentVersion }) {
                await handleVersionCommand("version.select", payload: ["versionId": currentVersion], state: state, openResults: false)
            } else if let path = state.liveTracks.first?.path, !path.isEmpty {
                try player?.loadFiles(originalURL: URL(fileURLWithPath: path), processedURL: nil)
                syncPlayback(state)
            }
            guard projectSelectionToken == token else { return }
            await refreshQueue(state: state)
            guard projectSelectionToken == token else { return }
            let document = try CanonicalJSON.serialize(["projectId": id])
            try await db?.execute("INSERT INTO settings(key,document) VALUES('project.lastOpened',?) ON CONFLICT(key) DO UPDATE SET document=excluded.document", params: [.text(document)])
        } catch { state.showError(error.localizedDescription) }
    }

    private func refreshHistory(state:StudioUIState) async {
        guard let db,let pid=activeProjectId else { return }
        let selection=projectSelectionToken
        let history=await db.draftHistory(projectID:pid)
        guard activeProjectId==pid,projectSelectionToken==selection else { return }
        state.undoStack=history.undo;state.redoStack=history.redo
    }

    private func moveHistory(redo:Bool,state:StudioUIState) async {
        guard let db,let pid=activeProjectId,!historyBusy else { return }
        historyBusy=true
        defer { historyBusy=false }
        let selection=projectSelectionToken
        do {
            let response=try await db.moveDraftHistory(projectID:pid,expectedRevision:activeProjectRevision,redo:redo)
            guard projectSelectionToken==selection,let graph=response.result?["graphJson"],let revision=response.result?["revision"].flatMap(Int.init) else { return }
            try state.hydrateLiveProject(id:pid,name:state.selectedProjectName,graphJSON:graph,resetPresentation:false)
            activeProjectRevision=revision
            if response.result?["command"] == "project.rename" {
                await refreshProjects(state: state)
                guard projectSelectionToken == selection, activeProjectId == pid else { return }
                let names = try await db.query("SELECT name FROM projects WHERE id=?", params: [.text(pid)])
                guard projectSelectionToken == selection, activeProjectId == pid else { return }
                if case .text(let name) = names.first?.first { state.selectedProjectName = name }
            }
            if ["intent.apply","preset.apply","version.restore"].contains(response.result?["command"] ?? "") {
                let current=try await db.projectIntent(projectID:pid)
                guard projectSelectionToken==selection else { return }
                try state.setIntentDraft(json:CanonicalJSON.serialize(current.intent.foundation),status:"INTENT_OK",sourceText:"",revision:current.revision)
            }
            state.toastMessage=redo ? state.t("Đã làm lại thay đổi."):state.t("Đã hoàn tác thay đổi.")
        } catch RoutingValidationError.cycle {
            if projectSelectionToken==selection { state.toastMessage=state.t("Không thể hoàn tác/làm lại vì tuyến âm thanh sẽ tạo vòng lặp.") }
        } catch {
            if projectSelectionToken==selection { state.showError(error.localizedDescription) }
        }
        await refreshHistory(state:state)
    }

    @discardableResult private func refreshCurrentProject(state:StudioUIState, noticeOwner:Int? = nil) async -> Bool {
        guard let router,let id=activeProjectId else { return false }
        let selection=projectSelectionToken
        let owner = noticeOwner ?? state.captureToastOperation()
        let response=await router.dispatch(IPCRequestEnvelope(command:"project.inspect",projectId:id,jsonPayload:["projectId":.string(id)]))
        guard activeProjectId==id,projectSelectionToken==selection,response.ok,let graph=response.result?["graphJson"],let revision=response.result?["revision"].flatMap(Int.init),revision>=activeProjectRevision else { return false }
        do {
            try state.hydrateLiveProject(id:id,name:response.result?["name"] ?? state.selectedProjectName,graphJSON:graph,resetPresentation:false)
            activeProjectRevision=revision
            await refreshHistory(state:state)
            return activeProjectId==id && projectSelectionToken==selection && state.liveProjectId==id
                && state.liveProjectRevision==activeProjectRevision && activeProjectRevision>=revision
        } catch { state.showError(error.localizedDescription, owner: owner) }
        return false
    }

    private func refreshApplicationSettings(state: StudioUIState) async throws {
        guard let db, let router else { return }
        let current = try await db.applicationSettings()
        guard current.revision >= applicationSettingsRevision else { return }
        applicationSettingsRevision = current.revision; applicationSettingsDocument = current.document
        state.liveSettingsRevision = current.revision
        state.language = current.document["locale"] == .string("en") ? .en : .vi
        state.liveOpenResultOnCompletion = current.document["openResultOnCompletion"] == .bool(true)
        for (label, path) in SettingsFixtures.settingPaths {
            let value = path.components(separatedBy: ".").reduce(Optional(current.document)) { $0?[$1] }
            if case .bool(let flag) = value { state.settingsToggleValues[label] = flag }
            if let value, let choice = SettingsFixtures.settingChoices[label]?.first(where: { (try? JSONValue.decode(Data($0.1.utf8))) == value }) { state.settingsSelectValues[label] = choice.0 }
        }
        if let raw = current.document["performance"]?["profile"]?.string, let budget = current.document["performance"]?["budgetGB"]?.integer {
            let profile: ResourceProfile = raw == "eco" ? .eco : raw == "performance" ? .performance : .balanced
            try await resourceManager?.configure(profile: profile, budgetGB: Int(budget))
        }
        if let gb = current.document["storage"]?["cacheGB"]?.integer, let days = current.document["storage"]?["cacheDays"]?.integer {
            try await router.cacheManager.configure(maxGB: gb, maxAgeDays: Int(clamping: days))
        }
    }

    private func performApplicationSettingsCommand(_ command: String, payload: [String: String], state: StudioUIState) async {
        guard let db, let router else { return }
        do {
            let body: [String: JSONValue]
            if command == "settings.reset" {
                guard payload["revision"].flatMap(Int.init) == applicationSettingsRevision else { state.toastMessage = state.t("Thiết lập đã thay đổi; hãy xác nhận lại."); return }
                let hash = try await db.settingsResetConfirmationHash(expectedRevision: applicationSettingsRevision)
                let token = await router.securityStore.registerConfirmation(action: command, entityID: "application.settings", contentHash: hash)
                body = ["confirmationToken": .string(token)]
            } else {
                guard let path = payload["path"], let raw = payload["value"] else { throw DatabaseError.invalidMutation("settings.pathAndTypedValueRequired") }
                body = ["path": .string(path), "value": try JSONValue.decode(Data(raw.utf8))]
            }
            let response = await router.dispatch(IPCRequestEnvelope(command: command, expectedRevision: applicationSettingsRevision, idempotencyKey: UUID().uuidString, jsonPayload: body))
            try await refreshApplicationSettings(state: state)
            if response.ok { state.toastMessage = state.t("Đã lưu thiết lập.") } else { state.showError(response.error?.messageKey ?? "operation.failed") }
        } catch { state.showError(error.localizedDescription) }
    }

    private func refreshPluginSettings(state: StudioUIState) async {
        guard let router else { return }
        let response = await router.dispatch(IPCRequestEnvelope(command: "plugin.settingsGet", jsonPayload: [:]))
        guard response.ok, let json = response.result?["settingsJson"], let value = try? JSONValue.decode(Data(json.utf8)) else { return }
        guard let revision = response.result?["revision"].flatMap(Int64.init), revision >= pluginSettingsRevision else { return }
        pluginSettingsRevision = revision
        state.pluginDiscoveryConsent = value["discoveryConsent"] == .bool(true)
        state.pluginAutoEnabled = value["enabled"] == .bool(true)
        state.pluginScanRoots = value["customRootTokens"]?.array?.compactMap(\.string) ?? []
        state.pluginRootLabels = value["customRootLocators"]?.object?.compactMapValues(\.string) ?? [:]
    }

    func discoverAndRefreshPlugins(state: StudioUIState) async {
        guard let router else { return }
        let disc = await router.dispatch(IPCRequestEnvelope(
            command: "plugin.discover",
            idempotencyKey: UUID().uuidString,
            jsonPayload: [:]
        ))
        if !disc.ok, let err = disc.error {
            state.showError(err.code == "CONSENT_REQUIRED" ? state.t("Cần cấp quyền tìm kiếm plugin trước khi quét thư mục.") : err.messageKey)
            return
        }
        await refreshPluginListOnly(state: state)
    }

    private func pollPluginBatchStatus(state: StudioUIState) async {
        guard let router, let db else { return }
        guard let rows = try? await db.query("SELECT batch_id FROM plugin_scan_batches ORDER BY rowid DESC LIMIT 1"),
              case .text(let bid) = rows.first?.first, !bid.isEmpty else {
            state.pluginBatchStatus = .idle
            return
        }
        let resp = await router.dispatch(IPCRequestEnvelope(
            command: "plugin.batchGet",
            jsonPayload: ["batchId": .string(bid)]
        ))
        guard resp.ok, let res = resp.result else { return }
        let bState = res["state"] ?? "idle"
        let done = Int(res["doneJobs"] ?? "0") ?? 0
        let total = Int(res["totalJobs"] ?? "0") ?? 0
        let current = res["currentName"].flatMap { $0.isEmpty ? nil : $0 } ?? "Đang quét…"
        switch bState {
        case "running", "queued":
            state.pluginBatchStatus = .running(done: done, total: max(1, total), currentName: current)
            await refreshPluginListOnly(state: state)
        case "paused":
            state.pluginBatchStatus = .paused(done: done, total: max(1, total), currentName: current)
            await refreshPluginListOnly(state: state)
        default:
            state.pluginBatchStatus = .idle
            await refreshPluginListOnly(state: state)
        }
    }

    private static func displayPluginPolicy(_ raw: String) -> String {
        switch raw {
        case "auto": "Tự động"
        case "prefer": "Ưu tiên"
        case "disabled": "Vô hiệu hóa"
        default: "Chỉ thủ công"
        }
    }

    func refreshPluginListOnly(state: StudioUIState) async {
        guard let router else { return }
        let generation=UUID()
        pluginListGeneration=generation
        var cursor: String?=nil,seenCursors=Set<String>(),seenIDs=Set<String>(),arr:[[String:String]]=[]
        repeat {
            let listResp=await router.dispatch(IPCRequestEnvelope(command:"plugin.list",jsonPayload:["query":.string(""),"filter":.string("all"),"cursor":cursor.map(JSONValue.string) ?? .null,"limit":.integer(200)]))
            guard pluginListGeneration==generation,listResp.ok,let json=listResp.result?["pluginsJson"],
                  let data=json.data(using:.utf8),let page=try? JSONSerialization.jsonObject(with:data) as? [[String:String]] else { return }
            for row in page {
                guard let id=row["installationId"],seenIDs.insert(id).inserted else { continue }
                arr.append(row)
            }
            cursor=listResp.result?["nextCursor"]
            if let cursor, !seenCursors.insert(cursor).inserted { state.showError("plugin.list.invalidCursor");return }
        } while cursor != nil
        guard pluginListGeneration==generation else { return }
        state.pluginItems = arr.map { item in
            let scanState = item["scanState"] ?? "unscanned"
            let sup = item["support"] ?? "unverified"
            let status: PluginRowStatus = switch scanState {
            case "queued": .queued
            case "scanning", "running": .scanning
            case "paused": .paused
            case "failed": .failed
            default:
                switch sup {
                case "auto": .ready
                case "partial": .partial
                case "manual": .manualOnly
                case "incompatible": .failed
                default: .unscanned
                }
            }
            let fullPath = item["nativeId"] ?? ""
            let name = URL(fileURLWithPath: fullPath).deletingPathExtension().lastPathComponent
            return PluginRowItem(
                id: item["installationId"] ?? item["pluginId"] ?? UUID().uuidString,
                name: name.isEmpty ? (item["pluginId"] ?? "Plugin") : name,
                vendor: item["format"] ?? "VST3",
                category: "Effect",
                format: item["format"] ?? "VST3",
                alternateFormats: [],
                status: status,
                policy: Self.displayPluginPolicy(item["policy"] ?? "manual_only"),
                verifiedCapabilities: sup == "auto" ? "Đã xác minh (Auto)" : (sup == "partial" ? "Hỗ trợ một phần" : "Chưa xác minh"),
                knowledgeStatus: scanState == "completed" ? "Đã lưu cục bộ" : scanState,
                revision: Int(item["revision"] ?? "0") ?? 0,
                availability: item["availability"] ?? "missing",
                scanState: scanState,
                quarantined: item["quarantined"] == "true"
            )
        }
    }

    func presentImportAudioPanel(state: StudioUIState) {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [.audio]
        panel.message = state.t("Chọn tệp âm thanh (WAV, FLAC, AIFF, MP3, M4A)")
        if panel.runModal() == .OK {
            enqueueImport(panel.urls, state: state)
        }
    }

    private static func uniqueMultiStemFilename(in folder: URL, outputType: String, versionID: String, format: String) -> String {
        let shortVer = String(versionID.prefix(8))
        let basePrefix = "AutoMix_\(outputType)_\(shortVer)"
        let existing = Set((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [])
        let hasCollision: (String) -> Bool = { stemBase in
            let prefix = "\(stemBase)_"
            let suffix = ".\(format)"
            return existing.contains { $0.hasPrefix(prefix) && $0.hasSuffix(suffix) }
        }
        var candidate = basePrefix
        var counter = 2
        while hasCollision(candidate) {
            candidate = "\(basePrefix)_\(counter)"
            counter += 1
        }
        return "\(candidate).\(format)"
    }

    func presentExportAudioPanel(state: StudioUIState) {
        guard let router,let db,let projectID=activeProjectId,let versionID=state.liveSelectedVersionID ?? state.liveMixResult?.versionId else { state.toastMessage=state.t("Chưa có phiên bản âm thanh để xuất.");return }
        let projectRate=state.liveProjectSampleRate
        let selection = projectSelectionToken, intent = UUID()
        exportPresentationToken = intent
        let noticeOwner = state.captureToastOperation()
        Task { @MainActor in
            var context: LiveExportContext?
            do {
                let rawPreferred = try await db.verifiedVersionAudioOutputs(versionID: versionID, projectID: projectID).preferredOutput
                guard self.activeProjectId == projectID, self.projectSelectionToken == selection, self.exportPresentationToken == intent else { return }
                var outputType: String = switch rawPreferred {
                case "mix": "premaster"
                case "stem_vocals": "vocal_only"
                case "stem_instrumental": "instrumental"
                default: rawPreferred.hasPrefix("stem_") ? "separated_stems" : rawPreferred
                }
                if rawPreferred.hasPrefix("stem_") {
                    let choiceAlert = NSAlert()
                    choiceAlert.alertStyle = .informational
                    choiceAlert.messageText = state.t("Chọn đầu ra tách stem")
                    choiceAlert.informativeText = state.t("Bạn muốn xuất toàn bộ các stem đã tách hay chỉ 1 stem riêng lẻ?")
                    choiceAlert.addButton(withTitle: state.t("Tất cả stem"))
                    choiceAlert.addButton(withTitle: state.t("Chỉ Vocal"))
                    choiceAlert.addButton(withTitle: state.t("Chỉ Instrumental"))
                    choiceAlert.addButton(withTitle: state.t("Hủy"))
                    switch choiceAlert.runModal() {
                    case .alertFirstButtonReturn: outputType = "separated_stems"
                    case .alertSecondButtonReturn: outputType = "vocal_only"
                    case .alertThirdButtonReturn: outputType = "instrumental"
                    default: return
                    }
                }
                let rows=try await db.query("SELECT v.project_id,v.snapshot_hash,q.document FROM render_versions v JOIN qc_reports q ON q.version_id=v.id WHERE v.id=?",params:[.text(versionID)])
                guard self.activeProjectId == projectID, self.projectSelectionToken == selection, self.exportPresentationToken == intent else { return }
                guard let row=rows.first,case .text(let owner)=row[0],owner==projectID,case .text(let snapshotHash)=row[1],case .text(let qcJSON)=row[2] else {
                    if state.ownsToastOperation(noticeOwner) { state.showError(state.t("Không tìm thấy kết quả QC của phiên bản này.")) }
                    return
                }
                let qc=try JSONValue.decode(Data(qcJSON.utf8))
                guard qc["overall"]?.string != "FAIL" else {
                    if state.ownsToastOperation(noticeOwner) { state.showError(state.t("Phiên bản chưa đạt QC. Hãy xem báo cáo trước khi xuất.")) }
                    return
                }
                var reviewToken:String?
                if qc["overall"]?.string=="WARN" {
                    let alert=NSAlert();alert.alertStyle = .warning
                    alert.messageText=state.t("Xuất phiên bản có cảnh báo QC?")
                    let names=["lra":"Dải động loudness","crest_factor":"Độ động","mono_compatibility":"Tương thích mono","stereo_correlation":"Tương quan stereo","integrated_lufs":"Loudness","spectral_tilt":"Cân bằng phổ","silence_head_tail":"Khoảng lặng"]
                    let warnings=(qc["gates"]?.array ?? []).filter { $0["status"]?.string=="WARN" }.compactMap { $0["id"]?.string }.map { state.t(names[$0] ?? "Chỉ số QC cần xem lại") }
                    alert.informativeText=state.t("Các mục cần xem lại: ")+warnings.joined(separator:", ")+state.t(". Các số đo và cảnh báo được giữ nguyên trong báo cáo.")
                    alert.addButton(withTitle:state.t("Hủy"));alert.addButton(withTitle:state.t("Tiếp tục xuất"))
                    guard alert.runModal() == .alertSecondButtonReturn else { return }
                    reviewToken=await router.securityStore.registerExportReview(versionID:versionID,snapshotHash:snapshotHash,qcHash:try CanonicalJSON.sha256Hex(of:qc.foundation))
                }
                guard self.activeProjectId == projectID, self.projectSelectionToken == selection, self.exportPresentationToken == intent else { return }
                let defaultFmt = applicationSettingsDocument?["audio"]?["exportFormat"]?.string ?? "wav"
                let format: String
                let token: String
                let filename: String
                let displayName: String
                let accessingURL: URL
                if outputType == "separated_stems" || outputType == "processed_stems" {
                    let folderPanel = NSOpenPanel()
                    folderPanel.canChooseFiles = false
                    folderPanel.canChooseDirectories = true
                    folderPanel.allowsMultipleSelection = false
                    folderPanel.prompt = state.t("Chọn thư mục xuất stem")
                    guard folderPanel.runModal() == .OK, let folder = folderPanel.url else { return }
                    accessingURL = folder
                    format = ["mp3", "flac", "aac", "wav"].contains(defaultFmt) ? defaultFmt : "wav"
                    token = await router.securityStore.registerURL(folder)
                    filename = Self.uniqueMultiStemFilename(in: folder, outputType: outputType, versionID: versionID, format: format)
                    displayName = folder.lastPathComponent
                } else {
                    let panel = NSSavePanel()
                    panel.nameFieldStringValue = "AutoMix_\(outputType).\(defaultFmt)"
                    panel.allowedContentTypes = [.wav, .mp3, .mpeg4Audio]
                    if let flac = UTType(filenameExtension: "flac") { panel.allowedContentTypes.append(flac) }
                    guard panel.runModal() == .OK, let destination = panel.url else { return }
                    accessingURL = destination
                    let ext = destination.pathExtension.lowercased()
                    format = ["mp3", "flac"].contains(ext) ? ext : (["m4a", "aac"].contains(ext) ? "aac" : "wav")
                    token = await router.securityStore.registerExportDestination(destination)
                    filename = destination.lastPathComponent
                    displayName = destination.lastPathComponent
                }
                let accessing = accessingURL.startAccessingSecurityScopedResource()
                defer { if accessing { accessingURL.stopAccessingSecurityScopedResource() } }
                guard self.activeProjectId == projectID, self.projectSelectionToken == selection, self.exportPresentationToken == intent else { return }
                let rate = ["mp3", "aac"].contains(format) ? min(projectRate, 48000) : projectRate
                var payload: [String: JSONValue] = ["versionId": .string(versionID), "spec": .object(["versionId": .string(versionID), "outputTypes": .array([.string(outputType)]), "format": .string(format), "rate": .integer(Int64(rate)), "channels": .integer(2), "destinationToken": .string(token), "filename": .string(filename), "collisionPolicy": .string("ask"), "bitDepth": .integer(24)])]
                if let reviewToken { payload["confirmationToken"] = .string(reviewToken) }
                let started = state.beginLiveExport(projectID: projectID, versionID: versionID, selection: selection)
                context = started
                payload["exportId"] = .string(started.id)
                let response = await router.dispatch(IPCRequestEnvelope(command: "export.start", projectId: projectID, idempotencyKey: UUID().uuidString, jsonPayload: payload))
                let outcome: LiveExportOutcome = response.ok ? .completed(displayName)
                    : (response.error?.code == "EXPORT_CANCELLED" ? .cancelled : .failed(response.error?.messageKey ?? "export.failed"))
                state.finishLiveExport(started, outcome: outcome, selectionIsCurrent: self.activeProjectId == projectID && self.projectSelectionToken == selection)
            } catch {
                let current = self.activeProjectId == projectID && self.projectSelectionToken == selection
                if let context { state.finishLiveExport(context, outcome: .failed(error.localizedDescription), selectionIsCurrent: current) }
                else if current, self.exportPresentationToken == intent, state.ownsToastOperation(noticeOwner) { state.showError(error.localizedDescription) }
            }
        }
    }

    func presentExportDiagnosticsPanel(state: StudioUIState) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "AutoMix_Diagnostics.txt"
        panel.allowedContentTypes = [.plainText]
        if panel.runModal() == .OK, let dest = panel.url {
            let owner = state.beginToastOperation()
            Task { @MainActor in
                guard let router = self.router else { return }
                let token = await router.securityStore.registerExportDestination(dest)
                let resp = await router.dispatch(IPCRequestEnvelope(command: "diagnostics.export", idempotencyKey: UUID().uuidString, jsonPayload: ["destinationToken": .string(token), "redacted": .bool(true)]))
                if resp.ok {
                    if state.ownsToastOperation(owner) { state.toastMessage = String(format: state.t("Đã xuất báo cáo: %@"), dest.lastPathComponent) }
                } else { state.showError(resp.error.flatMap { $0.messageKey.isEmpty ? nil : $0.messageKey } ?? "diagnostics.exportFailed", owner: owner) }
            }
        }
    }

    func handleDroppedFiles(_ urls: [URL], state: StudioUIState) {
        let audioExts = Set(["wav", "wave", "flac", "aiff", "aif", "mp3", "m4a", "aac", "ogg"])
        let filtered = urls.filter { audioExts.contains($0.pathExtension.lowercased()) }
        guard !filtered.isEmpty else { return }
        enqueueImport(filtered, state: state)
    }

    private func enqueueImport(_ urls: [URL], state: StudioUIState) {
        guard !urls.isEmpty else { return }
        let owner = state.beginToastOperation()
        let previous = mutationTail, selection = projectSelectionToken
        mutationTail = Task { @MainActor [weak self] in
            await previous?.value
            guard let self, self.projectSelectionToken == selection else { return }
            await self.importAudioURLs(urls, state: state, noticeOwner: owner)
        }
    }

    @discardableResult
    private func analyzeProjectTracks(state: StudioUIState, noticeOwner: Int) async -> String? {
        guard let router, let projectId = activeProjectId else { return "analysis.projectRequired" }
        let selection = projectSelectionToken
        let ana = await router.dispatch(IPCRequestEnvelope(
            command: "analysis.run",
            projectId: projectId,
            expectedRevision: activeProjectRevision,
            idempotencyKey: UUID().uuidString,
            jsonPayload: ["force": .bool(true)]
        ))
        guard projectSelectionToken == selection else { return nil }
        guard ana.ok else { return ana.error.flatMap { $0.messageKey.isEmpty ? nil : $0.messageKey } ?? "analysis.failed" }
        if let revision = ana.result?["revision"].flatMap(Int.init), revision >= activeProjectRevision { activeProjectRevision = revision }
        let refreshed = await refreshCurrentProject(state: state, noticeOwner: noticeOwner)
        return refreshed ? nil : "analysis.failed"
    }

    private func importAudioURLs(_ urls: [URL], state: StudioUIState, noticeOwner: Int) async {
        guard let router, let projectId = activeProjectId, !urls.isEmpty else { return }
        let selection = projectSelectionToken, wasEmpty = state.liveTracks.isEmpty
        var tokens: [String] = []
        for url in urls { tokens.append(await router.securityStore.registerURL(url)) }
        guard projectSelectionToken == selection else { return }
        let response = await router.dispatch(IPCRequestEnvelope(command: "asset.import", projectId: projectId, expectedRevision: activeProjectRevision,
            idempotencyKey: UUID().uuidString, jsonPayload: ["fileTokens": .array(tokens.map(JSONValue.string)), "policy": .string("same_song"), "duplicatePolicy": .string("skip")]))
        guard projectSelectionToken == selection else { return }
        guard response.ok, let next = response.result?["revision"].flatMap(Int.init), let raw = response.result?["filesJson"],
              let outcomes = try? JSONValue.decode(Data(raw.utf8)).array, outcomes.count == urls.count else {
            await refreshCurrentProject(state: state, noticeOwner: noticeOwner)
            guard projectSelectionToken == selection else { return }
            state.showError(response.error?.messageKey ?? "asset.invalidImportReport", owner: noticeOwner); return
        }
        activeProjectRevision = next
        await refreshCurrentProject(state: state, noticeOwner: noticeOwner)
        guard projectSelectionToken == selection else { return }
        var failures: [String] = []
        for (index, outcome) in outcomes.enumerated() {
            guard projectSelectionToken == selection else { return }
            if outcome["status"] == .string("failed") {
                let error = StudioStrings.localizeError(outcome["error"]?.string.flatMap { $0.isEmpty ? nil : $0 } ?? "asset.import.failed", language: state.language)
                failures.append("\(urls[index].lastPathComponent): \(error)")
            }
        }
        if outcomes.contains(where: { $0["status"] == .string("imported") }),
           let error = await analyzeProjectTracks(state: state, noticeOwner: noticeOwner) { failures.append(StudioStrings.localizeError(error, language: state.language)) }
        guard projectSelectionToken == selection else { return }
        await refreshCurrentProject(state: state, noticeOwner: noticeOwner)
        guard projectSelectionToken == selection else { return }
        if wasEmpty, let first = state.liveTracks.first {
            do {
                try player?.loadFiles(originalURL: URL(fileURLWithPath: first.path), processedURL: nil)
                syncPlayback(state)
            }
            catch { failures.append(error.localizedDescription) }
        }
        if !state.liveTracks.isEmpty && state.currentRoute == .home { state.currentRoute = .overview(state.liveOverviewVariant) }
        guard state.ownsToastOperation(noticeOwner) else { return }
        let summary = String(format: state.t("Đã nhập %@ tệp."), response.result?["importedCount"] ?? "0")
        if failures.isEmpty { state.toastMessage = summary }
        else { state.showError(summary + " " + state.t("Lỗi:") + " " + failures.joined(separator: "; "), owner: noticeOwner) }
    }

    private func emitAndPersistNotification(code: String, scopeKey: String, variables: [String: String] = [:], state: StudioUIState) async {
        guard let engine = notificationEngine, let db else { return }
        let rendered = engine.emit(code: code, scopeKey: scopeKey, variables: variables, language: state.language)
        do { try await db.persistNotification(rendered) }
        catch { state.toastMessage = state.t("Không thể lưu thông báo.") + " " + error.localizedDescription }
        await refreshSystemMetricsAndNotifications(state: state)
    }

    private func refreshSystemMetricsAndNotifications(state: StudioUIState) async {
        let memGB = Double(ProcessInfo.processInfo.physicalMemory) / 1_073_741_824.0
        state.livePerformanceMetrics = [
            ("RAM hệ thống", String(format: "%.0f GB", memGB)),
            ("Tác vụ nặng", "1 · tuần tự"),
            ("Audio Buffer", "512 frames"),
        ]
        if let appDir = appSupportDir,
           let values = try? appDir.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]),
           let avail = values.volumeAvailableCapacityForImportantUsage {
            let freeGB = Double(avail) / 1_073_741_824.0
            state.liveStorageMetrics = [
                ("Trống trên SSD", String(format: "%.1f GB", freeGB)),
                ("Thư mục dữ liệu", appDir.lastPathComponent),
                ("File nguồn gốc", "Chỉ đọc"),
            ]
        }
        guard let db else { return }
        let rows = (try? await db.query("SELECT id, read, document FROM notifications ORDER BY rowid DESC LIMIT 50")) ?? []
        var list: [(id: String, message: String, read: Bool)] = []
        var unread = 0
        for r in rows {
            guard r.count == 3, case .text(let id) = r[0], case .int(let rd) = r[1], case .text(let doc) = r[2] else { continue }
            let parsed = (try? JSONSerialization.jsonObject(with: Data(doc.utf8)) as? [String: Any]) ?? [:]
            let msg = (parsed["message"] as? String) ?? id
            let isRead = rd != 0
            if !isRead { unread += 1 }
            list.append((id: id, message: msg, read: isRead))
        }
        state.liveNotifications = list
        state.unreadNotifications = unread
    }
}

#if DEBUG
// Internal dependency injection for controller regressions; absent from release builds.
extension StudioBackendController {
    var previewTokenForTesting: UUID { previewToken }
    func configureForTesting(router: IPCCommandRouter, db: DatabaseStore? = nil, projectID: String, revision: Int,
                             processingCoordinator: ProcessingExportCoordinator? = nil, player: AudioPlayerService? = nil) {
        self.router = router; self.db = db
        self.processingCoordinator = processingCoordinator
        self.player = player
        activeProjectId = projectID; activeProjectRevision = revision
        projectSelectionToken = UUID()
    }

    func waitForPendingMutationsForTesting() async { await mutationTail?.value }
    func holdMutationsForTesting(_ task: Task<Void, Never>) { mutationTail = task }
}
#endif
