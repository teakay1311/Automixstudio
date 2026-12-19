import SwiftUI
import StudioDesignSystem

public struct LivePresetItem: Identifiable,Sendable,Equatable {
    public let id:String
    public let name:String
    public let detail:String
    public init(id:String,name:String,detail:String) { self.id=id;self.name=name;self.detail=detail }
}

public struct LiveRoleChoice: Identifiable, Sendable {
    public let id: String
    public let name: String
    public let role: String
    public let locked: Bool
    public init(id: String, name: String, role: String, locked: Bool) {
        self.id = id; self.name = name; self.role = role; self.locked = locked
    }
}

public enum StudioRoute: Equatable, Sendable {
    case home
    case search
    case queue
    case overview(ArtboardID)
    case timeline
    case mixer
    case trackInspector
    case effectEditor(ArtboardID, masterBusID: String? = nil)
    case mastering
    case results(stale: Bool)
    case qcReport
    case versions
    case refine
    case settings(StudioSettingsTab)
    case settingsSubpage(ArtboardID)
    case statePage(ArtboardID)
    case tableOrDetail(ArtboardID)
    case componentSheet(ArtboardID)
    case responsiveShowcase(ArtboardID)
}

public enum PluginModalKind: Equatable, Sendable {
    case detail(pluginID: String)
    case batchScope
    case log(pluginName: String)
    case picker(targetName: String, targetID: String? = nil)
    case discoveryConsent
    case genericEditor(pluginName: String)
    case resolveRequired(pluginName: String)
    case missing(pluginName: String)
    case scanRoots
}

public enum PluginBatchStatus: Equatable, Sendable {
    case idle
    case running(done: Int, total: Int, currentName: String)
    case paused(done: Int, total: Int, currentName: String)
}

public enum QueueJobKind: String, CaseIterable, Sendable {
    case audio = "Audio"
    case plugin = "Plugin"
}

public enum QueueFilterKind: String, CaseIterable, Sendable {
    case all = "Tất cả"
    case audio = "Audio"
    case plugin = "Plugin"
}

public struct LiveEQBandItem: Identifiable, Equatable, Sendable {
    public let id: String
    public var frequency: Double
    public var gain: Double
    public var q: Double
    public var filterType: String
    public var isEnabled: Bool
    public var locked: Bool

    public init(id: String, frequency: Double, gain: Double, q: Double, filterType: String, locked: Bool = false, isEnabled: Bool = true) {
        self.id = id; self.frequency = frequency; self.gain = gain; self.q = q; self.filterType = filterType; self.locked = locked; self.isEnabled = isEnabled
    }
}

public struct LiveEffectItem: Identifiable, Equatable, Sendable {
    public let id: String
    public let targetId: String
    public let type: String
    public var mode: String
    public var params: [String: String]
    public var nullParameterKeys: Set<String>
    public var parameterReadError: String?
    public var bands: [LiveEQBandItem]
    public var nativeParameterNames: [String: String]
    public var nativeReadOnlyParameters: Set<String>
    public var nativeParamLocks: Set<String>
    public var pluginLocked: Bool
    public var pluginRequired: Bool

    public init(id: String, targetId: String, type: String, mode: String, params: [String: String] = [:], bands: [LiveEQBandItem] = [],
                nativeParameterNames: [String: String] = [:], nativeReadOnlyParameters: Set<String> = [], nativeParamLocks: Set<String> = [], pluginLocked: Bool = false, pluginRequired: Bool = false, nullParameterKeys: Set<String> = [], parameterReadError: String? = nil) {
        self.id = id; self.targetId = targetId; self.type = type; self.mode = mode; self.params = params; self.bands = bands
        self.nullParameterKeys = nullParameterKeys
        self.parameterReadError = parameterReadError
        self.nativeParameterNames = nativeParameterNames; self.nativeReadOnlyParameters = nativeReadOnlyParameters
        self.nativeParamLocks = nativeParamLocks; self.pluginLocked = pluginLocked; self.pluginRequired = pluginRequired
    }
}

public struct LiveTrackItem: Identifiable, Equatable, Sendable {
    public let id: String
    public let assetId: String
    public let sha256: String
    public let name: String
    public let path: String
    public var role: String
    public var confidence: Double
    public var gainDb: Double
    public var pan: Double
    public var muted: Bool
    public var sampleRate: Int
    public var offsetFrames: Int64 = 0
    public var durationSec: Double

    public static func projectFrames(milliseconds: String, rate: Int) -> Int64? {
        guard rate > 0, let ms = Double(milliseconds.trimmingCharacters(in: .whitespacesAndNewlines)),
              ms.isFinite, abs(ms) < 1e9 else { return nil }
        return Int64(exactly: (ms * Double(rate) / 1000).rounded())
    }

    public func offsetText(rate: Int) -> String {
        guard rate > 0 else { return "" }
        let ms = Double(offsetFrames) * 1000 / Double(rate)
        return Int64(exactly: ms).map(String.init) ?? String(ms)
    }
    public var issues: [String]
    public var waveformPeaks: [Double]

    public init(
        id: String, assetId: String, name: String, path: String,
        sha256: String = "",
        role: String = "other", confidence: Double = 0.0,
        gainDb: Double = 0.0, pan: Double = 0.0, muted: Bool = false,
        sampleRate: Int = 48000, offsetFrames: Int64 = 0, durationSec: Double = 0.0,
        issues: [String] = [], waveformPeaks: [Double] = []
    ) {
        self.id = id; self.assetId = assetId; self.sha256 = sha256; self.name = name; self.path = path
        self.role = role; self.confidence = confidence; self.gainDb = gainDb
        self.pan = pan; self.muted = muted; self.sampleRate = sampleRate
        self.offsetFrames = offsetFrames; self.durationSec = durationSec; self.issues = issues; self.waveformPeaks = waveformPeaks
    }
}

public struct LiveQCGateItem: Identifiable, Equatable, Sendable {
    public let id: String
    public let value: String
    public let status: String
    public let threshold: String
    public let detail: String

    public init(id: String, value: String, status: String, threshold: String, detail: String) {
        self.id = id; self.value = value; self.status = status; self.threshold = threshold; self.detail = detail
    }
}

public struct LiveMixResultItem: Equatable, Sendable {
    public let versionId: String
    public let mixPath: String
    public let masterPath: String
    public let achievedLUFS: Double?
    public let truePeakDBTP: Double?
    public let qcOverall: String
    public let profile: String

    public init(versionId: String, mixPath: String, masterPath: String, achievedLUFS: Double?, truePeakDBTP: Double?, qcOverall: String, profile: String) {
        self.versionId = versionId; self.mixPath = mixPath; self.masterPath = masterPath
        self.achievedLUFS = achievedLUFS; self.truePeakDBTP = truePeakDBTP; self.qcOverall = qcOverall; self.profile = profile
    }
}

public struct LiveVersionItem: Identifiable, Equatable, Sendable {
    public let id: String
    public let label: String
    public let detail: String

    public init(id: String, label: String, detail: String) {
        self.id = id; self.label = label; self.detail = detail
    }
}

