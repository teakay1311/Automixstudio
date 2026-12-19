import Foundation
import Darwin
import StudioFixtures

public struct PluginvalResult: Codable, Sendable, Equatable {
    public let passed: Bool
    public let exitCode: Int32
    public let strictnessLevel: Int
    public let outputSummary: String
    public let binaryPath: String
}

/// Bounded diagnostic tail; the reader never waits for the process to exit.
private final class PluginvalLogTail: @unchecked Sendable {
    private let lock = NSLock()
    private var bytes = Data()
    private var stopAt: TimeInterval?

    func append(_ data: Data) {
        lock.withLock {
            bytes.append(data)
            if bytes.count > 32_768 { bytes.removeFirst(bytes.count - 32_768) }
        }
    }

    func closeSoon() {
        lock.withLock { stopAt = ProcessInfo.processInfo.systemUptime + 0.5 }
    }

    var expired: Bool {
        lock.withLock { stopAt.map { ProcessInfo.processInfo.systemUptime >= $0 } ?? false }
    }

    var summary: String {
        lock.withLock { String(String(decoding: bytes, as: UTF8.self).suffix(1200)) }
    }
}

private final class PluginvalCancellation: @unchecked Sendable {
    private let lock=NSLock()
    private var value=false
    func cancel() { lock.withLock { value=true } }
    var cancelled:Bool { lock.withLock { value } }
}

