import AVFoundation
import CoreAudio
import Foundation

public enum PlaybackStreamKind: String, Sendable {
    case original = "A"
    case processed = "B"
    case preview = "preview"
}

public struct AudioMeterSnapshot: Sendable, Equatable {
    public let peakDB: Double
    public let rmsDB: Double
    public let currentFrame: AVAudioFramePosition
    public let totalFrames: AVAudioFramePosition
    public let sampleRate: Double
    public let isPlaying: Bool
}

public struct PlaybackLoudnessRequest: Sendable {
    let id: UUID
    let pairID: UUID
    let sources: [Source]
    let lease: PluginHostLease?
    var cachedMeasurement: PlaybackLoudnessMeasurement? = nil
    var deadline: ContinuousClock.Instant? = nil
    package var isVerification: Bool { cachedMeasurement != nil }

    struct Source: Sendable {
        let url: URL
        let frames: Int64
        let rate: Int
        let channels: Int
        let identity: String
        var sha256: String? = nil

        static func identity(at url: URL) throws -> String {
            let a = try FileManager.default.attributesOfItem(atPath: url.path)
            guard let inode = a[.systemFileNumber] as? NSNumber,
                  let device = a[.systemNumber] as? NSNumber,
                  let size = a[.size] as? NSNumber, let date = a[.modificationDate] as? Date else {
                throw DatabaseError.integrityCheckFailed("playback.pairChanged")
            }
            return "\(device):\(inode):\(size):\(date.timeIntervalSince1970)"
        }

        @MainActor init(_ file: AVAudioFile) throws {
            url = file.url; frames = file.length
            rate = Int(file.processingFormat.sampleRate); channels = Int(file.processingFormat.channelCount)
            identity = try Self.identity(at: url)
        }
    }
}

public struct PlaybackLoudnessMeasurement: Sendable {
    let gainA: Double
    let gainB: Double
    let reason: String?
    var sourceHashes: [String]? = nil
    public static let unavailable = Self(gainA: 0, gainB: 0, reason: "unmeasured")
}

/// Real-time non-blocking Core Audio playback & A/B monitor service (`CORE-03`).
/// - Monitor gain / loudness-match only affects playback, never exported files.
/// - Metering throttled to ~20 Hz while playing; stopped when paused.
@MainActor
public final class AudioPlayerService {
    private let engine: AVAudioEngine
    private let playerA = AVAudioPlayerNode()
    private let playerB = AVAudioPlayerNode()
    private let mixerA = AVAudioMixerNode()
    private let mixerB = AVAudioMixerNode()

    private var fileA: AVAudioFile?
    private var fileB: AVAudioFile?
    // Only loadFiles replaces the primary pair. The preview and Solo never
    // become restore candidates for each other, even after repeated previews.
    private struct Pair {
        let original: AVAudioFile?
        let processed: AVAudioFile?
        var side: PlaybackStreamKind = .processed
        let id = UUID()
        var sources: [PlaybackLoudnessRequest.Source] = []
        var status = "pending"
        var measurement: PlaybackLoudnessMeasurement?
        var measurementID: UUID?
        var verificationDeadline: ContinuousClock.Instant?
        var legacyGainDB: Double = 0

        @MainActor init(original: AVAudioFile?, processed: AVAudioFile?, side: PlaybackStreamKind = .processed) {
            self.original = original; self.processed = processed; self.side = side
            if let original, let processed,
               let a = try? PlaybackLoudnessRequest.Source(original),
               let b = try? PlaybackLoudnessRequest.Source(processed) { sources = [a,b] }
            else { status = "unavailable" }
        }
    }
    private var primary = Pair(original: nil, processed: nil)
    private var audition: AVAudioFile?
    public private(set) var auditionTrackID: String?
    private var auditionToken = UUID()
    private var comparisonToken = UUID()
    package struct PlaybackSelection {
        let frames: ClosedRange<Int64>
        let rate: Int

        package init(frames: ClosedRange<Int64>, rate: Int) {
            self.frames = frames
            self.rate = rate
        }
    }
    private struct TransportScope {
        let token = UUID()
        var generation: UUID
        let region: UUID?
        let current: @MainActor @Sendable () -> Bool
        var selection: PlaybackSelection? = nil
    }
    private var playScope: TransportScope?
    private var pauseScope: TransportScope?
    private var seekScope: TransportScope?
    private var regionGeneration = UUID()
    private var monitorGainLinear: Float = 1.0
    public var loudnessMatchGainDB: Double { comparison.legacyGainDB }
    public private(set) var usesNativeMatching = false
    private var matchingEnabled = true
    private var currentBufferFrames: Int = 512
    private var underrunTimestamps: [Date] = []
    private var lastMeterTapTime: Date?
    private var lastMeterEmitTime: Date?
    private var currentFrameOffset: AVAudioFramePosition = 0
    private var meterTapInstalled = false
    private var selectionRange: ClosedRange<AVAudioFramePosition>?
    #if DEBUG
    package var timelineLoopForTesting: ClosedRange<Int64>? { selectionRange }
    #endif
    private var requestedSelection: PlaybackSelection?
    private var finishExistingLoop = false
    private struct Preview {
        let projectID: String
        let rate: Double
        let start: Int64
        let length: Int64
        let sourceOffset: Int64
        var pair: Pair
        var lease: PluginHostLease? = nil
    }
    private var preview: Preview?
    public private(set) var fileGeneration = UUID()
    public var previewProjectID: String? { preview?.projectID }
    private var tapGeneration = UUID()
    private var abFadeTask: Task<Void, Never>?
    nonisolated(unsafe) private var configObserver: NSObjectProtocol?