public struct QueueJobItem: Identifiable, Equatable, Sendable {
    public let id: String
    public let title: String
    public var subtitle: String
    public var actionTitle: String
    public let reorderDisabled: Bool
    public let kind: QueueJobKind
    public var isPaused: Bool
    public let runtimeState: String?
    public let projectID: String?
    public let versionID: String?

    public init(
        id: String,
        title: String,
        subtitle: String,
        actionTitle: String,
        reorderDisabled: Bool,
        kind: QueueJobKind,
        isPaused: Bool = false,
        runtimeState: String? = nil,
        projectID: String? = nil,
        versionID: String? = nil
    ) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.actionTitle = actionTitle
        self.reorderDisabled = reorderDisabled
        self.kind = kind
        self.isPaused = isPaused
        self.runtimeState = runtimeState; self.projectID = projectID; self.versionID = versionID
    }
}

public struct PluginRowItem: Identifiable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let vendor: String
    public let category: String
    public let format: String
    public var alternateFormats: [String]
    public var status: PluginRowStatus
    public var policy: String
    public var verifiedCapabilities: String
    public var knowledgeStatus: String
    public var revision: Int
    public var availability: String
    public var scanState: String
    public var quarantined: Bool

    public init(
        id: String,
        name: String,
        vendor: String,
        category: String,
        format: String,
        alternateFormats: [String] = [],
        status: PluginRowStatus,
        policy: String = "Tự động",
        verifiedCapabilities: String = "EQ bell (minh họa)",
        knowledgeStatus: String = "Đã lưu cục bộ",
        revision: Int = 0,
        availability: String = "present",
        scanState: String? = nil,
        quarantined: Bool = false
    ) {
        self.id = id
        self.name = name
        self.vendor = vendor
        self.category = category
        self.format = format
        self.alternateFormats = alternateFormats
        self.status = status
        self.policy = policy
        self.verifiedCapabilities = verifiedCapabilities
        self.knowledgeStatus = knowledgeStatus
        self.revision = revision
        self.availability = availability
        self.scanState = scanState ?? (status == .unscanned ? "unscanned" : "completed")
        self.quarantined = quarantined
    }
}

public enum PluginRowStatus: String, Equatable, Sendable {
    case ready = "Sẵn sàng"
    case partial = "Hỗ trợ một phần"
    case manualOnly = "Chỉ thủ công"
    case unscanned = "Chưa quét"
    case queued = "Đang chờ"
    case scanning = "Đang quét"
    case paused = "Tạm dừng"
    case failed = "Thất bại"

    public var actionLabel: String {
        switch self {
        case .ready, .partial, .manualOnly: "Chi tiết"
        case .unscanned: "Quét"
        case .queued: "Hủy"
        case .scanning: "Dừng"
        case .paused: "Tiếp tục"
        case .failed: "Thử lại"
        }
    }
}

public enum PluginFilterOption: String, CaseIterable, Sendable {
    case all = "Tất cả"
    case ready = "Sẵn sàng"
    case unscanned = "Chưa quét"
    case limited = "Hỗ trợ một phần"
    case errors = "Lỗi"
}

@MainActor
@Observable
public final class StudioUIState {
    public var currentRoute: StudioRoute = .home {
        didSet {
            if oldValue != currentRoute { invalidateModelNotice() }
            if oldValue == .tableOrDetail(.a105_export_cancelled), oldValue != currentRoute {
                cancelledExportOrigins.removeAll()
            }
        }
    }
    public var pinnedArtboard: ArtboardID? = nil
    public var activeDialog: ArtboardID? = nil {
        didSet {
            if oldValue != activeDialog && (oldValue == .a39_model_download || oldValue == .a45_model_remove || oldValue == .a63_license) {
                selectedModelRow = nil
            }
        }
    }
    public var activePluginModal: PluginModalKind? = nil

    public var isSidebarCollapsed: Bool = false
    public var isDevSwitcherPresented: Bool = false
    public var showSideBySideSVG: Bool = false
    public var language: StudioLanguage = .vi

    public var selectedProjectName: String = "Summer Night"
    public var liveOverviewVariant: ArtboardID = .a02_beat_vocal
    public var liveSelectedEffectID: String? = nil
    public var liveMasterBusID: String? = nil
    public var liveEffects: [LiveEffectItem] = []
    public var liveQueuePaused: Bool = false
    public var liveNotifications: [(id: String, message: String, read: Bool)] = []
    public var liveRuntimeReport: [String: String] = [:]
    public var liveModelsList: [[String: String]] = []
    public var modelListRefreshFailed = false
    public var currentModelRows: [[String: String]] { modelListRefreshFailed ? [] : liveModelsList }

    public func applyModelList(_ rows: [[String: String]]?, notifyFailure: Bool = true) {
        modelListRefreshFailed = rows == nil
        if let rows { liveModelsList = rows }
        // A missing selection in A39 means the recommended pack. Close the
        // stale single-model dialog instead of converting it to a pack.
        if let selectedModelRow, !currentModelRows.contains(selectedModelRow),
           activeDialog == .a39_model_download || activeDialog == .a45_model_remove {
            activeDialog = nil
        }
        if rows != nil {
            if listWarning { setListWarning(false) }
        } else if notifyFailure {
            setListWarning(true)
        }
    }
    public var livePerformanceMetrics: [(String, String)] = []
    public var liveStorageMetrics: [(String, String)] = []
    public var isPlaying: Bool = false
    public var abSelection: String = "B"
    public var isLoudnessMatched: Bool = true
    public var isTimeSynced: Bool = true
    public var liveLoudnessStatus = "unavailable"
    public var liveLoudnessReason = "unmeasured"
    public var liveRoleChoices: [LiveRoleChoice] = []
    public var liveRoleDraft: [String: String] = [:]
    public var liveRoleEdited: Set<String> = []
    public var liveRoleOptions: [String] = []
    public var liveRoleProjectID: String?
    public var liveRoleRevision: Int?
    public var liveRoleContext: UUID?
    public var liveRoleAttempt: UUID?
    public var liveRoleNeedsReload = false
    public var liveRoleApplying = false
    public var liveRoleCommitted = false
    public var liveRoleMessage: String?
    public func cancelRoleDraft() {
        guard !liveRoleApplying else { return }
        liveRoleChoices = []; liveRoleDraft = [:]; liveRoleEdited = []; liveRoleOptions = []
        liveRoleProjectID = nil; liveRoleRevision = nil; liveRoleContext = nil
        liveRoleAttempt = nil; liveRoleNeedsReload = false
        liveRoleCommitted = false; liveRoleMessage = nil
        if activeDialog == .a31_track_classify { activeDialog = nil }
    }
    public func roleTitle(_ role: String) -> String {
        let labels: [String: (String, String)] = [
            "lead_vocal": ("Giọng chính", "Lead vocal"), "backing_vocal": ("Giọng bè", "Backing vocal"),
            "harmony": ("Hòa bè", "Harmony"), "double_vocal": ("Giọng hát đôi", "Double vocal"), "adlib": ("Giọng điểm", "Ad-lib"),
            "beat": ("Nhạc nền", "Beat"), "kick": ("Trống kick", "Kick"), "snare": ("Trống snare", "Snare"),
            "hat": ("Hi-hat", "Hi-hat"), "cymbal": ("Chũm chọe", "Cymbal"), "tom": ("Trống tom", "Tom"),
            "percussion": ("Bộ gõ", "Percussion"), "drum_kit": ("Bộ trống", "Drum kit"),
            "electric_bass": ("Bass điện", "Electric bass"), "synth_bass": ("Bass tổng hợp", "Synth bass"), "sub_bass": ("Bass trầm", "Sub bass"),
            "acoustic_guitar": ("Guitar mộc", "Acoustic guitar"), "electric_guitar": ("Guitar điện", "Electric guitar"),
            "rhythm_guitar": ("Guitar đệm", "Rhythm guitar"), "lead_guitar": ("Guitar chính", "Lead guitar"),
            "piano": ("Piano", "Piano"), "keys": ("Đàn phím", "Keys"), "organ": ("Organ", "Organ"),
            "synth": ("Âm tổng hợp", "Synth"), "strings": ("Bộ dây", "Strings"), "brass": ("Kèn đồng", "Brass"),
            "woodwinds": ("Kèn gỗ", "Woodwinds"), "fx": ("Hiệu ứng", "FX"), "ambience": ("Âm nền môi trường", "Ambience"),
            "room": ("Âm phòng", "Room"), "other": ("Trung tính / khác", "Neutral / other")
        ]
        guard let pair = labels[role] else { return role.replacingOccurrences(of: "_", with: " ") }
        return language == .en ? pair.1 : pair.0
    }
    public var playbackMatchDB: Double { 0 } // Legacy numeric callers do not represent a measured native pair.
    public var loudnessStatusText: String {
        if !isLoudnessMatched { return t("Đã tắt cân độ to") }
        if liveLoudnessStatus == "verificationPending" || liveLoudnessStatus == "verifying" {
            return t("Đang kiểm tra A/B · Phát ở mức gốc")
        }
        if liveLoudnessStatus == "ready" { return t("Đã cân độ to hai bản") }
        if liveLoudnessStatus == "measuring" || liveLoudnessStatus == "pending" { return t("Đang đo độ to hai bản…") }
        return t(liveLoudnessReason == "range" ? "Chênh lệch quá lớn để cân độ to an toàn." : "Chưa đủ dữ liệu để cân độ to hai bản.")
    }
    public var unreadNotifications: Int = StudioRenderEnvironment.isSnapshotMode ? 2 : 0

