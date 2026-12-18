import Foundation
import Darwin

public enum WorkerSupervisorError: Error, LocalizedError {
    case messageTooLarge(Int)
    case processNotRunning
    case invalidFrame
    case timeout
    case launchTokenMismatch

    public var errorDescription: String? {
        switch self {
        case .messageTooLarge(let n): "IPC frame exceeds 1 MiB limit (\(n) bytes)"
        case .processNotRunning: "Worker process is not running"
        case .invalidFrame: "Invalid IPC length-prefixed frame"
        case .timeout: "Worker request timed out"
        case .launchTokenMismatch: "Worker failed launch token authentication"
        }
    }
}

/// Manages an isolated worker child process over length-prefixed 32-bit LE UTF-8 JSON pipes
/// (max 1 MiB control frame, zero shell interpolation, launch token auth, watchdog kill).
public actor WorkerSupervisor {
    public static let maxFrameBytes = 1_048_576

    private var process: Process?
    private var exitSignal: DispatchSemaphore?
    private var stdinHandle: FileHandle?
    private var stdoutHandle: FileHandle?
    public let launchToken: String
    private var nextSeq: Int = 1
    private var generation = UUID()
    private var exchanging = false
    private var waiters: [(id: UUID, continuation: CheckedContinuation<Void, Error>)] = []

    public init(launchToken: String = UUID().uuidString.replacingOccurrences(of: "-", with: "")) {
        self.launchToken = launchToken
    }

    deinit {
        if let proc = process, proc.isRunning {
            proc.terminate()
        }
    }

    public func launch(executableURL: URL, arguments: [String], workingDirectory: URL? = nil, onExit: (@Sendable () -> Void)? = nil) throws {
        stopAndKillGroup()
        let proc = Process()
        let exitSignal = DispatchSemaphore(value: 0)
        proc.terminationHandler = { _ in onExit?(); exitSignal.signal() }
        proc.executableURL = executableURL
        proc.arguments = arguments
        if let workingDirectory { proc.currentDirectoryURL = workingDirectory }
        var env = ProcessInfo.processInfo.environment
        env["AUDIOSTUDIO_LAUNCH_TOKEN"] = launchToken
        proc.environment = env

        let inPipe = Pipe()
        let outPipe = Pipe()
        proc.standardInput = inPipe
        proc.standardOutput = outPipe
        proc.standardError = FileHandle.nullDevice

        try proc.run()
        self.process = proc
        self.exitSignal = exitSignal
        self.stdinHandle = inPipe.fileHandleForWriting
        self.stdoutHandle = outPipe.fileHandleForReading
        self.nextSeq = 1
    }

    public var isRunning: Bool {
        process?.isRunning == true
    }

    public var processIdentifier: Int32? {
        process?.processIdentifier
    }

    private func acquireExchange() async throws {
        if !exchanging {
            exchanging = true
            return
        }
        try Task.checkCancellation()
        let waiterID = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
                if !exchanging {
                    exchanging = true
                    cont.resume()
                } else {
                    waiters.append((waiterID, cont))
                }
            }
        } onCancel: {
            Task { await self.cancelWaiter(waiterID) }
        }
    }

    private func cancelWaiter(_ id: UUID) {
        if let idx = waiters.firstIndex(where: { $0.id == id }) {
            let entry = waiters.remove(at: idx)
            entry.continuation.resume(throwing: CancellationError())
        }
    }

    private func releaseExchange() {
        while !waiters.isEmpty {
            let next = waiters.removeFirst()
            next.continuation.resume()
            return
        }
        exchanging = false
    }

    public func sendAndReceiveData(jsonData: Data, timeoutSeconds: TimeInterval = 5.0) async throws -> Data {
        let requestedGeneration = generation
        try await acquireExchange()
        defer { releaseExchange() }
        guard generation == requestedGeneration else { throw CancellationError() }
        try Task.checkCancellation()
        guard let proc = process, proc.isRunning, let inH = stdinHandle, let outH = stdoutHandle else { throw WorkerSupervisorError.processNotRunning }
        guard var msg = try JSONSerialization.jsonObject(with: jsonData) as? [String: Any], timeoutSeconds.isFinite, timeoutSeconds > 0 else { throw WorkerSupervisorError.invalidFrame }
        msg["launchToken"] = launchToken
        let sequence = nextSeq; nextSeq += 1
        msg["seq"] = sequence
        let bodyData = try JSONSerialization.data(withJSONObject: msg)
        guard bodyData.count <= Self.maxFrameBytes else { throw WorkerSupervisorError.messageTooLarge(bodyData.count) }
        let writeFD = fcntl(inH.fileDescriptor, F_DUPFD_CLOEXEC, 0)
        guard writeFD >= 0 else { throw WorkerSupervisorError.processNotRunning }
        let readFD = fcntl(outH.fileDescriptor, F_DUPFD_CLOEXEC, 0)
        guard readFD >= 0 else { close(writeFD); throw WorkerSupervisorError.processNotRunning }
        _ = fcntl(writeFD, F_SETFL, fcntl(writeFD, F_GETFL) | O_NONBLOCK)
        _ = fcntl(writeFD, F_SETNOSIGPIPE, 1)
        _ = fcntl(readFD, F_SETFL, fcntl(readFD, F_GETFL) | O_NONBLOCK)
        let identity = generation
        let exchange = Task.detached(priority: .userInitiated) {
            defer { close(writeFD); close(readFD) }
            let deadline = Date().addingTimeInterval(timeoutSeconds)
            try Self.writeAll(fd: writeFD, data: Self.encodeFrame(bodyData), deadline: deadline)
            let header = try Self.readExact(fd: readFD, count: 4, deadline: deadline)
            let length = Int(Self.decodeUInt32LE(header))
            guard length > 0, length <= Self.maxFrameBytes else { throw WorkerSupervisorError.invalidFrame }
            return try Self.readExact(fd: readFD, count: length, deadline: deadline)
        }
        do {
            let data = try await withTaskCancellationHandler(operation: { try await exchange.value }, onCancel: { Task { await self.stop(ifGeneration: identity) } })
            guard identity == generation else { throw CancellationError() }
            try Task.checkCancellation()
            guard var response = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  response["seq"] as? Int == sequence,
                  response["launchToken"] as? String == launchToken else { throw WorkerSupervisorError.invalidFrame }
            // Authentication ends here. Keep business tokens and nested fields untouched.
            response.removeValue(forKey: "launchToken")
            return try JSONSerialization.data(withJSONObject: response)
        } catch {
            if identity == generation { stopAndKillGroup() }
            throw error
        }
    }

    public func stop() async {
        let pending = stopAndDetachProcess()
        if let pending {
            await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                DispatchQueue.global(qos: .utility).async {
                    Self.terminateProcess(pending.process, exitSignal: pending.signal)
                    cont.resume()
                }
            }
        }
    }

    private func stop(ifGeneration identity: UUID) async {
        guard generation == identity else { return }
        await stop()
    }

    private func stopAndKillGroup() {
        if let pending = stopAndDetachProcess() {
            DispatchQueue.global(qos: .utility).async {
                Self.terminateProcess(pending.process, exitSignal: pending.signal)
            }
        }
    }

    private func stopAndDetachProcess() -> (process: Process, signal: DispatchSemaphore?)? {
        generation = UUID()
        try? stdinHandle?.close()
        try? stdoutHandle?.close()
        stdinHandle = nil
        stdoutHandle = nil
        guard let proc = process else {
            exitSignal = nil
            return nil
        }
        let signal = exitSignal
        process = nil
        exitSignal = nil
        return (proc, signal)
    }

    private nonisolated static func terminateProcess(_ proc: Process, exitSignal: DispatchSemaphore?) {
        let pid = proc.processIdentifier
        if proc.isRunning {
            let ownsGroup = getpgid(pid) == pid
            proc.terminate()
            usleep(50_000)
            if ownsGroup { kill(-pid, SIGKILL) }
            if proc.isRunning { kill(pid, SIGKILL) }
        }
        _ = exitSignal?.wait(timeout: .now() + .milliseconds(500))
    }

    public static func encodeFrame(_ data: Data) -> Data {
        var len = UInt32(data.count).littleEndian
        var out = Data(bytes: &len, count: 4)
        out.append(data)
        return out
    }

    public static func decodeUInt32LE(_ data: Data) -> UInt32 {
        data.withUnsafeBytes { raw in
            UInt32(littleEndian: raw.loadUnaligned(as: UInt32.self))
        }
    }

    private nonisolated static func ready(fd: Int32, events: Int16, deadline: Date) throws {
        while true {
            let remaining = deadline.timeIntervalSinceNow
            guard remaining > 0 else { throw WorkerSupervisorError.timeout }
            var descriptor = pollfd(fd: fd, events: events, revents: 0)
            let result = poll(&descriptor, 1, Int32(min(500, max(1, remaining * 1000))))
            if result < 0 && errno == EINTR { continue }
            guard result >= 0 else { throw WorkerSupervisorError.invalidFrame }
            if result == 0 { continue }
            guard descriptor.revents & events != 0 else { throw WorkerSupervisorError.processNotRunning }
            return
        }
    }

    private nonisolated static func readExact(fd: Int32, count: Int, deadline: Date) throws -> Data {
        var result = Data(); result.reserveCapacity(count)
        while result.count < count {
            try ready(fd: fd, events: Int16(POLLIN), deadline: deadline)
            var chunk = Data(count: min(65536, count - result.count))
            let readCount = chunk.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, $0.count) }
            if readCount < 0 && (errno == EINTR || errno == EAGAIN) { continue }
            guard readCount > 0 else { throw WorkerSupervisorError.processNotRunning }
            result.append(chunk.prefix(readCount))
        }
        return result
    }

    private nonisolated static func writeAll(fd: Int32, data: Data, deadline: Date) throws {
        var sent = 0
        while sent < data.count {
            try ready(fd: fd, events: Int16(POLLOUT), deadline: deadline)
            let written = data.withUnsafeBytes { Darwin.write(fd, $0.baseAddress!.advanced(by: sent), min(65536, data.count - sent)) }
            if written < 0 && (errno == EINTR || errno == EAGAIN) { continue }
            guard written > 0 else { throw WorkerSupervisorError.processNotRunning }
            sent += written
        }
    }
}