    public private(set) var outputDeviceID: String = "system-default"
    public var onDeviceChange: (@MainActor () -> Void)?
    public private(set) var isPlaying: Bool = false
    public private(set) var lastMeter: AudioMeterSnapshot = AudioMeterSnapshot(
        peakDB: -120, rmsDB: -120, currentFrame: 0, totalFrames: 0, sampleRate: 48000, isPlaying: false
    )

    public convenience init() { self.init(engine: AVAudioEngine()) }

    init(engine: AVAudioEngine) {
        self.engine = engine
        engine.attach(playerA)
        engine.attach(playerB)
        engine.attach(mixerA)
        engine.attach(mixerB)
        engine.connect(playerA, to: mixerA, format: nil)
        engine.connect(playerB, to: mixerB, format: nil)
        engine.connect(mixerA, to: engine.mainMixerNode, format: nil)
        engine.connect(mixerB, to: engine.mainMixerNode, format: nil)
        applyABGains(animated: false)
        configObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: engine,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handleDeviceLoss()
            }
        }
    }

    deinit {
        if let observer = configObserver {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    public func loadFiles(originalURL: URL?, processedURL: URL?) throws {
        let original = try originalURL.map { try AVAudioFile(forReading: $0) }
        let processed = try processedURL.map { try AVAudioFile(forReading: $0) }
        loadFiles(original: original, processed: processed)
    }

    private func loadFiles(original: AVAudioFile?, processed: AVAudioFile?) {
        if original == nil && processed == nil { requestedSelection = nil }
        primary = Pair(original: original, processed: processed,
                       side: processed == nil && original != nil ? .original : .processed)
        audition = nil
        auditionTrackID = nil
        auditionToken = UUID()
        comparisonToken = UUID()
        activate(nil)
    }

    // Solo occupies the A node, but it is not the version's verified A.
    private var comparison: Pair {
        get { preview?.pair ?? primary }
        set { if preview != nil { preview?.pair = newValue } else { primary = newValue } }
    }
    public var loudnessStatus: String { preview == nil && audition != nil ? "unavailable" : comparison.status }
    public var loudnessReason: String { preview == nil && audition != nil ? "solo" : comparison.measurement?.reason ?? "unmeasured" }

    private func prepareComparison(revalidate: Bool = false) {
        guard usesNativeMatching, preview != nil || audition == nil else { return }
        if comparison.measurement != nil, comparison.sources.contains(where: {
            (try? PlaybackLoudnessRequest.Source.identity(at: $0.url)) != $0.identity
        }) {
            comparison.measurement = nil; comparison.status = "unavailable"; comparison.measurementID = nil
        } else if revalidate && matchingEnabled && ["ready", "verificationFailed"].contains(comparison.status) {
            guard comparison.measurement?.sourceHashes?.count == 2 else {
                comparison.measurement = nil; comparison.status = "unavailable"; comparison.measurementID = nil
                return
            }
            comparison.status = "verificationPending"
            comparison.verificationDeadline = .now.advanced(by: .seconds(10))
        }
    }

    public func beginLoudnessMeasurement() -> PlaybackLoudnessRequest? {
        guard preview != nil || audition == nil else { return nil }
        prepareComparison()
        if comparison.status != "ready" { applyABGains(animated: false) }
        let verifying = comparison.status == "verificationPending"
        guard comparison.status == "pending" || (verifying && matchingEnabled) else { return nil }
        let token = UUID()
        comparison.status = verifying ? "verifying" : "measuring"
        comparison.measurementID = token
        return PlaybackLoudnessRequest(id: token, pairID: comparison.id, sources: comparison.sources, lease: preview?.lease,
            cachedMeasurement: verifying ? comparison.measurement : nil, deadline: verifying ? comparison.verificationDeadline : nil)
    }

    package func isCurrentLoudnessRequest(_ request: PlaybackLoudnessRequest) -> Bool {
        comparison.id == request.pairID && comparison.measurementID == request.id && ["measuring", "verifying"].contains(comparison.status)
    }

    public func cancelLoudnessMeasurement(_ request: PlaybackLoudnessRequest) {
        if primary.measurementID == request.id && primary.status == "measuring" { primary.status = "pending"; primary.measurementID = nil }
        if preview?.pair.measurementID == request.id && preview?.pair.status == "measuring" { preview?.pair.status = "pending"; preview?.pair.measurementID = nil }
        if primary.measurementID == request.id && primary.status == "verifying" { primary.status = "verificationFailed"; primary.measurementID = nil }
        if preview?.pair.measurementID == request.id && preview?.pair.status == "verifying" { preview?.pair.status = "verificationFailed"; preview?.pair.measurementID = nil }
    }

    public func finishLoudnessMeasurement(_ request: PlaybackLoudnessRequest, result: PlaybackLoudnessMeasurement) {
        let result = result.reason == nil && (![result.gainA,result.gainB].allSatisfy(\.isFinite)
            || result.gainA < -12 || result.gainB < -12 || result.gainA > 0 || result.gainB > 0
            || result.sourceHashes?.count != 2)
            ? .unavailable : result
        guard isCurrentLoudnessRequest(request) else { return }
        let unchanged = request.sources.allSatisfy { (try? PlaybackLoudnessRequest.Source.identity(at: $0.url)) == $0.identity }
        if !unchanged || result.reason == "changed" {
            comparison.measurement = nil; comparison.status = "unavailable"
        } else if request.isVerification && (result.reason == "verificationFailed"
                    || request.deadline.map { ContinuousClock.now >= $0 } != false) {
            comparison.status = "verificationFailed" // Keep only the pinned cache for a later explicit retry.
        } else if request.isVerification, result.reason == nil {
            let pinned = request.cachedMeasurement
            let verified = pinned?.sourceHashes == result.sourceHashes
            comparison.measurement = verified ? pinned : nil
            comparison.status = verified ? "ready" : "unavailable"
        } else {
            comparison.measurement = result
            comparison.status = result.reason == nil ? "ready" : "unavailable"
        }
        comparison.measurementID = nil
        applyABGains(animated: isPlaying)
    }

    public var matchingGains: (a: Double, b: Double) {
        guard !(preview == nil && audition != nil) else { return (0,0) }
        if usesNativeMatching {
            guard matchingEnabled, comparison.status == "ready", let m = comparison.measurement, m.reason == nil else { return (0,0) }
            return (m.gainA,m.gainB)
        }
        return (0,comparison.legacyGainDB)
    }

    public func selectMatchedAB(_ stream: PlaybackStreamKind, enabled: Bool, timeSync: Bool? = nil) {
        let enabling = !usesNativeMatching || (!matchingEnabled && enabled)
        usesNativeMatching = true; matchingEnabled = enabled
        prepareComparison(revalidate: enabling && enabled)
        selectAB(stream, timeSync: timeSync)
    }
    public var selectedStream: PlaybackStreamKind { comparison.side }
    public var hasOriginal: Bool { comparison.original != nil }
    public var hasProcessed: Bool { comparison.processed != nil }

    // Scope native requests before the first await. A delayed lookup cannot
    // put an old track/side back after a new project, version, or newer click.
    public func scopePlayback(_ request: IPCRequestEnvelope) -> IPCRequestEnvelope {
        var scoped = request
        switch request.command {
        case "playback.play":
            return scopePlay(request) { true }
        case "playback.seek":
            return scopeSeek(request) { true }
        case "playback.setAudition":
            auditionToken = UUID()
            scoped.nativePlaybackToken = auditionToken
        case "playback.selectAB":
            comparisonToken = UUID()
            scoped.nativePlaybackToken = comparisonToken
        default: break
        }
        return scoped
    }

    // Keep the controller's project/version identity native, outside the IPC payload.
    package func scopePlay(_ request: IPCRequestEnvelope, selectedRegion: Bool = false,
                           selection: PlaybackSelection? = nil,
                           current: @escaping @MainActor @Sendable () -> Bool) -> IPCRequestEnvelope {
        var scoped = request
        let scope = TransportScope(generation: fileGeneration,
                                   region: selectedRegion || selection != nil ? regionGeneration : nil,
                                   current: current, selection: selection)
        scoped.nativePlaybackToken = scope.token
        playScope = scope
        pauseScope = nil
        seekScope = nil
        return scoped
    }

    package func scopePause(_ request: IPCRequestEnvelope,
                             current: @escaping @MainActor @Sendable () -> Bool) -> IPCRequestEnvelope {
        var scoped = request
        let scope = TransportScope(generation: fileGeneration, region: nil, current: current)
        scoped.nativePlaybackToken = scope.token
        guard current() else { return scoped }
        pauseScope = scope
        playScope = nil
        // This native action needs no lookup. Apply it at click time so that
        // a subsequent Seek sees the paused player, even if IPC is reordered.
        pause()
        return scoped
    }

    package func scopeSeek(_ request: IPCRequestEnvelope,
                           current: @escaping @MainActor @Sendable () -> Bool) -> IPCRequestEnvelope {
        var scoped = request
        let scope = TransportScope(generation: fileGeneration, region: nil, current: current)
        scoped.nativePlaybackToken = scope.token
        // Invalid or already stale input must not supersede a valid command.
        if request.jsonPayload?.count == 1, let frame = request.jsonPayload?["frame"]?.integer,
           frame >= 0, current() {
            seekScope = scope
        }
        return scoped
    }

    public func isCurrentPlayback(_ request: IPCRequestEnvelope) -> Bool {
        guard let token = request.nativePlaybackToken else { return true }
        if request.command == "playback.pause" {
            guard let pause = pauseScope, pause.token == token, pause.generation == fileGeneration else { return false }
            return pause.current()
        }
        if request.command == "playback.seek" {
            guard let seek = seekScope, seek.token == token, seek.generation == fileGeneration else { return false }
            return seek.current()
        }
        if request.command == "playback.play" {
            guard let scope = playScope, scope.token == token, scope.generation == fileGeneration,
                  scope.region == nil || scope.region == regionGeneration else { return false }
            if let seek = seekScope, seek.generation == fileGeneration, seek.current() { return false }
            return scope.current()
        }
        return token == (request.command == "playback.setAudition" ? auditionToken : comparisonToken)
    }

    // Only an accepted external seek wins over a pending Play. Internal seeks
    // for looping and recovery do not change user intent.
    func seek(_ request: IPCRequestEnvelope, toFrame frame: Int64) throws -> Int64 {
        guard isCurrentPlayback(request) else { throw DatabaseError.scopeMismatch }
        let appliedFrame = totalFrames > 0 ? min(totalFrames, frame) : frame
        try seek(toFrame: appliedFrame)
        playScope = nil
        if request.nativePlaybackToken == nil { seekScope = nil }
        return appliedFrame
    }

    func pause(_ request: IPCRequestEnvelope) throws {
        guard isCurrentPlayback(request) else { throw DatabaseError.scopeMismatch }
        // Native Pause already took effect before dispatch. Never apply it twice.
        guard request.nativePlaybackToken == nil else { return }
        playScope = nil
        pauseScope = nil
        pause()
    }

    // No suspension between the last scope check, optional load and start.
    func play(_ request: IPCRequestEnvelope, fallback: URL?, fromFrame: Int64?) throws -> Bool {
        guard isCurrentPlayback(request) else { throw DatabaseError.scopeMismatch }
        let initialFile = try totalFrames == 0 ? fallback.map { try AVAudioFile(forReading: $0) } : nil
        let selection = request.nativePlaybackToken == nil ? nil : playScope?.selection
        let loop = selection.flatMap { selectionWindow($0, initialFile: initialFile) }
        let start = loop?.lowerBound ?? fromFrame
        guard selection == nil || loop != nil,
              start.map({ $0 >= 0 && $0 < (initialFile?.length ?? audibleEndFrame) }) ?? true else {
            throw DatabaseError.invalidMutation("playback.emptySelection")
        }
        if let initialFile {
            loadFiles(original: initialFile, processed: nil)
            // Only this request may accept its own initial load in the UI reply.
            if request.nativePlaybackToken != nil { playScope?.generation = fileGeneration }
        }
        if let selection {
            requestedSelection = selection
            selectionRange = nil
        }
        pauseScope = nil
        try play(fromFrame: start)
        return isPlaying
    }

    /// The worker has already decoded each track at project rate, placed its
    /// offset and applied dry routing. Both files now begin at local frame 0.
    public func loadPreview(response: IPCResponseEnvelope, projectID: String, revision: Int,
                            sampleRate: Int, startFrame: Int64, endFrame: Int64?, startPlayback: Bool = false) throws {
        guard response.ok, let pair = response.previewPair,
              pair.project == projectID, pair.revision == revision, pair.rate == sampleRate,
              response.result?["snapshotHash"] == pair.snapshotHash,
              response.result?["previewPath"] == pair.processed.path, pair.start == startFrame,
              endFrame == nil || endFrame == startFrame + pair.frames else {
            throw DatabaseError.invalidMutation("processing.invalidPreviewRegion")
        }
        let a = try AVAudioFile(forReading: pair.baseline)
        let b = try AVAudioFile(forReading: pair.processed)
        guard a.length == pair.frames, b.length == pair.frames,
              a.processingFormat.channelCount == 2, b.processingFormat.channelCount == 2,
              try CanonicalJSON.sha256Hex(fileAt: pair.baseline) == pair.baselineHash,
              try CanonicalJSON.sha256Hex(fileAt: pair.processed) == pair.processedHash else {
            throw DatabaseError.integrityCheckFailed("preview.artifactMismatch")
        }
        let previous = preview, position = playbackFrame(), loop = selectionRange, playing = isPlaying
        try installPreview(a: a, b: b, projectID: projectID, sampleRate: sampleRate,
                           startFrame: startFrame, endFrame: endFrame, originalOffsetFrames: startFrame)
        preview?.lease = pair.lease
        if preview?.pair.sources.count == 2 {
            preview?.pair.sources[0].sha256 = pair.baselineHash
            preview?.pair.sources[1].sha256 = pair.processedHash
        }
        if startPlayback {
            do { try play() }
            catch {
                // A failed engine start must not pop a prior working preview.
                activate(previous)
                selectionRange = loop
                try? seek(toFrame: position)
                if playing { try? play() }
                throw error
            }
        }
    }

    /// Only for equivalent, same-rate, unprocessed single-source playback.
    /// The app always requests the worker-built pair above.
    public func loadPreview(originalURL: URL, processedURL: URL, projectID: String, sampleRate: Int,
                            startFrame: Int64, endFrame: Int64?, originalOffsetFrames: Int64) throws {
        let a = try AVAudioFile(forReading: originalURL)
        let b = try AVAudioFile(forReading: processedURL)
        try installPreview(a: a, b: b, projectID: projectID, sampleRate: sampleRate,
                           startFrame: startFrame, endFrame: endFrame, originalOffsetFrames: originalOffsetFrames)
    }

    private func installPreview(a: AVAudioFile, b: AVAudioFile, projectID: String,
                                sampleRate: Int, startFrame: Int64, endFrame: Int64?, originalOffsetFrames: Int64) throws {
        guard a.processingFormat.sampleRate == Double(sampleRate), !projectID.isEmpty, startFrame >= 0, sampleRate > 0, b.length > 0,
              b.processingFormat.sampleRate == Double(sampleRate),
              startFrame <= Int64.max - b.length,
              endFrame == nil || endFrame == startFrame + b.length else {
            throw DatabaseError.invalidMutation("processing.invalidPreviewRegion")
        }
        activate(Preview(projectID: projectID, rate: Double(sampleRate), start: startFrame,
                         length: b.length, sourceOffset: originalOffsetFrames,
                         pair: Pair(original: a, processed: b)))
    }

    @discardableResult
    public func exitPreview() -> PlaybackStreamKind? {
        guard preview != nil else { return nil }
        activate(nil)
        return selectedStream
    }

    private func activate(_ next: Preview?) {
        stop()
        fileGeneration = UUID()
        let changingPreview = next != nil || preview != nil
        if changingPreview || (primary.original == nil && primary.processed == nil) { selectionRange = nil }
        if changingPreview { comparisonToken = UUID() }
        preview = next
        let solo = next == nil ? audition : nil
        let original = solo ?? comparison.original
        let processed = solo == nil ? comparison.processed : nil
        // Use the active timeline rate on entry AND return. A device-rate
        // round trip on just one side of a transition shifts the same PCM.
        if let rate = next?.rate ?? (original ?? processed)?.processingFormat.sampleRate,
           mixerA.outputFormat(forBus: 0).sampleRate != rate || mixerB.outputFormat(forBus: 0).sampleRate != rate {
            let bus = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2)
            engine.connect(mixerA, to: engine.mainMixerNode, format: bus)
            engine.connect(mixerB, to: engine.mainMixerNode, format: bus)
        }
        fileA = original
        fileB = processed
        if let original { engine.connect(playerA, to: mixerA, format: original.processingFormat) }
        if let processed { engine.connect(playerB, to: mixerB, format: processed.processingFormat) }
        prepareComparison(revalidate: true)
        applyABGains()
        updateMeter(peakDB: -120, rmsDB: -120)
    }

    /// Monitor a source separately, keeping the previous A/B files for Normal.
    /// This changes no render parameters or source bytes.
    public func setAuditionSource(_ url: URL?, trackID: String? = nil) throws {
        guard url != nil || audition != nil else { return }
        let source = try url.map { try AVAudioFile(forReading: $0) }
        let seconds = Double(playbackFrame()) / max(1, lastMeter.sampleRate)
        let playing = isPlaying
        audition = source
        auditionTrackID = source == nil ? nil : trackID
        // Changing a hidden layer must not stop, seek or restart the preview.
        guard preview == nil else { return }
        activate(nil)
        let position = min(Double(totalFrames), max(0, seconds * lastMeter.sampleRate)).rounded(.down)
        try seek(toFrame: Int64(exactly: position) ?? totalFrames)
        if playing { try play() }
    }

    public func play(fromFrame: AVAudioFramePosition? = nil) throws {
        try startPlayback(fromFrame: fromFrame, revalidate: true)
    }

    private func startPlayback(fromFrame: AVAudioFramePosition? = nil, revalidate: Bool) throws {
        guard fileA != nil || fileB != nil else { return }
        prepareComparison(revalidate: revalidate && !isPlaying)
        applyABGains(animated: isPlaying)
        if isPlaying && fromFrame == nil { return }
        let end = totalFrames
        let start = fromFrame ?? (currentFrameOffset < end ? currentFrameOffset : 0)
        guard start >= 0 && start < end else {
            if fromFrame != nil { throw DatabaseError.invalidMutation("playback.emptySelection") }
            return
        }
        if fromFrame != nil { playerA.stop(); playerB.stop() }
        finishExistingLoop = false
        currentFrameOffset = start
        if !engine.isRunning { try engine.start() }
        schedulePlayers(startFrame: currentFrameOffset)
        installMeterTapIfNeeded()
        if preview != nil && !engine.isInManualRenderingMode {
            // Both sides share one start time, independent of device buffer size.
            let when = AVAudioTime(hostTime: mach_absolute_time() + AVAudioTime.hostTime(forSeconds: 0.02))
            playerA.play(at: when)
            playerB.play(at: when)
        } else {
            if fileA != nil { playerA.play() }
            if fileB != nil { playerB.play() }
        }
        isPlaying = true
        updateMeter(peakDB: lastMeter.peakDB, rmsDB: lastMeter.rmsDB)
    }

    public func pause() {
        currentFrameOffset = playbackFrame()
        // Stop clears scheduled segments; resume schedules only the remaining audio.
        playerA.stop(); playerB.stop()
        applyABGains()
        isPlaying = false
        removeMeterTap()
        updateMeter(peakDB: -120, rmsDB: -120)
    }

    public func stop() {
        abFadeTask?.cancel()
        abFadeTask = nil
        playerA.stop(); playerB.stop()
        isPlaying = false
        currentFrameOffset = 0
        removeMeterTap()
        if engine.isRunning { engine.stop() }
        updateMeter(peakDB: -120, rmsDB: -120)
    }

    public func seek(toFrame frame: AVAudioFramePosition) throws {
        let wasPlaying = isPlaying
        finishExistingLoop = false
        playerA.stop(); playerB.stop()
        isPlaying = false
        currentFrameOffset = min(totalFrames, max(0, frame))
        if totalFrames > 0 && currentFrameOffset == totalFrames {
            removeMeterTap()
            updateMeter(peakDB: -120, rmsDB: -120)
        } else if wasPlaying { try startPlayback(revalidate: false) }
        else { updateMeter(peakDB: -120, rmsDB: -120) }
    }

    private var audibleFile: AVAudioFile? { audibleStream == .original ? fileA : fileB }

    private var audibleEndFrame: Int64 {
        if let preview { return preview.length }
        guard let file = audibleFile, file.length > 0 else { return 0 }
        // The scheduler rounds to source frames; the half-frame tie is already EOF.
        let limit = (Double(file.length) - 0.5) * timelineRate / file.processingFormat.sampleRate
        return Int64(limit.rounded(.up))
    }

    package func canPlaySelection(_ selection: PlaybackSelection) -> Bool {
        totalFrames == 0 || selectionWindow(selection) != nil
    }

    // Project coordinates are converted once, then intersected with the source.
    // The upper bound is the first frame outside the selection.
    private func selectionWindow(_ selection: PlaybackSelection, initialFile: AVAudioFile? = nil,
                                 forScheduling: Bool = false) -> ClosedRange<Int64>? {
        let rate = initialFile?.processingFormat.sampleRate ?? timelineRate
        let scale = rate / Double(selection.rate)
        guard selection.rate > 0,
              let first = Int64(exactly: (Double(selection.frames.lowerBound) * scale).rounded()), first >= 0,
              let last = Int64(exactly: (Double(selection.frames.upperBound) * scale).rounded()) else { return nil }
        let origin = preview?.start ?? 0
        let start = max(first, origin)
        let end = min(last, origin + (initialFile?.length ?? (forScheduling ? totalFrames : audibleEndFrame)))
        guard start < end else { return nil }
        if !forScheduling, preview == nil, initialFile == nil, let file = audibleFile {
            let sourceScale = file.processingFormat.sampleRate / rate
            guard (Double(end) * sourceScale).rounded() > (Double(start) * sourceScale).rounded() else { return nil }
        }
        return (start - origin)...(end - origin)
    }

    // Schedule both sides from the requested bounds. Each node already clips
    // its segment to its own file, so a sync-on A/B change need not seek.
    private var scheduledSelection: ClosedRange<Int64>? {
        guard let requestedSelection else { return selectionRange }
        return selectionWindow(requestedSelection, forScheduling: true)
    }

    private var activeLoop: ClosedRange<Int64>? {
        guard let requestedSelection, !finishExistingLoop else { return scheduledSelection }
        return selectionWindow(requestedSelection) ?? scheduledSelection
    }

    /// The timeline sends absolute project frames, whereas playback.seek
    /// and the player's meter use the current (possibly local) clock.
    @discardableResult
    public func setSelectionLoop(_ range: ClosedRange<AVAudioFramePosition>?) -> Int64? {
        let old = selectionRange
        let replacedRequest = requestedSelection != nil
        requestedSelection = nil
        finishExistingLoop = false
        if let preview, let range {
            let first = max(range.lowerBound, preview.start)
            let end = min(range.upperBound, preview.start + preview.length)
            selectionRange = end > first ? (first - preview.start)...(end - preview.start) : nil
        } else {
            selectionRange = range
        }
        // Comparing only the final bounds would miss a change away and back.
        if replacedRequest || old != selectionRange { regionGeneration = UUID() }
        return selectionRange?.lowerBound
    }

    public var timeSyncEnabled: Bool = true

    public func selectAB(_ stream: PlaybackStreamKind, loudnessMatchDB: Double? = nil, timeSync: Bool? = nil) {
        let oldSide = audibleStream
        if preview != nil {
            preview?.pair.side = stream
        } else if (stream == .original && hasOriginal) || (stream == .processed && hasProcessed) {
            primary.side = stream
        }
        if let loudnessMatchDB, loudnessMatchDB.isFinite {
            usesNativeMatching = false
            comparison.legacyGainDB = loudnessMatchDB
        }
        if let timeSync { timeSyncEnabled = timeSync }
        guard preview != nil || audition == nil else { return }
        prepareComparison()
        if !timeSyncEnabled && isPlaying && preview == nil && (!usesNativeMatching || oldSide != audibleStream) {
            try? seek(toFrame: 0)
        } else if isPlaying, oldSide != audibleStream, let requestedSelection {
            // A sync-on switch already beyond the shorter side's end keeps
            // the old shared timeline boundary for this pass, not a new seek.
            let window = selectionWindow(requestedSelection)
            finishExistingLoop = window.map { playbackFrame() >= $0.upperBound } ?? false
        }
        applyABGains(animated: isPlaying)
    }

    public func setOutputDevice(_ deviceID: String) throws {
        let trimmed = deviceID.trimmingCharacters(in: .whitespacesAndNewlines)
        let selection = trimmed.isEmpty ? "system-default" : trimmed
        var target: AudioDeviceID = 0
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        if selection == "system-default" {
            var size = UInt32(MemoryLayout<AudioDeviceID>.size)
            guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &target) == noErr else {
                throw DatabaseError.invalidMutation("playback.deviceUnavailable")
            }
        } else if let numeric = AudioDeviceID(selection) {
            target = numeric
        } else {
            address.mSelector = kAudioHardwarePropertyTranslateUIDToDevice
            var uid = selection as CFString
            let status = withUnsafeMutablePointer(to: &uid) { uidPointer in
                withUnsafeMutablePointer(to: &target) { devicePointer in
                    var translation = AudioValueTranslation(mInputData: uidPointer, mInputDataSize: UInt32(MemoryLayout<CFString>.size), mOutputData: devicePointer, mOutputDataSize: UInt32(MemoryLayout<AudioDeviceID>.size))
                    var size = UInt32(MemoryLayout<AudioValueTranslation>.size)
                    return AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &translation)
                }
            }
            guard status == noErr else { throw DatabaseError.invalidMutation("playback.deviceUnavailable") }
        }
        address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreams, mScope: kAudioDevicePropertyScopeOutput, mElement: kAudioObjectPropertyElementMain)
        var streamBytes: UInt32 = 0
        guard target != 0, AudioObjectGetPropertyDataSize(target, &address, 0, nil, &streamBytes) == noErr, streamBytes > 0 else {
            throw DatabaseError.invalidMutation("playback.deviceUnavailable")
        }
        let unit = engine.outputNode.auAudioUnit
        let previous = unit.deviceID
        if previous != target {
            pause()
            if engine.isRunning { engine.stop() }
            do { try unit.setDeviceID(target) }
            catch {
                try? unit.setDeviceID(previous)
                throw DatabaseError.invalidMutation("playback.deviceUnavailable")
            }
        }
        outputDeviceID = selection
    }

    public func setMonitorGain(linear: Float) {
        monitorGainLinear = min(max(linear, 0), 2.0)
        engine.mainMixerNode.outputVolume = monitorGainLinear
    }

    /// Adaptive buffer growth (512 -> 1024 -> 2048) on underruns >= 2 within a 10s sliding window (`01_EXECUTION_RULES` §7).
    public func reportUnderrun(at now: Date = Date()) -> Int {
        underrunTimestamps = underrunTimestamps.filter { now.timeIntervalSince($0) <= 10.0 }
        underrunTimestamps.append(now)
        if underrunTimestamps.count >= 2 {
            if currentBufferFrames == 512 { currentBufferFrames = 1024 }
            else if currentBufferFrames == 1024 { currentBufferFrames = 2048 }
            underrunTimestamps.removeAll()
            // Request matching hardware IO buffer frame size on the active CoreAudio output device when supported.
            let devID = engine.outputNode.auAudioUnit.deviceID
            if devID != 0 {
                var requested = UInt32(currentBufferFrames)
                var prop = AudioObjectPropertyAddress(
                    mSelector: kAudioDevicePropertyBufferFrameSize,
                    mScope: kAudioObjectPropertyScopeGlobal,
                    mElement: kAudioObjectPropertyElementMain
                )
                _ = AudioObjectSetPropertyData(devID, &prop, 0, nil, UInt32(MemoryLayout<UInt32>.size), &requested)
            }
            if meterTapInstalled {
                removeMeterTap()
                installMeterTapIfNeeded()
            }
        }
        return currentBufferFrames
    }

    public func handleDeviceLoss() {
        pause()
        onDeviceChange?()
    }

    private func applyABGains(animated: Bool = false) {
        abFadeTask?.cancel()
        abFadeTask = nil
        let gains = matchingGains
        let scaleA = min(max(Float(pow(10.0, gains.a / 20.0)), 0.05), 2.0)
        let scaleB = min(max(Float(pow(10.0, gains.b / 20.0)), 0.05), 2.0)
        let targetA: Float = audibleStream == .original ? scaleA : 0.0
        let targetB: Float = audibleStream == .original ? 0.0 : scaleB
        guard animated else {
            mixerA.outputVolume = targetA
            mixerB.outputVolume = targetB
            return
        }
        let startA = mixerA.outputVolume
        let startB = mixerB.outputVolume
        // 20ms equal-power crossfade (10 steps x 2ms) prevents clicks during live A/B switching.
        abFadeTask = Task { @MainActor [weak self] in
            let steps = 10
            for step in 1...steps {
                if Task.isCancelled { return }
                let t = Float(step) / Float(steps)
                let fadeIn = sin(t * .pi * 0.5)
                let fadeOut = cos(t * .pi * 0.5)
                guard let self else { return }
                self.mixerA.outputVolume = targetA > startA ? startA + (targetA - startA) * fadeIn : targetA + (startA - targetA) * fadeOut
                self.mixerB.outputVolume = targetB > startB ? startB + (targetB - startB) * fadeIn : targetB + (startB - targetB) * fadeOut
                try? await Task.sleep(nanoseconds: 2_000_000)
            }
            if !Task.isCancelled, let self {
                self.mixerA.outputVolume = targetA
                self.mixerB.outputVolume = targetB
            }
        }
    }

    private var audibleStream: PlaybackStreamKind {
        if preview == nil && audition != nil { return .original }
        return selectedStream
    }

    private var timelineRate: Double { preview?.rate ?? (fileA ?? fileB)?.processingFormat.sampleRate ?? 48000 }
    private var totalFrames: AVAudioFramePosition {
        if let preview { return preview.length }
        return [fileA, fileB].compactMap { $0 }.map {
            AVAudioFramePosition((Double($0.length) * timelineRate / $0.processingFormat.sampleRate).rounded())
        }.max() ?? 0
    }

    /// Returns the exact segment scheduled by the player, or silence when
    /// the selected preview contains no part of this file. All bounds are half-open.
    func previewSegment(_ side: PlaybackStreamKind, at localFrame: Int64) -> (start: Int64, count: UInt32, delay: Int64)? {
        guard let preview, localFrame >= 0, localFrame < preview.length,
              let file = side == .original ? fileA : fileB else { return nil }
        let end = min(preview.length, scheduledSelection?.upperBound ?? preview.length)
        guard localFrame < end else { return nil }
        let origin = side == .original ? Double(preview.start) - Double(preview.sourceOffset) : 0
        let scale = file.processingFormat.sampleRate / preview.rate
        let first = ((origin + Double(localFrame)) * scale).rounded()
        let last = ((origin + Double(end)) * scale).rounded()
        guard let source = Int64(exactly: max(0, first)),
              let stop = Int64(exactly: min(Double(file.length), last)), stop > source,
              let count = UInt32(exactly: stop - source),
              let delay = Int64(exactly: max(0, -first)) else { return nil }
        return (source, count, delay)
    }

    private func schedulePlayers(startFrame: AVAudioFramePosition) {
        if preview != nil {
            for (side, file, player) in [(PlaybackStreamKind.original, fileA, playerA), (.processed, fileB, playerB)] {
                guard let file, let segment = previewSegment(side, at: startFrame) else { continue }
                let when = AVAudioTime(sampleTime: segment.delay, atRate: file.processingFormat.sampleRate)
                player.scheduleSegment(file, startingFrame: segment.start, frameCount: segment.count, at: when)
            }
            return
        }
        let range = scheduledSelection
        for (file, player) in [(fileA, playerA), (fileB, playerB)] {
            guard let file else { continue }
            let scale = file.processingFormat.sampleRate / timelineRate
            let frame = AVAudioFramePosition((Double(startFrame) * scale).rounded())
            guard frame < file.length else { continue }
            var endFrame = file.length
            if let range, range.upperBound > range.lowerBound {
                let scaledEnd = AVAudioFramePosition((Double(range.upperBound) * scale).rounded())
                if scaledEnd > frame {
                    endFrame = min(file.length, scaledEnd)
                }
            }
            let count = max(1, endFrame - frame)
            player.scheduleSegment(file, startingFrame: frame, frameCount: AVAudioFrameCount(count), at: nil)
        }
    }

    private func removeMeterTap() {
        tapGeneration = UUID()
        lastMeterTapTime = nil
        lastMeterEmitTime = nil
        if meterTapInstalled { engine.mainMixerNode.removeTap(onBus: 0); meterTapInstalled = false }
    }

    private func playbackFrame() -> AVAudioFramePosition {
        let player = preview == nil && fileA != nil ? playerA : playerB
        guard isPlaying, let nodeTime = player.lastRenderTime,
              nodeTime.isSampleTimeValid || nodeTime.isHostTimeValid,
              let time = player.playerTime(forNodeTime: nodeTime), time.isSampleTimeValid,
              time.sampleRate > 0 else { return currentFrameOffset }
        let elapsed = AVAudioFramePosition((Double(time.sampleTime) * timelineRate / time.sampleRate).rounded())
        return min(totalFrames, max(0, currentFrameOffset + elapsed))
    }

    // AVFoundation calls this on its realtime messenger queue. Read the borrowed
    // PCM here; only the timestamp and computed levels leave the callback.
    nonisolated static func meterTap(_ publish: @escaping @Sendable (Date, Double, Double) -> Void)
        -> @Sendable (AVAudioPCMBuffer, AVAudioTime) -> Void {
        timedMeterTap { now, peak, rms, _ in publish(now, peak, rms) }
    }

    nonisolated static func timedMeterTap(_ publish: @escaping @Sendable (Date, Double, Double, Double) -> Void)
        -> @Sendable (AVAudioPCMBuffer, AVAudioTime) -> Void {
        { @Sendable buffer, _ in
            guard let channelData = buffer.floatChannelData else { return }
            let frames = Int(buffer.frameLength)
            guard frames > 0 else { return }
            let now = Date(timeIntervalSinceReferenceDate: ProcessInfo.processInfo.systemUptime)
            var peak: Float = 0
            var sumSq: Double = 0
            let channels = Int(buffer.format.channelCount)
            for c in 0..<channels {
                let ptr = channelData[c]
                for i in 0..<frames {
                    let s = abs(ptr[i])
                    if s > peak { peak = s }
                    sumSq += Double(s * s)
                }
            }
            let rms = sqrt(sumSq / Double(frames * max(1, channels)))
            let peakDB = 20.0 * log10(max(Double(peak), 1e-6))
            let rmsDB = 20.0 * log10(max(rms, 1e-6))
            publish(now, peakDB, rmsDB, Double(frames) / max(8000, buffer.format.sampleRate))
        }
    }

    private func installMeterTapIfNeeded() {
        guard !meterTapInstalled else { return }
        let format = engine.mainMixerNode.outputFormat(forBus: 0)
        let bufferFrames = AVAudioFrameCount(max(256, currentBufferFrames))
        lastMeterTapTime = nil
        lastMeterEmitTime = nil
        meterTapInstalled = true
        let generation = tapGeneration
        let tap = Self.timedMeterTap { @Sendable [weak self] now, peakDB, rmsDB, actualInterval in
            Task { @MainActor [weak self] in
                guard let self, self.isPlaying, self.tapGeneration == generation else { return }
                if !self.engine.isInManualRenderingMode, let prev = self.lastMeterTapTime, now.timeIntervalSince(prev) > max(0.01, actualInterval) * 3.0 {
                    _ = self.reportUnderrun(at: Date())
                    // Adaptive buffer changes can replace this tap synchronously.
                    guard self.tapGeneration == generation else { return }
                }
                self.lastMeterTapTime = now
                if let lastEmit = self.lastMeterEmitTime, now.timeIntervalSince(lastEmit) < 0.05 {
                    return
                }
                self.lastMeterEmitTime = now
                self.updateMeter(peakDB: peakDB, rmsDB: rmsDB)
            }
        }
        engine.mainMixerNode.installTap(onBus: 0, bufferSize: bufferFrames, format: format, block: tap)
    }

    private func updateMeter(peakDB: Double, rmsDB: Double) {
        var liveFrame = playbackFrame()
        if isPlaying, let range = activeLoop, range.upperBound > range.lowerBound, liveFrame >= range.upperBound {
            do { try seek(toFrame: range.lowerBound); liveFrame = currentFrameOffset }
            catch { pause(); return }
        } else if isPlaying && liveFrame >= totalFrames {
            pause()
            return
        }
        lastMeter = AudioMeterSnapshot(
            peakDB: peakDB,
            rmsDB: rmsDB,
            currentFrame: liveFrame,
            totalFrames: totalFrames,
            sampleRate: timelineRate,
            isPlaying: isPlaying
        )
    }
}