    // Interactive UI-only control states
    public var settingsToggleValues: [String: Bool] = [:]
    public var settingsSelectValues: [String: String] = [:]
    public var liveSettingsRevision: Int = 0
    public var liveOpenResultOnCompletion = true
    public var dialogCheckboxValues: [String: Bool] = [:]
    public var trackMuteStates: [String: Bool] = [:]
    public var trackSoloStates: [String: Bool] = [:]
    public var trackFaderValues: [String: Double] = [:]
    public var effectCheckboxValues: [String: Bool] = [:]
    public var effectSliderValues: [String: CGFloat] = [:]

    // Queue V5 + V6 union jobs
    public var queueFilter: QueueFilterKind = .all
    public var queueJobs: [QueueJobItem] = StudioRenderEnvironment.isSnapshotMode ? [
        QueueJobItem(id: "job-summer-night", title: "Summer Night", subtitle: "Đang xử lý · 62%", actionTitle: "Hủy", reorderDisabled: true, kind: .audio),
        QueueJobItem(id: "job-acoustic", title: "Acoustic Session", subtitle: "Đang chờ · 12 track", actionTitle: "Xóa tác vụ", reorderDisabled: false, kind: .audio),
        QueueJobItem(id: "job-new-song", title: "New Song", subtitle: "Đang chờ · stereo", actionTitle: "Xóa tác vụ", reorderDisabled: false, kind: .audio),
        QueueJobItem(id: "job-vocal-demo", title: "Vocal Demo", subtitle: "Hoàn tất", actionTitle: "Mở kết quả", reorderDisabled: true, kind: .audio),
        QueueJobItem(id: "job-live-take", title: "Live Take", subtitle: "Lỗi nguồn", actionTitle: "Thử lại", reorderDisabled: true, kind: .audio),
        QueueJobItem(id: "job-plugin-loudmax", title: "Quét Plugin · LoudMax", subtitle: "Đang chờ · AUv2", actionTitle: "Hủy", reorderDisabled: false, kind: .plugin)
    ] : []

    // Plugin Library V6.0 UI-only state
    public var pluginAutoEnabled: Bool = true
    public var pluginRootLabels: [String: String] = [:]
    public var livePluginLogInstallationID: String?
    public var livePluginLogDiagnosticID: String?
    public var livePluginLogText = ""
    public var livePluginPendingParameterSaves: Set<String> = []
    public var livePluginCompletedParameterSaves: Set<String> = []
    public var livePluginEditorEffectID: String?
    public var livePluginEditorPending = false
    public var pluginDiscoveryConsent: Bool = StudioRenderEnvironment.isSnapshotMode
    public var pluginSearchQuery: String = ""
    public var pluginFilter: PluginFilterOption = .all
    public var pluginItems: [PluginRowItem] = StudioRenderEnvironment.isSnapshotMode ? PluginFixtures.defaultLibraryRows : []
    public var selectedPluginIDs: Set<String> = []
    public var pluginBatchStatus: PluginBatchStatus = .idle
    public var pluginScanRoots: [String] = [
        "/Library/Audio/Plug-Ins/VST3",
        "/Library/Audio/Plug-Ins/Components"
    ]

    // UI-only Undo / Redo history
    public var undoStack: [String] = []
    public var redoStack: [String] = []

    // Interactive feedback & live backend hook (nil/empty in snapshot tests)
    public private(set) var noticeRevision = 0

    public func beginManualNotice() -> Int {
        modelNoticeOwner &+= 1
        noticeRevision &+= 1
        return noticeRevision
    }

    // Reads and dismissal of an earlier toast never take ownership from an operation.
    public private(set) var modelNoticeOwner = 0
    private var modelResult: StudioStrings.ModelResult?
    private var listWarning = false
    private var ordinaryToastIsError = false
    private var ordinaryToastOwner = 0
    private var ordinaryToast: String?
    private var toastPresentation = 0

    public func invalidateModelNotice() {
        modelNoticeOwner &+= 1
        modelResult = nil
        listWarning = false
    }

    public func beginModelNotice() -> Int {
        _ = beginManualNotice()
        // A combined message becomes a standalone warning.
        if modelResult != nil && listWarning { toastPresentation &+= 1 }
        modelResult = nil
        return modelNoticeOwner
    }

    public func showModelResult(_ result: StudioStrings.ModelResult, owner: Int) {
        guard owner == modelNoticeOwner else { return }
        modelResult = result.message(language: language) == nil ? nil : result
        if modelResult != nil || listWarning {
            ordinaryToast = nil
            toastPresentation &+= 1
            noticeRevision &+= 1
        }
    }

    private func setListWarning(_ enabled: Bool) {
        guard listWarning != enabled else { return }
        listWarning = enabled
        ordinaryToast = nil
        toastPresentation &+= 1
        if enabled { noticeRevision &+= 1 }
    }

    public var modelToastIsError: Bool { listWarning || modelResult?.isError == true || (ordinaryToast != nil && ordinaryToastIsError) }