/// Runs the pinned validator CLI without blocking its stdout/stderr pipes.
public actor PluginvalAdapter {
    private let repoRoot: URL

    public init(repoRoot: URL = RegistryLoader.locateRepoRoot()) {
        self.repoRoot = repoRoot
    }

    public func locateBinary() -> URL? {
        let packaged = Bundle.main.resourceURL.map { root in
            ["pluginval", "pluginval.app/Contents/MacOS/pluginval",
             "Runtime/pluginval", "Runtime/pluginval.app/Contents/MacOS/pluginval"].map { root.appendingPathComponent($0) }
        } ?? []
        let candidates = packaged + [
            repoRoot.appendingPathComponent("NativeWorkers/build_pluginval/pluginval_build/pluginval_artefacts/Release/pluginval.app/Contents/MacOS/pluginval"),
            repoRoot.appendingPathComponent("NativeWorkers/build_pluginval/pluginval_build/pluginval_artefacts/Debug/pluginval.app/Contents/MacOS/pluginval"),
            repoRoot.appendingPathComponent("NativeWorkers/build_pluginval/pluginval_build/pluginval_artefacts/pluginval.app/Contents/MacOS/pluginval"),
            repoRoot.appendingPathComponent("NativeWorkers/build_pluginval/pluginval_build/pluginval"),
            repoRoot.appendingPathComponent("NativeWorkers/build/pluginval_build/pluginval_artefacts/Release/pluginval.app/Contents/MacOS/pluginval"),
            repoRoot.appendingPathComponent("NativeWorkers/build/pluginval_build/pluginval_artefacts/Debug/pluginval.app/Contents/MacOS/pluginval"),
            repoRoot.appendingPathComponent("NativeWorkers/build/pluginval_build/pluginval_artefacts/pluginval.app/Contents/MacOS/pluginval"),
            repoRoot.appendingPathComponent("NativeWorkers/build/pluginval_build/pluginval"),
        ]
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    public func validate(pluginPath: String, strictnessLevel: Int = 5, timeoutSeconds: TimeInterval = 45.0) async -> PluginvalResult {
        guard let binURL = locateBinary() else {
            return PluginvalResult(passed: false, exitCode: -1, strictnessLevel: strictnessLevel, outputSummary: "pluginval binary not found", binaryPath: "")
        }
        let cancellation=PluginvalCancellation()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                DispatchQueue.global(qos:.utility).async {
                    continuation.resume(returning:Self.runValidation(binURL:binURL,pluginPath:pluginPath,strictnessLevel:strictnessLevel,timeoutSeconds:timeoutSeconds,cancellation:cancellation))
                }
            }
        } onCancel: { cancellation.cancel() }
    }

    private nonisolated static func runValidation(binURL:URL,pluginPath:String,strictnessLevel:Int,timeoutSeconds:TimeInterval,cancellation:PluginvalCancellation) -> PluginvalResult {
        func checkCancellation() throws { if cancellation.cancelled { throw CancellationError() } }
        func result(_ passed: Bool, _ code: Int32, _ text: String) -> PluginvalResult {
            PluginvalResult(passed: passed, exitCode: code, strictnessLevel: strictnessLevel, outputSummary: text, binaryPath: binURL.path)
        }
        guard (1...10).contains(strictnessLevel), timeoutSeconds.isFinite, timeoutSeconds > 0,
              timeoutSeconds < Double(Int.max) / 1000, pluginPath.hasPrefix("/"), !pluginPath.contains("\0") else {
            return result(false, -3, "Invalid validator arguments")
        }

        let proc = Process(), pipe = Pipe(), exited = DispatchSemaphore(value: 0)
        proc.executableURL = binURL
        proc.arguments = ["validate", "--strictness-level", String(strictnessLevel),
                          "--skip-gui-tests", "--timeout-ms", String(Int(timeoutSeconds * 1000)), pluginPath]
        proc.standardOutput = pipe
        proc.standardError = pipe
        proc.terminationHandler = { _ in exited.signal() }
        let log = PluginvalLogTail(), readerDone = DispatchSemaphore(value: 0)
        var launched = false, readerStarted = false, readerFinished = false
        func awaitProcessExit() {
            _ = exited.wait(timeout: .now() + .milliseconds(500))
        }
        func finishReading() {
            guard readerStarted, !readerFinished else { return }
            readerFinished = true
            log.closeSoon()
            _ = readerDone.wait(timeout: .now() + 1)
        }
        defer {
            if launched, proc.isRunning {
                let pid = proc.processIdentifier
                if getpgid(pid) == pid {
                    if kill(-pid, SIGKILL) != 0 { kill(pid, SIGKILL) }
                } else {
                    kill(pid, SIGKILL)
                }
                awaitProcessExit()
            }
            try? pipe.fileHandleForWriting.close()
            finishReading()
            try? pipe.fileHandleForReading.close()
        }

        do {
            try checkCancellation()
            try proc.run()
            launched = true
            try? pipe.fileHandleForWriting.close()
            let fd = dup(pipe.fileHandleForReading.fileDescriptor)
            guard fd >= 0 else { return result(false, -3, "Unable to read validator output") }
            _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
            _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
            readerStarted = true
            DispatchQueue.global(qos: .utility).async {
                defer { close(fd); readerDone.signal() }
                var buffer = [UInt8](repeating: 0, count: 8192)
                while !log.expired {
                    var descriptor = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
                    let ready = poll(&descriptor, 1, 100)
                    if ready < 0 {
                        if errno == EINTR { continue }
                        break
                    }
                    if ready == 0 { continue }
                    let count = buffer.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, $0.count) }
                    if count > 0 { log.append(Data(buffer.prefix(count))) }
                    else if count == 0 { break }
                    else if errno != EAGAIN && errno != EINTR { break }
                }
            }
            let deadline = ProcessInfo.processInfo.systemUptime + timeoutSeconds
            while proc.isRunning && ProcessInfo.processInfo.systemUptime < deadline {
                try checkCancellation()
                Thread.sleep(forTimeInterval:0.025)
            }
            try checkCancellation()
            if proc.isRunning { return result(false, -2, "pluginval timed out after \(timeoutSeconds)s") }
            finishReading()
            return result(proc.terminationStatus == 0, proc.terminationStatus, log.summary)
        } catch {
            return result(false, -3, error is CancellationError ? "pluginval cancelled" : error.localizedDescription)
        }
    }
}