    public var toastMessage: String? {
        get {
            if modelResult == nil && !listWarning { return ordinaryToast.map { ordinaryToastIsError ? StudioStrings.localizeError($0, language: language) : t($0) } }
            return StudioStrings.modelMessage(modelResult?.message(language: language),
                                              listFailed: listWarning, language: language)
        }
        set {
            invalidateModelNotice()
            ordinaryToastOwner &+= 1
            ordinaryToastIsError = false
            ordinaryToast = newValue
            if newValue != nil {
                toastPresentation &+= 1
                noticeRevision &+= 1
            }
        }
    }

    @discardableResult public func beginToastOperation() -> Int {
        ordinaryToastOwner &+= 1
        return ordinaryToastOwner
    }

    public func ownsToastOperation(_ owner: Int) -> Bool { ordinaryToastOwner == owner }

    public func captureToastOperation() -> Int { ordinaryToastOwner }

    /// Background reads observe the current notice; they do not supersede a pending user action.
    public func toastOperation(for command: String) -> Int {
        let reads: Set<String> = ["plugin.ui.detail", "preset.list", "storage.measureCache", "version.list", "queue.list",
            "plugin.ui.list", "plugin.list", "plugin.ui.jobs", "plugin.ui.batchGet", "plugin.ui.log", "model.list",
            "project.search", "project.inspect", "plugin.ui.picker", "queue.editDialog",
            "plugin.ui.closeDetail", "plugin.ui.selectRows", "plugin.ui.copyLog"]
        return reads.contains(command) ? captureToastOperation() : beginToastOperation()
    }

    public func showError(_ key: String, owner: Int? = nil) {
        if let owner, owner != ordinaryToastOwner { return }
        // An unscoped error is a new notice, so older async operations cannot replace it.
        if owner == nil { ordinaryToastOwner &+= 1 }
        invalidateModelNotice()
        ordinaryToast = key
        ordinaryToastIsError = true
        toastPresentation &+= 1
        noticeRevision &+= 1
    }

    public enum ToastID: Equatable {
        case model(Int)
        case ordinary(Int)
    }

    public var toastID: ToastID {
        modelResult != nil || listWarning ? .model(toastPresentation) : .ordinary(toastPresentation)
    }

    public func dismissToast(_ id: ToastID) {
        guard id == toastID, ordinaryToast != nil || modelResult != nil || listWarning else { return }
        // beginModelNotice clears the previous result. Only a visible result
        // belongs to the current operation; a warning alone may predate it.
        if modelResult != nil {
            invalidateModelNotice()
        } else {
            ordinaryToast = nil
            listWarning = false
        }
    }

    public func expireToast(_ id: ToastID) {
        guard id == toastID, !modelToastIsError else { return }
        // Automatic expiry of a previous message must not cancel pending work.
        ordinaryToast = nil
        modelResult = nil
    }

    public var lastDispatchedCommand: String? = nil
    public var lastPluginActionID: String? = nil
    public var liveCommandHandler: (@MainActor (String, [String: String]) -> Void)? = nil
    public var onRequestImportAudio: (@MainActor () -> Void)? = nil
    public var onRequestExportAudio: (@MainActor () -> Void)? = nil
    public var onRequestExportDiagnostics: (@MainActor () -> Void)? = nil
    public var liveImportedPaths: [String] = []
    public var liveLastMasterPath: String? = nil
    public var liveCacheBytes: Int64?
    public var liveRoutingNodes: [(id: String, name: String, isTrack: Bool, destination: String?)] = []
    public var liveRoutingEdges: [(id: String, source: String, destination: String, enabled: Bool, locked: Bool, json: String)] = []
    public var liveRoutingDestinations: [String: String] = [:]
    public var liveRoutingEnabled: [String: Bool] = [:]
    public var liveRoutingSave: LiveRoutingSave?
    var routingDrafts: [String: LiveRoutingSave] = [:]
    var routingPrunedProjects: Set<String> = []
    public var liveRoutingDraftWarning: String? {
        guard let id = liveProjectId, routingPrunedProjects.contains(id) else { return nil }
        return t("Đã bỏ các chỉnh sửa trỏ tới track, bus hoặc đường nối không còn tồn tại. Các chỉnh sửa còn hợp lệ được giữ lại.")
    }
    public var livePluginJobs: [String: [String: String]] = [:]
    public var liveQueuedIntentJSON: String?
    public var liveQueuedAutoExport = false
    public var liveTask = "mix_master"
    public var liveMode = "smart"
    public var liveHasSeparationModel = false
    public var liveExports: [String: LiveExportContext] = [:]
    public var liveExportIDs: [String: String] { liveExports.mapValues(\.id) }
    var cancelledExportOrigins: [String: StudioRoute] = [:]
    public var liveActiveJobID: String? = nil
    public var liveJobStageLabel: String = "Đang xử lý…"
    public var liveJobProgressByID:[String:Double] = [:]
    public var liveQueueNeedsReview=false
    public var liveCodeLicenseSummary=""
    public var liveJobProgress: Double = 0.0
    public var liveDiagnosticsLog: String = ""
    public var liveMixPeaks: [Double] = []
    public var liveMasterPeaks: [Double] = []
    public var liveSelectionStartSec: Double? = nil
    public var liveSelectionEndSec: Double? = nil
    public var liveReferencePath: String? = nil
    public var savedReferencePath: String?
    public var savedReferenceStrength = 50
    public var savedReferencePreserveDynamics = true
    public var savedProcessingIntensity = 50
    public var liveProjectPluginPolicy: String = "inherit"
    public var liveTracks: [LiveTrackItem] = []
    public var liveMixResult: LiveMixResultItem? = nil
    public var liveQCGates: [LiveQCGateItem] = []
    public var liveVersions: [LiveVersionItem] = []
    public var liveSelectedVersionID: String? = nil
    public var liveVersionBusy = false
    public var liveSearchResults: [StudioProjectItem] = []
    public var liveIntentStatus: String? = nil
    public var liveIntentGoalsSummary: String? = nil
    public var liveIntentDraftJSON: String? = nil
    public var liveIntentDraftRevision: Int? = nil
    public var liveIntentSourceText: String = ""
    public var liveIntentGoals: [String:Int] = ["vocal":50,"bass":50,"space":50,"punch":50]
    public var liveIntentGoalsDirty = false
    public var liveIntentApplying = false
    public var livePresets:[LivePresetItem] = []
    public var livePresetBusy = false
    public var livePlayheadProgress: Double = 0.0
    public var liveTimeLabel: String? = nil
    public var livePlaybackTotalFrames: Int64 = 0
    public var liveMeterPeakDB: Double = -60.0
    public var liveSelectedMasteringProfile: String = "balanced"
    public var liveProjects: [StudioProjectItem] = []
    public var liveProjectId: String? = nil
    public var liveProjectSampleRate:Int = 48000
    public var liveRenderStale: Bool = false
    public private(set) var viewingHistoricalVersion = false

    /// A save or rename advances CAS without invalidating the published audio.
    public func updateRenderStatus(selectedID: String?, currentID: String?, invalidated: Bool?,
                                   projectRevision: Int?, versionRevision: Int?) {
        viewingHistoricalVersion = selectedID != nil && currentID != nil && selectedID != currentID
        if selectedID == nil {
            liveRenderStale = invalidated == true
        } else if invalidated == true || viewingHistoricalVersion {
            liveRenderStale = true
        } else if currentID == selectedID && invalidated == false {
            liveRenderStale = false
        } else {
            // Legacy projects may lack one of the publication fields.
            liveRenderStale = projectRevision == nil || projectRevision != versionRevision
        }
        if case .results = currentRoute { currentRoute = .results(stale: liveRenderStale) }
    }
    public var pendingResetEffectContext: (effectId: String, targetId: String, effectType: String)? = nil
    public var pendingResetEffectGroups: [(effectId: String, targetId: String, effectType: String)] = []
    public var pendingReplaceEffectID: String? = nil
    public private(set) var selectedModelRow: [String: String]?
    public var liveSelectedModelID: String? { selectedModelRow?["modelId"] }

    public func openModelLicense(_ row:[String:String]?=nil) {
        activeDialog = .a63_license
        selectedModelRow=row
    }

    public func openModelDialog(_ row: [String: String]? = nil, remove: Bool = false) {
        guard row == nil || !modelListRefreshFailed else { return }
        activeDialog = remove ? .a45_model_remove : .a39_model_download
        selectedModelRow = row
    }

    public var liveEditingQueueJobID: String? = nil
    public var liveLastAutomationFrame: Int64? = nil
    public var liveProjectRevision: Int = 0
    public var liveProjectGraphJSON: String? = nil
    public var liveSelectedTrackID:String? = nil

    public init() {}

    public func effectModeLabel(artboard: ArtboardID, target: String?) -> String {
        guard let target else { return t("Chưa thêm") }
        let groups = Set(StudioRegistryStore.shared.effectGroups(forArtboardNumber: Int(artboard.rawValue.prefix(while: { $0 != "-" })) ?? 0).map(\.id))
        let modes = Set(liveEffects.filter { $0.targetId == target && groups.contains($0.type) }.map(\.mode))
        guard !modes.isEmpty else { return t("Chưa thêm") }
        return modes.sorted().map { t(["auto":"Tự động","manual":"Thủ công","off":"Tắt"][$0] ?? $0) }.joined(separator:" / ")
    }
    public var liveLoudnessLabel: String {
        let intent = liveIntentDraftJSON.flatMap { try? JSONSerialization.jsonObject(with:Data($0.utf8)) as? [String:Any] }
        let loudness = intent?["loudness"] as? [String:Any]
        if loudness?["mode"] as? String == "custom", let target = loudness?["targetLUFS"] as? Double { return String(format:"%.1f LUFS",target) }
        return t("Tự động")
    }

    public func t(_ vi: String) -> String {
        StudioStrings.t(vi, language: language)
    }

    public func dispatchAction(_ command: String, payload: [String: String] = [:], message: String? = nil) {
        if !StudioRenderEnvironment.isSnapshotMode,
           command == "processing.start" || (command == "intent.apply" && payload["processAfterApply"] == "true"),
           liveTracks.isEmpty {
            toastMessage = t("Dự án chưa có tệp âm thanh")
            return
        }
        lastDispatchedCommand = command
        if StudioRenderEnvironment.isSnapshotMode { undoStack.append(command);redoStack.removeAll() }
        if let message {
            toastMessage = message
        }
        liveCommandHandler?(command, payload)
    }

    public func dispatchMockAction(_ command: String, message: String? = nil) {
        dispatchAction(command, payload: [:], message: StudioRenderEnvironment.isSnapshotMode ? message : nil)
    }

    public func requestImportAudio() {
        if StudioRenderEnvironment.isSnapshotMode { activeDialog = .a30_import }
        else { onRequestImportAudio?() }
    }

    public func requestExportAudio() {
        if StudioRenderEnvironment.isSnapshotMode { activeDialog = .a35_export }
        else { onRequestExportAudio?() }
    }

    public func togglePlayback() {
        if StudioRenderEnvironment.isSnapshotMode { isPlaying.toggle() }
        else { dispatchAction(isPlaying ? "playback.pause" : "playback.play") }
    }

    public func seekPlayback(to progress: Double) {
        guard progress.isFinite, livePlaybackTotalFrames > 0,
              let frame = Int64(exactly: (min(1, max(0, progress)) * Double(livePlaybackTotalFrames)).rounded(.down)) else { return }
        dispatchAction("playback.seek", payload: ["frame": String(frame)])
    }

    public func reorderQueueJob(_ id: String, by delta: Int) {
        guard delta == -1 || delta == 1 else { return }
        var ordered = queueJobs.filter { $0.kind == .audio && $0.runtimeState == "queued" }.map(\.id)
        guard let index = ordered.firstIndex(of: id), ordered.indices.contains(index + delta) else { return }
        ordered.swapAt(index, index + delta)
        guard let data = try? JSONEncoder().encode(ordered), let json = String(data: data, encoding: .utf8) else { return }
        dispatchAction("queue.reorder", payload: ["orderedJobIds": json])
    }

    public func performQueueJobAction(_ job: QueueJobItem) {
        guard let status = job.runtimeState else { return }
        if job.kind == .plugin {
            if status == "paused" {
                dispatchPluginUIAction("plugin.ui.jobResume", payload: ["jobId": job.id])
            } else if ["queued", "running", "pause_requested"].contains(status) {
                dispatchPluginUIAction("plugin.ui.jobCancel", payload: ["jobId": job.id])
            }
            return
        }
        if ["completed", "partial"].contains(status), let project = job.projectID, let version = job.versionID {
            dispatchAction("queue.openResult", payload: ["jobId": job.id, "projectId": project, "versionId": version]); return
        }
        let command: String
        switch status {
        case "queued": command = "queue.remove"
        case "running": command = "processing.pause"
        case "paused": command = "processing.resume"
        case "failed", "cancelled", "partial": command = "processing.retry"
        default: return
        }
        dispatchAction(command, payload: ["jobId": job.id])
    }

    public func dispatchPluginUIAction(_ actionID: String, payload: [String: String] = [:], message: String? = nil) {
        lastPluginActionID = actionID
        dispatchAction(actionID, payload: payload, message: StudioRenderEnvironment.isSnapshotMode ? message : nil)
    }

    public func openPluginLog(_ plugin: PluginRowItem) {
        livePluginLogInstallationID = plugin.id; livePluginLogDiagnosticID = nil; livePluginLogText = "Đang đọc nhật ký…"
        activePluginModal = .log(pluginName: plugin.name)
        dispatchPluginUIAction("plugin.ui.log", payload: ["installationId": plugin.id])
    }

    public func undo() {
        if !StudioRenderEnvironment.isSnapshotMode { liveCommandHandler?("edit.undo",[:]);return }
        guard let last = undoStack.popLast() else {
            toastMessage = t("Không có thao tác để hoàn tác")
            return
        }
        redoStack.append(last)
        toastMessage = "\(t("Hoàn tác")): \(last)"
    }

    public func redo() {
        if !StudioRenderEnvironment.isSnapshotMode { liveCommandHandler?("edit.redo",[:]);return }
        guard let next = redoStack.popLast() else {
            toastMessage = t("Không có thao tác để làm lại")
            return
        }
        undoStack.append(next)
        toastMessage = "\(t("Làm lại")): \(next)"
    }

    public func selectSidebar(_ item: StudioSidebarSelection) {
        pinnedArtboard = nil
        activeDialog = nil
        activePluginModal = nil
        switch item {
        case .newProject:
            currentRoute = .home
        case .search:
            currentRoute = .search
        case .queue:
            dispatchPluginUIAction("plugin.ui.jobs")
            currentRoute = .queue
        case .project(let id):
            if StudioRenderEnvironment.isSnapshotMode {
                selectedProjectName = id
                currentRoute = .overview(.a02_beat_vocal)
            } else { dispatchAction("project.open", payload: ["projectId": id]) }
        case .settings:
            currentRoute = .settings(.general)
        }
    }

    public func setIntentGoal(_ key:String, value:Int) {
        guard liveIntentGoals[key] != nil else { return }
        liveIntentGoals[key]=min(100,max(0,value));liveIntentGoalsDirty=true
        liveIntentStatus="DRAFT_CHANGED"
    }

    public func setIntentDraft(json:String,status:String,sourceText:String,revision:Int) throws {
        guard let intent=try JSONSerialization.jsonObject(with:Data(json.utf8)) as? [String:Any],
              let goals=intent["goals"] as? [String:Int],Set(goals.keys)==Set(["vocal","bass","space","punch"]),
              goals.values.allSatisfy({ (0...100).contains($0) }) else { throw CocoaError(.coderReadCorrupt) }
        liveIntentDraftJSON=json;liveIntentDraftRevision=revision;liveIntentSourceText=sourceText
        liveIntentGoals=goals;liveIntentGoalsDirty=false;liveIntentStatus=status
        if let profile=intent["styleTarget"] as? String { liveSelectedMasteringProfile=profile }
        liveTask = intent["task"] as? String ?? "mix_master"
        liveMode = intent["mode"] as? String ?? "smart"
        liveIntentGoalsSummary=String(data:try JSONSerialization.data(withJSONObject:goals,options:.sortedKeys),encoding:.utf8)
    }

    public func clearLiveProject() {
        captureRoutingDraftEdits()
        selectedProjectName = ""
        livePlaybackTotalFrames = 0; livePlayheadProgress = 0; liveTimeLabel = nil
        liveProjectRevision = 0
        liveProjectId = nil; liveProjectGraphJSON = nil; liveProjectSampleRate=48000;liveSelectedTrackID=nil
        liveSelectedEffectID = nil; liveMasterBusID = nil; liveEffects = []
        livePluginPendingParameterSaves = []; livePluginCompletedParameterSaves = []
        livePluginEditorEffectID = nil
        livePluginEditorPending = false
        liveRenderStale = false; viewingHistoricalVersion = false; pendingResetEffectContext = nil; pendingReplaceEffectID = nil
        liveTracks = []; liveImportedPaths = []; liveLastMasterPath = nil; liveActiveJobID = nil
        liveJobStageLabel = "Đang xử lý…"; liveJobProgress = 0.0
        liveMixPeaks = []; liveMasterPeaks = []
        liveSelectionStartSec = nil; liveSelectionEndSec = nil
        liveReferencePath = nil; savedReferencePath = nil; savedReferenceStrength = 50
        savedReferencePreserveDynamics = true; savedProcessingIntensity = 50
        liveProjectPluginPolicy = "inherit"
        liveMixResult = nil; liveQCGates = []; liveVersions = []; liveSelectedVersionID = nil
        liveIntentStatus = nil; liveIntentGoalsSummary = nil
        liveIntentDraftJSON=nil;liveIntentDraftRevision=nil;liveIntentSourceText=""
        liveIntentGoals=["vocal":50,"bass":50,"space":50,"punch":50];liveIntentGoalsDirty=false;liveIntentApplying=false
        liveSelectedMasteringProfile="balanced";liveTask="mix_master";liveMode="smart";liveRoutingNodes=[];liveRoutingEdges=[];liveRoutingDestinations=[:];liveRoutingEnabled=[:]
        liveRoutingSave = nil; cancelledExportOrigins.removeAll(); liveHasSeparationModel = false
        livePlayheadProgress = 0; liveTimeLabel = nil; liveMeterPeakDB = -120
        isPlaying = false; abSelection = "B"
        liveLoudnessStatus = "unavailable"; liveLoudnessReason = "unmeasured"
        liveRoleApplying = false; cancelRoleDraft()
        trackMuteStates = [:]; trackSoloStates = [:]; trackFaderValues = [:]
        effectCheckboxValues = [:]; effectSliderValues = [:]; dialogCheckboxValues = [:]
        pendingResetEffectContext = nil; pendingResetEffectGroups = []
        liveLastAutomationFrame = nil
        undoStack = []; redoStack = []
    }

    public func hydrateLiveProject(id: String, name: String, graphJSON: String, resetPresentation:Bool = true) throws {
        guard resetPresentation || liveProjectId==id else { throw CocoaError(.coderReadCorrupt) }
        guard let graph = try JSONSerialization.jsonObject(with: Data(graphJSON.utf8)) as? [String: [[String: Any]]],
              let project = graph["projects"]?.first, project["id"] as? String == id else {
            throw CocoaError(.coderReadCorrupt)
        }
        guard routingDrafts[id] == nil || liveProjectId != id || (project["revision"] as? Int ?? 0) >= liveProjectRevision else { throw CocoaError(.coderReadCorrupt) }
        try validateRoutingDraftGraph(graph, projectID: id)
        func document(_ row: [String: Any]) -> [String: Any] {
            guard let json = row["document"] as? String else { return [:] }
            return (try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any]) ?? [:]
        }
        let assets = Dictionary(uniqueKeysWithValues: (graph["assets"] ?? []).compactMap { row -> (String, (doc: [String: Any], sha: String))? in
            guard let assetID = row["id"] as? String else { return nil }
            return (assetID, (document(row), row["sha256"] as? String ?? ""))
        })
        let projectRate = project["sample_rate"] as? Int ?? 48000
        let tracks = (graph["tracks"] ?? []).compactMap { row -> LiveTrackItem? in
            guard let trackID = row["id"] as? String, let assetID = row["asset_id"] as? String,
                  row["project_id"] as? String == id, let assetTuple = assets[assetID] else { return nil }
            let asset = assetTuple.doc
            let doc = document(row)
            let sr = asset["sampleRate"] as? Int ?? 48000
            let analysis = doc["analysis"] as? [String: Any] ?? [:]
            let role = analysis["role"] as? [String: Any] ?? [:]
            let plan = analysis["plan"] as? [String: Any] ?? [:]
            return LiveTrackItem(id: trackID, assetId: assetID, name: doc["name"] as? String ?? trackID,
                path: asset["path"] as? String ?? doc["path"] as? String ?? "",
                sha256: assetTuple.sha,
                role: doc["role"] as? String ?? "other", confidence: doc["roleConfidence"] as? Double ?? role["confidence"] as? Double ?? 0,
                gainDb: doc["gainDb"] as? Double ?? 0, pan: doc["pan"] as? Double ?? 0,
                muted: (doc["renderMute"] as? Bool) == true || (doc["muted"] as? Bool) == true || (doc["muted"] as? Int) == 1,
                sampleRate: sr,
                offsetFrames: (doc["offsetFrames"] as? Int64) ?? LiveTrackItem.projectFrames(milliseconds: String(doc["offsetMs"] as? Double ?? 0), rate: projectRate) ?? 0,
                durationSec: asset["durationSec"] as? Double ?? Double(asset["frames"] as? Int ?? 0) / Double(max(1,sr)),
                issues: (plan["issues"] as? [[String: Any]] ?? []).compactMap { $0["type"] as? String },
                waveformPeaks: asset["waveformPeaks"] as? [Double] ?? [])
        }
        captureRoutingDraftEdits()
        if resetPresentation { clearLiveProject() }
        liveProjectId = id; selectedProjectName = project["name"] as? String ?? name; liveProjectGraphJSON = graphJSON
        let projType = project["type"] as? String ?? "beat_vocal"
        liveOverviewVariant = projType == "multitrack" ? .a03_multitrack : (projType == "full_song" ? .a04_full_song : .a02_beat_vocal)
        liveProjectSampleRate = projectRate
        liveProjectRevision = project["revision"] as? Int ?? 0
        liveTracks = tracks; liveImportedPaths = tracks.map(\.path)
        if !tracks.contains(where: { $0.id==liveSelectedTrackID }) { liveSelectedTrackID=tracks.first?.id }
        liveRoutingNodes = (graph["tracks"] ?? []).compactMap { row in
            guard let id = row["id"] as? String else { return nil }
            return (id, document(row)["name"] as? String ?? id, true, row["bus_id"] as? String)
        } + (graph["buses"] ?? []).compactMap { row in
            guard let id = row["id"] as? String else { return nil }
            return (id, document(row)["name"] as? String ?? id, false, row["parent_id"] as? String)
        }
        liveRoutingEdges = (graph["routing_edges"] ?? []).compactMap { row in
            let d = document(row)
            guard let id = row["id"] as? String, let source = (d["sourceId"] ?? d["src"]) as? String,
                  let destination = (d["destId"] ?? d["dst"]) as? String else { return nil }
            let canonical: [String: Any] = ["id": id, "sourceId": source, "destId": destination,
                "type": d["type"] ?? "audio", "gainDb": d["gainDb"] ?? 0, "prePost": d["prePost"] ?? "post", "enabled": d["enabled"] ?? true]
            guard let data = try? JSONSerialization.data(withJSONObject: canonical), let json = String(data: data, encoding: .utf8) else { return nil }
            return (id, source, destination, d["enabled"] as? Bool ?? true, d["locked"] as? Bool ?? false, json)
        }
        liveRoutingDestinations = [:]; liveRoutingEnabled = [:]
        liveMasterBusID = (graph["buses"] ?? []).first(where: { row in
            let doc = document(row)
            let kind = doc["kind"] as? String ?? doc["type"] as? String ?? "master"
            return kind == "master" && (row["parent_id"] == nil || row["parent_id"] is NSNull)
        })?["id"] as? String
        liveEffects = (graph["effects"] ?? []).compactMap { row -> LiveEffectItem? in
            guard let eid = row["id"] as? String else { return nil }
            let target = (row["target_track_id"] as? String) ?? (row["target_bus_id"] as? String) ?? ""
            let doc = document(row)
            let effType = (doc["type"] as? String) ?? (doc["effectType"] as? String) ?? ""
            let mode = (doc["mode"] as? String) ?? "manual"
            var flatParams: [String: String] = [:]
            var nullParameterKeys = Set<String>()
            var parameterReadError: String?
            var parameters = doc["params"] as? [String: Any]
            if ["offset_phase", "parallel_compression"].contains(effType) {
                if doc["params"] != nil, parameters == nil { parameterReadError = "effect.invalidParameters" }
                if let legacy = doc["paramsJson"], !(legacy is NSNull) {
                    if let raw = legacy as? String,
                       let decoded = try? JSONSerialization.jsonObject(with: Data(raw.utf8), options: .fragmentsAllowed),
                       let values = decoded as? [String: Any] {
                        parameters = (parameters ?? [:]).merging(values) { current, _ in current }
                    } else { parameterReadError = "effect.invalidParameters" }
                }
            }
            if let pObj = parameters {
                for (k, v) in pObj where k != "bands" {
                    if let num = v as? NSNumber, CFGetTypeID(num) == CFBooleanGetTypeID() {
                        flatParams[k] = num.boolValue ? "true" : "false"
                    } else if let n = v as? NSNumber {
                        flatParams[k] = "\(n)"
                    } else if let s = v as? String {
                        flatParams[k] = s
                    } else if v is NSNull {
                        flatParams[k] = "null"
                        nullParameterKeys.insert(k)
                    } else if JSONSerialization.isValidJSONObject(v), let data = try? JSONSerialization.data(withJSONObject:v,options:.sortedKeys), let json = String(data:data,encoding:.utf8) {
                        flatParams[k] = json
                    }
                }
            }
            var parsedBands: [LiveEQBandItem] = []
            let rawBands = (doc["bands"] as? [[String: Any]]) ?? ((doc["params"] as? [String: Any])?["bands"] as? [[String: Any]]) ?? []
            for b in rawBands {
                guard let bid = b["id"] as? String else { continue }
                let bp = (b["params"] as? [String: Any]) ?? b
                parsedBands.append(LiveEQBandItem(
                    id: bid,
                    frequency: (bp["parametric_eq.frequency"] as? Double) ?? 320.0,
                    gain: (bp["parametric_eq.gain"] as? Double) ?? 0.0,
                    q: (bp["parametric_eq.q"] as? Double) ?? 1.2,
                    filterType: (bp["parametric_eq.filterType"] as? String) ?? "bell",
                    locked: (b["locked"] as? Bool) == true,
                    isEnabled: (bp["parametric_eq.bandEnabled"] as? Bool) ?? true
                ))
            }
            let pinRow = (graph["plugin_effect_pins"] ?? []).first { $0["effect_id"] as? String == eid }
            let pin = pinRow.map(document) ?? (doc["pluginPin"] as? [String: Any]) ?? [:]
            let profileID = pinRow?["profile_id"] as? String
            let profile = (graph["plugin_profiles"] ?? []).first { $0["profile_id"] as? String == profileID }.map(document) ?? [:]
            var nativeNames: [String: String] = [:], nativeReadOnly = Set<String>()
            if effType == "external_plugin" {
                flatParams = [:]
                let saved = pin["nativeParams"] as? [String: Any] ?? [:]
                for descriptor in profile["nativeParameters"] as? [[String: Any]] ?? [] {
                    guard descriptor["hidden"] as? Bool != true, let id = descriptor["nativeParamId"] as? String, !id.isEmpty,
                          let value = (saved[id] as? Double) ?? (descriptor["currentNormalized"] as? Double), value.isFinite, (0...1).contains(value) else { continue }
                    flatParams[id] = String(value)
                    nativeNames[id] = (descriptor["title"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? id
                    if descriptor["readOnly"] as? Bool == true || descriptor["meter"] as? Bool == true { nativeReadOnly.insert(id) }
                }
            }
            let mergedLocks = Set((pin["nativeParamLocks"] as? [String] ?? []) + (doc["paramLocks"] as? [String] ?? []) + (doc["locks"] as? [String:Bool] ?? [:]).filter { $0.value }.map(\.key))
            return LiveEffectItem(id: eid, targetId: target, type: effType, mode: mode, params: flatParams, bands: parsedBands,
                nativeParameterNames: nativeNames, nativeReadOnlyParameters: nativeReadOnly,
                nativeParamLocks: mergedLocks, pluginLocked: pin["locked"] as? Bool == true || doc["locked"] as? Bool == true, pluginRequired: pin["required"] as? Bool == true, nullParameterKeys: nullParameterKeys, parameterReadError: parameterReadError)
        }
        trackMuteStates = Dictionary(uniqueKeysWithValues: tracks.map { ($0.id, $0.muted) })
        let trackIDs = Set(tracks.map(\.id))
        trackSoloStates = trackSoloStates.filter { trackIDs.contains($0.key) }
        trackFaderValues = Dictionary(uniqueKeysWithValues: tracks.map { ($0.id, $0.gainDb) })
        liveVersions = (graph["render_versions"] ?? []).compactMap { row in
            guard let versionID = row["id"] as? String else { return nil }
            return LiveVersionItem(id: versionID, label: versionID, detail: row["snapshot_hash"] as? String ?? "")
        }
        let projectDoc = document(project)
        let selected = (graph["render_versions"] ?? []).first {
            $0["id"] as? String == liveSelectedVersionID && $0["project_id"] as? String == id
        }
        let version = selected.flatMap { document($0)["version"] as? [String: Any] }
        updateRenderStatus(selectedID: liveSelectedVersionID, currentID: projectDoc["currentVersionId"] as? String,
                           invalidated: projectDoc["renderStale"] as? Bool, projectRevision: project["revision"] as? Int,
                           versionRevision: version?["projectRevision"] as? Int)
        let savedIntent = projectDoc["intent"] as? [String: Any] ?? [:]
        savedProcessingIntensity = savedIntent["intensity"] as? Int ?? 50
        savedReferenceStrength = savedIntent["referenceStrength"] as? Int ?? 50
        let refID = savedIntent["referenceId"] as? String
        savedReferencePath = refID.flatMap { assets[$0]?.doc["path"] as? String }
        let refEffect = liveEffects.first { $0.targetId == liveMasterBusID && $0.type == "reference" && $0.params["reference.referenceId"] == refID }
        savedReferencePreserveDynamics = refEffect?.params["reference.preserveDynamics"] != "false"
        if resetPresentation || activeDialog != .a34_reference { liveReferencePath = savedReferencePath }
        liveProjectPluginPolicy = (graph["plugin_project_extensions"]?.first { $0["project_id"] as? String == id }?["policy"] as? String)
            ?? (projectDoc["pluginPolicy"] as? String) ?? "inherit"
        if resetPresentation,let intent=projectDoc["intent"] as? [String:Any],let data=try? JSONSerialization.data(withJSONObject:intent),let json=String(data:data,encoding:.utf8) {
            try setIntentDraft(json:json,status:"INTENT_OK",sourceText:"",revision:project["revision"] as? Int ?? 0)
        } else if resetPresentation,let goals=projectDoc["intentGoals"] as? [String:Int] {
            liveIntentGoals.merge(goals) { _,new in new }
            liveIntentGoalsSummary=String(data:try JSONSerialization.data(withJSONObject:goals),encoding:.utf8)
        }
        // Reconcile only after every throwing hydration step has succeeded.
        restoreRoutingDraft(projectID: id)
        if resetPresentation { currentRoute = .overview(liveOverviewVariant) }
    }

    public func selectProjectTab(_ tab: StudioProjectTab) {
        pinnedArtboard = nil
        activeDialog = nil
        switch tab {
        case .overview: currentRoute = .overview(StudioRenderEnvironment.isSnapshotMode ? .a02_beat_vocal : liveOverviewVariant)
        case .mixer: currentRoute = .mixer
        case .mastering: currentRoute = .mastering
        case .results: currentRoute = .results(stale: StudioRenderEnvironment.isSnapshotMode ? false : liveRenderStale)
        }
    }

    public func selectSettingsTab(_ tab: StudioSettingsTab) {
        pinnedArtboard = nil
        activeDialog = nil
        activePluginModal = nil
        if !StudioRenderEnvironment.isSnapshotMode {
            switch tab {
            case .plugins:
                dispatchPluginUIAction("plugin.ui.list")
            case .models:
                dispatchAction("model.list")
            case .diagnostics:
                dispatchAction("runtime.check")
            default:
                break
            }
        }
        currentRoute = .settings(tab)
    }

    public func openArtboard(_ id: ArtboardID) {
        pinnedArtboard = id
        isDevSwitcherPresented = false
    }

    public var filteredPlugins: [PluginRowItem] {
        let foldedQuery = pluginSearchQuery
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
        return pluginItems.filter { item in
            let matchesQuery: Bool
            if foldedQuery.isEmpty {
                matchesQuery = true
            } else {
                let hay = "\(item.name) \(item.vendor) \(item.category) \(item.format)"
                    .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
                matchesQuery = hay.contains(foldedQuery)
            }
            let matchesFilter: Bool = switch pluginFilter {
            case .all: true
            case .ready: item.status == .ready
            case .unscanned: item.status == .unscanned
            case .limited: item.status == .partial || item.status == .manualOnly
            case .errors: item.status == .failed
            }
            return matchesQuery && matchesFilter
        }
    }

    public func clearPluginFilters() {
        pluginSearchQuery = ""
        pluginFilter = .all
    }

    public func startMockBatchScan(scope: String) {
        activePluginModal = nil
        if !StudioRenderEnvironment.isSnapshotMode { dispatchPluginUIAction("plugin.ui.batchStart", payload: ["scope": scope]); return }
        pluginBatchStatus = .running(done: 4, total: 8, currentName: "LoudMax")
        pluginItems = PluginFixtures.batchRunningRows
        selectedPluginIDs.removeAll()
        dispatchPluginUIAction("plugin.ui.batchStart", message: "Bắt đầu quét hàng loạt (\(scope))")
    }

    public func pauseMockBatchScan() {
        if !StudioRenderEnvironment.isSnapshotMode { dispatchPluginUIAction("plugin.ui.batchPause"); return }
        pluginBatchStatus = .paused(done: 4, total: 8, currentName: "LoudMax")
        pluginItems = PluginFixtures.batchPausedRows
        dispatchPluginUIAction("plugin.ui.batchPause")
    }

    public func resumeMockBatchScan() {
        if !StudioRenderEnvironment.isSnapshotMode { dispatchPluginUIAction("plugin.ui.batchResume"); return }
        pluginBatchStatus = .running(done: 4, total: 8, currentName: "LoudMax")
        pluginItems = PluginFixtures.batchRunningRows
        dispatchPluginUIAction("plugin.ui.batchResume")
    }

    public func cancelMockBatchScan() {
        if !StudioRenderEnvironment.isSnapshotMode { dispatchPluginUIAction("plugin.ui.batchCancel"); return }
        pluginBatchStatus = .idle
        pluginItems = PluginFixtures.defaultLibraryRows
        dispatchPluginUIAction("plugin.ui.batchCancel", message: "Đã dừng quét hàng loạt; kết quả hoàn tất đã được giữ lại.")
    }
}
