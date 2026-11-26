import Darwin
import Foundation

/// Unique identifier for a single process launch so a late exit from an earlier run
/// cannot overwrite a newer run's state.
public struct ProcessRunID: Hashable, Sendable, CustomStringConvertible {
    public let rawValue: UUID

    public init(_ rawValue: UUID = UUID()) {
        self.rawValue = rawValue
    }

    public var description: String { rawValue.uuidString }
}

/// Output stream produced by a child process.
public enum ProcessStream: Equatable, Sendable {
    case stdout
    case stderr
}

/// Final outcome of a launched process.
public enum ProcessOutcome: Equatable, Sendable {
    case exited(Int32)
    case signaled(Int32)
    case cancelled
    case failedToLaunch(String)
    case exitStatusUnavailable(String)

    public var isSuccess: Bool { self == .exited(0) }
    public var isCancelled: Bool { self == .cancelled }

    public var exitCode: Int32? {
        if case .exited(let code) = self { return code }
        return nil
    }
}

/// Lifecycle state of a process run, exposed so smart-entry badges can reflect it.
public enum ProcessRunState: Equatable, Sendable {
    case running
    case finished(ProcessOutcome)

    public var isRunning: Bool { self == .running }

    public var outcome: ProcessOutcome? {
        if case .finished(let outcome) = self { return outcome }
        return nil
    }
}

/// Parameters for launching an external executable directly without a shell string.
public struct ProcessRequest: Equatable, Sendable {
    public var executable: String
    public var arguments: [String]
    public var workingDirectory: URL?
    /// Base environment. When `nil`, inherits `ProcessInfo.processInfo.environment`.
    public var environment: [String: String]?
    /// Per-run environment additions applied on top of `environment`.
    public var environmentAdditions: [String: String]
    /// Bytes written to stdin before closing it. When `nil`, stdin is connected to `/dev/null`.
    public var stdin: Data?
    /// Keeps stdin open after `stdin` is written so the caller can send more with
    /// `ProcessRun.writeStdin(_:)` (an agent's control protocol) and close it with `closeStdin()`.
    public var keepsStdinOpen: Bool
    /// Grace period between `SIGTERM` and `SIGKILL` during process-group cancellation.
    public var terminationGracePeriod: TimeInterval

    public init(
        executable: String,
        arguments: [String] = [],
        workingDirectory: URL? = nil,
        environment: [String: String]? = nil,
        environmentAdditions: [String: String] = [:],
        stdin: Data? = nil,
        keepsStdinOpen: Bool = false,
        terminationGracePeriod: TimeInterval = 2.0
    ) {
        self.keepsStdinOpen = keepsStdinOpen
        self.executable = executable
        self.arguments = arguments
        self.workingDirectory = workingDirectory
        self.environment = environment
        self.environmentAdditions = environmentAdditions
        self.stdin = stdin
        self.terminationGracePeriod = terminationGracePeriod
    }

    public func mergedEnvironment() -> [String: String] {
        var result = environment ?? ProcessInfo.processInfo.environment
        for (key, value) in environmentAdditions {
            result[key] = value
        }
        return result
    }
}

/// Incremental event delivered on the main actor for a streaming process run.
public struct ProcessEvent: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case line(ProcessStream, String)
        case finished(ProcessOutcome)
    }

    public let runID: ProcessRunID
    public let kind: Kind

    public init(runID: ProcessRunID, kind: Kind) {
        self.runID = runID
        self.kind = kind
    }
}

/// Buffered result of running a process to completion.
public struct ProcessOutput: Equatable, Sendable {
    public let runID: ProcessRunID
    public let stdout: Data
    public let stderr: Data
    public let outcome: ProcessOutcome

    public init(runID: ProcessRunID, stdout: Data, stderr: Data, outcome: ProcessOutcome) {
        self.runID = runID
        self.stdout = stdout
        self.stderr = stderr
        self.outcome = outcome
    }

    public var stdoutText: String { String(decoding: stdout, as: UTF8.self) }
    public var stderrText: String { String(decoding: stderr, as: UTF8.self) }

    public var stdoutLines: [String] { Self.splitLines(stdout) }
    public var stderrLines: [String] { Self.splitLines(stderr) }

    private static func splitLines(_ data: Data) -> [String] {
        var decoder = LineStreamDecoder()
        var lines = decoder.append(data)
        if let tail = decoder.finish() {
            lines.append(tail)
        }
        return lines
    }
}

/// Incrementally splits raw byte chunks into UTF-8 lines, preserving split multi-byte
/// characters across chunks, stripping `\r` before `\n`, decoding invalid UTF-8 lossily,
/// and emitting a trailing partial line on `finish()`.
public struct LineStreamDecoder: Sendable {
    private var buffer = Data()

    public init() {}

    public mutating func append(_ chunk: Data) -> [String] {
        guard !chunk.isEmpty else { return [] }
        buffer.append(chunk)
        var lines: [String] = []
        var lineStart = buffer.startIndex
        let lf: UInt8 = 0x0A
        let cr: UInt8 = 0x0D

        while let newlineIndex = buffer[lineStart...].firstIndex(of: lf) {
            var lineEnd = newlineIndex
            if lineEnd > lineStart && buffer[buffer.index(before: lineEnd)] == cr {
                lineEnd = buffer.index(before: lineEnd)
            }
            lines.append(String(decoding: buffer[lineStart..<lineEnd], as: UTF8.self))
            lineStart = buffer.index(after: newlineIndex)
        }

        if lineStart > buffer.startIndex {
            buffer = Data(buffer[lineStart...])
        }
        return lines
    }

    public mutating func finish() -> String? {
        guard !buffer.isEmpty else { return nil }
        let line = String(decoding: buffer, as: UTF8.self)
        buffer.removeAll(keepingCapacity: false)
        return line
    }
}

/// Handle for a launched process. Safe to share across tasks and threads.
public final class ProcessRun: Sendable {
    public let id: ProcessRunID
    public var pid: pid_t? { controller.currentPID }
    private let controller: ProcessRunController
    private let stdinWriter: StdinWriter?

    fileprivate init(id: ProcessRunID, controller: ProcessRunController, stdinWriter: StdinWriter? = nil) {
        self.id = id
        self.controller = controller
        self.stdinWriter = stdinWriter
    }

    /// Writes to stdin of a run started with `keepsStdinOpen`, in call order. Data written before
    /// the process launches is held until it does; data after `closeStdin()` or exit is dropped.
    public func writeStdin(_ data: Data) {
        stdinWriter?.write(data)
    }

    /// Closes stdin (end of input) of a run started with `keepsStdinOpen`.
    public func closeStdin() {
        stdinWriter?.close()
    }

    /// Cancels the entire process group (`SIGTERM`, then `SIGKILL` after the grace period).
    public func cancel() {
        controller.cancel()
    }

    /// Waits for the process to exit and its output streams to drain.
    public func wait() async -> ProcessOutcome {
        await controller.wait()
    }
}

/// A started process run that buffers raw stdout and stderr for callers that want to track
/// the `ProcessRun` handle (e.g. in `WorkspaceProcessTracker`) while awaiting a `ProcessOutput`.
public final class BufferedProcessRun: Sendable {
    public let run: ProcessRun
    private let collector: OutputCollector

    fileprivate init(run: ProcessRun, collector: OutputCollector) {
        self.run = run
        self.collector = collector
    }

    /// Waits for completion and returns buffered stdout/stderr. Cancelling the awaiting task
    /// or hitting `timeout` cancels the process group.
    public func wait(timeout: TimeInterval? = nil) async -> ProcessOutput {
        var timeoutWork: DispatchWorkItem?
        if let timeout, timeout > 0 {
            let run = self.run
            let work = DispatchWorkItem { run.cancel() }
            timeoutWork = work
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeout, execute: work)
        }
        defer { timeoutWork?.cancel() }

        let outcome = await withTaskCancellationHandler {
            await run.wait()
        } onCancel: {
            run.cancel()
        }

        let (stdout, stderr) = collector.snapshot()
        return ProcessOutput(runID: run.id, stdout: stdout, stderr: stderr, outcome: outcome)
    }
}

/// Launches external commands directly via `posix_spawn` in their own process group,
/// streams stdout and stderr incrementally, and cancels the entire process group cleanly.
public final class ProcessRunner: @unchecked Sendable {
    public static let shared = ProcessRunner()

    private let activeRunsLock = NSLock()
    private var activeRunsByID: [ProcessRunID: ProcessRun] = [:]

    public init() {}

    /// All currently active runs started through this runner (including login-shell probes,
    /// tool checks, workspace commands, and cancelling runs still inside their grace period).
    public var activeRuns: [ProcessRun] {
        activeRunsLock.lock()
        defer { activeRunsLock.unlock() }
        return Array(activeRunsByID.values)
    }

    private func registerActiveRun(_ run: ProcessRun) {
        activeRunsLock.lock()
        activeRunsByID[run.id] = run
        activeRunsLock.unlock()
    }

    private func removeActiveRun(_ id: ProcessRunID) {
        activeRunsLock.lock()
        activeRunsByID.removeValue(forKey: id)
        activeRunsLock.unlock()
    }

    /// Launches a process and streams decoded stdout/stderr lines and completion to the main actor in order.
    @discardableResult
    public func start(
        _ request: ProcessRequest,
        onEvent: @escaping @MainActor @Sendable (ProcessEvent) -> Void
    ) -> ProcessRun {
        let (runID, onData, onFinished) = Self.makeLineCallbacks(onEvent: onEvent)
        return startRaw(request, runID: runID, onData: onData, onFinished: onFinished)
    }

    /// Resolves the base environment asynchronously (e.g. awaiting one-time login-shell capture)
    /// before resolving the executable and spawning, while returning a cancellable `ProcessRun` immediately.
    @discardableResult
    public func start(
        _ request: ProcessRequest,
        environmentProvider: @escaping @Sendable () async -> [String: String],
        onEvent: @escaping @MainActor @Sendable (ProcessEvent) -> Void
    ) -> ProcessRun {
        let (runID, onData, onFinished) = Self.makeLineCallbacks(onEvent: onEvent)
        return startRaw(
            request,
            runID: runID,
            environmentProvider: environmentProvider,
            onData: onData,
            onFinished: onFinished
        )
    }

    /// Launches a process and streams raw stdout/stderr byte chunks on an internal serial queue.
    @discardableResult
    public func startRaw(
        _ request: ProcessRequest,
        runID: ProcessRunID = ProcessRunID(),
        onData: @escaping @Sendable (ProcessStream, Data) -> Void,
        onFinished: @escaping @Sendable (ProcessOutcome) -> Void
    ) -> ProcessRun {
        let writer = StdinWriter(request)
        let controller = ProcessRunController(
            id: runID,
            gracePeriod: request.terminationGracePeriod,
            onData: onData,
            onFinished: { [weak self] outcome in
                writer?.close()
                self?.removeActiveRun(runID)
                onFinished(outcome)
            }
        )
        let run = ProcessRun(id: runID, controller: controller, stdinWriter: writer)
        registerActiveRun(run)
        Self.launchNow(request: request, controller: controller, stdinWriter: writer)
        return run
    }

    /// Awaits `environmentProvider` before resolving and launching, cancelling cleanly without
    /// spawning if `cancel()` is called before the environment resolves.
    @discardableResult
    public func startRaw(
        _ request: ProcessRequest,
        runID: ProcessRunID = ProcessRunID(),
        environmentProvider: @escaping @Sendable () async -> [String: String],
        onData: @escaping @Sendable (ProcessStream, Data) -> Void,
        onFinished: @escaping @Sendable (ProcessOutcome) -> Void
    ) -> ProcessRun {
        let writer = StdinWriter(request)
        let controller = ProcessRunController(
            id: runID,
            gracePeriod: request.terminationGracePeriod,
            awaitingLaunch: true,
            onData: onData,
            onFinished: { [weak self] outcome in
                writer?.close()
                self?.removeActiveRun(runID)
                onFinished(outcome)
            }
        )
        let run = ProcessRun(id: runID, controller: controller, stdinWriter: writer)
        registerActiveRun(run)
        controller.startDeferred {
            var resolvedRequest = request
            resolvedRequest.environment = await environmentProvider()
            return resolvedRequest
        } launch: { resolvedRequest in
            let result = Self.validateAndSpawn(request: resolvedRequest)
            if case .success(let spawned) = result, let fd = spawned.stdinWriteFD { writer?.attach(fd) }
            return result
        }
        return run
    }

    private static func makeLineCallbacks(
        onEvent: @escaping @MainActor @Sendable (ProcessEvent) -> Void
    ) -> (ProcessRunID, @Sendable (ProcessStream, Data) -> Void, @Sendable (ProcessOutcome) -> Void) {
        let state = LineDeliveryState()
        let runID = ProcessRunID()
        let onData: @Sendable (ProcessStream, Data) -> Void = { stream, chunk in
            let lines = state.append(chunk, to: stream)
            guard !lines.isEmpty else { return }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    for line in lines {
                        onEvent(ProcessEvent(runID: runID, kind: .line(stream, line)))
                    }
                }
            }
        }
        let onFinished: @Sendable (ProcessOutcome) -> Void = { outcome in
            let tails = state.finishAll()
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    for (stream, tail) in tails {
                        onEvent(ProcessEvent(runID: runID, kind: .line(stream, tail)))
                    }
                    onEvent(ProcessEvent(runID: runID, kind: .finished(outcome)))
                }
            }
        }
        return (runID, onData, onFinished)
    }

    private static func validateAndSpawn(request: ProcessRequest) -> Result<SpawnedProcess, SpawnError> {
        if let cwd = request.workingDirectory {
            var isDirectory: ObjCBool = false
            if !FileManager.default.fileExists(atPath: cwd.path, isDirectory: &isDirectory) || !isDirectory.boolValue {
                return .failure(SpawnError(message: "Working directory not found: \(cwd.path)"))
            }
        }

        var mergedEnv = request.mergedEnvironment()
        if let cwd = request.workingDirectory, request.environmentAdditions["PWD"] == nil {
            mergedEnv["PWD"] = cwd.standardizedFileURL.path
        }
        guard let executableURL = ShellEnvironment.resolveExecutable(
            named: request.executable,
            in: mergedEnv,
            workingDirectory: request.workingDirectory
        ) else {
            return .failure(SpawnError(message: "Executable not found: \(request.executable)"))
        }

        return spawnProcess(
            executablePath: executableURL.path,
            arguments: request.arguments,
            workingDirectory: request.workingDirectory?.path,
            environment: mergedEnv,
            stdinData: request.stdin,
            keepsStdinOpen: request.keepsStdinOpen
        )
    }

    private static func launchNow(request: ProcessRequest, controller: ProcessRunController, stdinWriter: StdinWriter?) {
        switch validateAndSpawn(request: request) {
        case .success(let spawned):
            if let fd = spawned.stdinWriteFD { stdinWriter?.attach(fd) }
            controller.attach(
                pid: spawned.pid,
                stdoutReadFD: spawned.stdoutReadFD,
                stderrReadFD: spawned.stderrReadFD
            )
        case .failure(let error):
            controller.failImmediately(.failedToLaunch(error.message))
        }
    }

    /// Starts a process that buffers stdout/stderr and exposes its `ProcessRun` handle immediately
    /// so callers can register it with `WorkspaceProcessTracker` for its full lifetime.
    public func startBuffered(
        _ request: ProcessRequest,
        environmentProvider: (@Sendable () async -> [String: String])? = nil
    ) -> BufferedProcessRun {
        let collector = OutputCollector()
        let run: ProcessRun
        if let environmentProvider {
            run = startRaw(
                request,
                environmentProvider: environmentProvider,
                onData: { stream, chunk in
                    collector.append(chunk, to: stream)
                },
                onFinished: { _ in }
            )
        } else {
            run = startRaw(
                request,
                onData: { stream, chunk in
                    collector.append(chunk, to: stream)
                },
                onFinished: { _ in }
            )
        }
        return BufferedProcessRun(run: run, collector: collector)
    }

    /// Runs a process to completion and collects raw stdout and stderr bytes.
    /// Cancelling the awaiting Swift task or hitting `timeout` cancels the process group.
    public func run(
        _ request: ProcessRequest,
        timeout: TimeInterval? = nil
    ) async -> ProcessOutput {
        let buffered = startBuffered(request)
        return await buffered.wait(timeout: timeout)
    }

    /// Cancels all supplied runs and waits until every run finishes or `timeout` elapses.
    /// Unlike a structured `TaskGroup`, this returns promptly when `timeout` fires even if
    /// an underlying `wait()` has not yet resumed. Returns `true` if all runs completed in time.
    public static func cancelAndWait(_ runs: [ProcessRun], timeout: TimeInterval) async -> Bool {
        guard !runs.isEmpty else { return true }
        for run in runs {
            run.cancel()
        }
        return await withCheckedContinuation { continuation in
            let gate = BoundedWaitGate(count: runs.count, continuation: continuation)
            gate.startDeadline(seconds: max(0, timeout))
            for run in runs {
                Task.detached(priority: .userInitiated) {
                    _ = await run.wait()
                    gate.markOneFinished()
                }
            }
        }
    }
}

private final class BoundedWaitGate: @unchecked Sendable {
    private let lock = NSLock()
    private var remaining: Int
    private var resumed = false
    private var continuation: CheckedContinuation<Bool, Never>?
    private var deadlineWork: DispatchWorkItem?

    init(count: Int, continuation: CheckedContinuation<Bool, Never>) {
        self.remaining = count
        self.continuation = continuation
    }

    func startDeadline(seconds: TimeInterval) {
        let work = DispatchWorkItem { [weak self] in
            self?.finish(completedAll: false)
        }
        lock.lock()
        if !resumed {
            deadlineWork = work
            lock.unlock()
            DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + seconds, execute: work)
        } else {
            lock.unlock()
        }
    }

    func markOneFinished() {
        lock.lock()
        remaining -= 1
        let done = remaining <= 0
        lock.unlock()
        if done {
            finish(completedAll: true)
        }
    }

    private func finish(completedAll: Bool) {
        lock.lock()
        guard !resumed else {
            lock.unlock()
            return
        }
        resumed = true
        let cont = continuation
        continuation = nil
        let work = deadlineWork
        deadlineWork = nil
        lock.unlock()

        work?.cancel()
        cont?.resume(returning: completedAll)
    }
}

/// Tracks per-window processes by slot or run ID so late exits from superseded runs
/// cannot overwrite a newer run's state and closing a window cancels all its live runs.
@MainActor
public final class WorkspaceProcessTracker {
    private let maxFinishedHistory: Int
    private var runsByID: [ProcessRunID: ProcessRun] = [:]
    private var statesByID: [ProcessRunID: ProcessRunState] = [:]
    private var finishedOrder: [ProcessRunID] = []
    private var activeSlotRun: [String: ProcessRunID] = [:]
    private var slotStates: [String: ProcessRunState] = [:]

    public init(maxFinishedHistory: Int = 64) {
        self.maxFinishedHistory = max(0, maxFinishedHistory)
    }

    /// All currently running process IDs owned by this workspace.
    public var runningIDs: [ProcessRunID] {
        Array(runsByID.keys)
    }

    public var hasRunningProcesses: Bool {
        !runsByID.isEmpty
    }

    public var activeRuns: [ProcessRun] {
        Array(runsByID.values)
    }

    public func state(for id: ProcessRunID) -> ProcessRunState? {
        statesByID[id]
    }

    public func state(forSlot slot: String) -> ProcessRunState? {
        slotStates[slot]
    }

    public func currentRunID(forSlot slot: String) -> ProcessRunID? {
        activeSlotRun[slot]
    }

    /// Registers a newly started run, optionally bound to a named slot (e.g. a build task or git refresh).
    /// If `cancelPreviousInSlot` is true, any earlier run in that slot is cancelled first.
    public func register(_ run: ProcessRun, slot: String? = nil, cancelPreviousInSlot: Bool = false) {
        if let slot {
            if cancelPreviousInSlot, let previousID = activeSlotRun[slot], let previousRun = runsByID[previousID] {
                previousRun.cancel()
            }
            activeSlotRun[slot] = run.id
            slotStates[slot] = .running
        }
        runsByID[run.id] = run
        statesByID[run.id] = .running
        finishedOrder.removeAll { $0 == run.id }
    }

    /// Records a run's completion. Returns `false` if a newer run has already superseded this run's slot.
    @discardableResult
    public func finish(_ id: ProcessRunID, outcome: ProcessOutcome, slot: String? = nil) -> Bool {
        let alreadyFinished = statesByID[id]?.isRunning == false
        runsByID.removeValue(forKey: id)
        if maxFinishedHistory > 0 {
            statesByID[id] = .finished(outcome)
            if !alreadyFinished {
                finishedOrder.append(id)
                pruneFinishedHistory()
            }
        } else {
            statesByID.removeValue(forKey: id)
        }
        if let slot {
            guard activeSlotRun[slot] == id else {
                return false
            }
            slotStates[slot] = .finished(outcome)
        }
        return true
    }

    private func pruneFinishedHistory() {
        guard finishedOrder.count > maxFinishedHistory else { return }
        let overflow = finishedOrder.count - maxFinishedHistory
        for evicted in finishedOrder.prefix(overflow) where runsByID[evicted] == nil {
            statesByID.removeValue(forKey: evicted)
        }
        finishedOrder.removeFirst(overflow)
    }

    public func cancel(_ id: ProcessRunID) {
        runsByID[id]?.cancel()
    }

    public func cancelAll() {
        _ = drainActiveRuns()
    }

    /// Cancels all active runs owned by this workspace and returns them so an app-level
    /// shutdown coordinator can continue tracking them through their SIGKILL grace period
    /// after the window closes.
    @discardableResult
    public func drainActiveRuns() -> [ProcessRun] {
        let active = Array(runsByID.values)
        for run in active {
            run.cancel()
        }
        return active
    }

    /// Cancels all running processes owned by this workspace and waits until every run finishes
    /// (including process-group SIGKILL escalation and reaping).
    public func cancelAllAndWait() async {
        let active = Array(runsByID.values)
        for run in active {
            run.cancel()
        }
        await withTaskGroup(of: Void.self) { group in
            for run in active {
                group.addTask {
                    _ = await run.wait()
                }
            }
        }
    }
}

// MARK: - Internal spawn and lifecycle control

private final class LineDeliveryState: @unchecked Sendable {
    private let lock = NSLock()
    private var stdoutDecoder = LineStreamDecoder()
    private var stderrDecoder = LineStreamDecoder()

    func append(_ chunk: Data, to stream: ProcessStream) -> [String] {
        lock.lock()
        defer { lock.unlock() }
        switch stream {
        case .stdout: return stdoutDecoder.append(chunk)
        case .stderr: return stderrDecoder.append(chunk)
        }
    }

    func finishAll() -> [(ProcessStream, String)] {
        lock.lock()
        defer { lock.unlock() }
        var tails: [(ProcessStream, String)] = []
        if let tail = stdoutDecoder.finish() {
            tails.append((.stdout, tail))
        }
        if let tail = stderrDecoder.finish() {
            tails.append((.stderr, tail))
        }
        return tails
    }
}

private final class OutputCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var stdout = Data()
    private var stderr = Data()

    func append(_ chunk: Data, to stream: ProcessStream) {
        lock.lock()
        defer { lock.unlock() }
        switch stream {
        case .stdout: stdout.append(chunk)
        case .stderr: stderr.append(chunk)
        }
    }

    func snapshot() -> (Data, Data) {
        lock.lock()
        defer { lock.unlock() }
        return (stdout, stderr)
    }
}

private struct SpawnedProcess {
    let pid: pid_t
    let stdoutReadFD: Int32
    let stderrReadFD: Int32
    /// The parent's end of stdin, for `keepsStdinOpen` runs.
    var stdinWriteFD: Int32? = nil
}

/// Writes to a long-lived stdin pipe on its own serial queue so a slow reader never blocks the caller.
final class StdinWriter: @unchecked Sendable {
    private let queue = DispatchQueue(label: "dev.ccui.pre.process.stdin")
    private var fd: Int32?
    private var pending: [Data] = []
    private var closed = false

    /// Nil unless the request keeps stdin open; the request's initial `stdin` goes first.
    init?(_ request: ProcessRequest) {
        guard request.keepsStdinOpen else { return nil }
        if let initial = request.stdin, !initial.isEmpty { pending.append(initial) }
    }

    func attach(_ fd: Int32) {
        queue.async { [self] in
            guard !closed else { Darwin.close(fd); return }
            self.fd = fd
            for data in pending { writeAll(fd: fd, data: data) }
            pending.removeAll()
        }
    }

    func write(_ data: Data) {
        guard !data.isEmpty else { return }
        queue.async { [self] in
            guard !closed else { return }
            if let fd { writeAll(fd: fd, data: data) } else { pending.append(data) }
        }
    }

    func close() {
        queue.async { [self] in
            guard !closed else { return }
            closed = true
            pending.removeAll()
            if let fd { Darwin.close(fd) }
            fd = nil
        }
    }
}

private struct SpawnError: Error {
    let message: String
}

private func makePipe() -> (readFD: Int32, writeFD: Int32)? {
    var fds: [Int32] = [-1, -1]
    guard Darwin.pipe(&fds) == 0 else { return nil }
    _ = fcntl(fds[0], F_SETFD, FD_CLOEXEC)
    _ = fcntl(fds[1], F_SETFD, FD_CLOEXEC)
    return (fds[0], fds[1])
}

private func setNonBlocking(_ fd: Int32) {
    let flags = fcntl(fd, F_GETFL)
    if flags >= 0 {
        _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)
    }
}

private func spawnProcess(
    executablePath: String,
    arguments: [String],
    workingDirectory: String?,
    environment: [String: String],
    stdinData: Data?,
    keepsStdinOpen: Bool = false
) -> Result<SpawnedProcess, SpawnError> {
    guard let stdoutPipe = makePipe() else {
        return .failure(SpawnError(message: "Failed to create stdout pipe: \(String(cString: strerror(errno)))"))
    }
    guard let stderrPipe = makePipe() else {
        Darwin.close(stdoutPipe.readFD)
        Darwin.close(stdoutPipe.writeFD)
        return .failure(SpawnError(message: "Failed to create stderr pipe: \(String(cString: strerror(errno)))"))
    }

    var stdinPipe: (readFD: Int32, writeFD: Int32)?
    if keepsStdinOpen || stdinData?.isEmpty == false {
        guard let pipe = makePipe() else {
            Darwin.close(stdoutPipe.readFD)
            Darwin.close(stdoutPipe.writeFD)
            Darwin.close(stderrPipe.readFD)
            Darwin.close(stderrPipe.writeFD)
            return .failure(SpawnError(message: "Failed to create stdin pipe: \(String(cString: strerror(errno)))"))
        }
        stdinPipe = pipe
    }

    var attr: posix_spawnattr_t?
    var attrInitResult = posix_spawnattr_init(&attr)
    guard attrInitResult == 0 else {
        closePipes(stdoutPipe, stderrPipe, stdinPipe)
        return .failure(SpawnError(message: "posix_spawnattr_init failed: \(String(cString: strerror(attrInitResult)))"))
    }
    defer { posix_spawnattr_destroy(&attr) }

    // Put the child in its own process group (pgid == child pid) and close all parent fds
    // except those explicitly configured by file actions.
    let flags = Int16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT)
    attrInitResult = posix_spawnattr_setflags(&attr, flags)
    guard attrInitResult == 0 else {
        closePipes(stdoutPipe, stderrPipe, stdinPipe)
        return .failure(SpawnError(message: "posix_spawnattr_setflags failed: \(String(cString: strerror(attrInitResult)))"))
    }
    _ = posix_spawnattr_setpgroup(&attr, 0)

    var actions: posix_spawn_file_actions_t?
    let actionsInitResult = posix_spawn_file_actions_init(&actions)
    guard actionsInitResult == 0 else {
        closePipes(stdoutPipe, stderrPipe, stdinPipe)
        return .failure(SpawnError(message: "posix_spawn_file_actions_init failed: \(String(cString: strerror(actionsInitResult)))"))
    }
    defer { posix_spawn_file_actions_destroy(&actions) }

    if let workingDirectory {
        let chdirResult = posix_spawn_file_actions_addchdir(&actions, workingDirectory)
        guard chdirResult == 0 else {
            closePipes(stdoutPipe, stderrPipe, stdinPipe)
            return .failure(SpawnError(message: "Failed to set working directory: \(String(cString: strerror(chdirResult)))"))
        }
    }

    if let stdinPipe {
        _ = posix_spawn_file_actions_adddup2(&actions, stdinPipe.readFD, STDIN_FILENO)
    } else {
        _ = posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0)
    }
    _ = posix_spawn_file_actions_adddup2(&actions, stdoutPipe.writeFD, STDOUT_FILENO)
    _ = posix_spawn_file_actions_adddup2(&actions, stderrPipe.writeFD, STDERR_FILENO)

    let argvStrings = [executablePath] + arguments
    var argv: [UnsafeMutablePointer<CChar>?] = argvStrings.map { strdup($0) }
    argv.append(nil)
    defer {
        for ptr in argv where ptr != nil { free(ptr) }
    }

    let envStrings = environment.map { "\($0.key)=\($0.value)" }
    var envp: [UnsafeMutablePointer<CChar>?] = envStrings.map { strdup($0) }
    envp.append(nil)
    defer {
        for ptr in envp where ptr != nil { free(ptr) }
    }

    var childPID: pid_t = 0
    let spawnResult = posix_spawn(&childPID, executablePath, &actions, &attr, &argv, &envp)
    guard spawnResult == 0 else {
        closePipes(stdoutPipe, stderrPipe, stdinPipe)
        return .failure(SpawnError(message: "Failed to launch \(executablePath): \(String(cString: strerror(spawnResult)))"))
    }

    // Close child ends in the parent immediately.
    Darwin.close(stdoutPipe.writeFD)
    Darwin.close(stderrPipe.writeFD)
    var keptStdin: Int32?
    if let stdinPipe {
        Darwin.close(stdinPipe.readFD)
        let writeFD = stdinPipe.writeFD
        _ = fcntl(writeFD, F_SETNOSIGPIPE, 1)
        if keepsStdinOpen {
            // `StdinWriter` writes the initial data and closes it.
            keptStdin = writeFD
        } else if let stdinData {
            DispatchQueue.global(qos: .userInitiated).async {
                writeAllAndClose(fd: writeFD, data: stdinData)
            }
        }
    }

    return .success(SpawnedProcess(pid: childPID, stdoutReadFD: stdoutPipe.readFD, stderrReadFD: stderrPipe.readFD,
                                   stdinWriteFD: keptStdin))
}

private func closePipes(
    _ stdoutPipe: (readFD: Int32, writeFD: Int32),
    _ stderrPipe: (readFD: Int32, writeFD: Int32),
    _ stdinPipe: (readFD: Int32, writeFD: Int32)?
) {
    Darwin.close(stdoutPipe.readFD)
    Darwin.close(stdoutPipe.writeFD)
    Darwin.close(stderrPipe.readFD)
    Darwin.close(stderrPipe.writeFD)
    if let stdinPipe {
        Darwin.close(stdinPipe.readFD)
        Darwin.close(stdinPipe.writeFD)
    }
}

private func writeAllAndClose(fd: Int32, data: Data) {
    defer { Darwin.close(fd) }
    writeAll(fd: fd, data: data)
}

private func writeAll(fd: Int32, data: Data) {
    data.withUnsafeBytes { rawBuffer in
        guard let base = rawBuffer.baseAddress else { return }
        var offset = 0
        while offset < rawBuffer.count {
            let written = Darwin.write(fd, base.advanced(by: offset), rawBuffer.count - offset)
            if written > 0 {
                offset += written
            } else if written == -1 && errno == EINTR {
                continue
            } else {
                break
            }
        }
    }
}

internal final class ProcessRunController: @unchecked Sendable {
    private let id: ProcessRunID
    private let gracePeriod: TimeInterval
    private let queue: DispatchQueue
    private let pidLock = NSLock()
    private var publishedPID: pid_t?

    /// Keeps the controller alive until `finishLocked` completes even if the caller discards `ProcessRun`.
    private var selfRetain: ProcessRunController?
    private var pid: pid_t = 0
    private var awaitingLaunch: Bool
    private var deferredLaunchTask: Task<Void, Never>?
    private var stdoutSource: DispatchSourceRead?
    private var stderrSource: DispatchSourceRead?
    private var exitSource: DispatchSourceProcess?
    private var killTimer: DispatchWorkItem?
    private var groupPollTimer: DispatchSourceTimer?
    private var pipeDrainTimer: DispatchWorkItem?

    private var stdoutFinished = false
    private var stderrFinished = false
    private var processReaped = false
    private var groupConfirmedDead = false
    private var cancellationRequested = false
    private var rawOutcome: ProcessOutcome?
    private var finalOutcome: ProcessOutcome?
    private var completed = false

    private var onData: (@Sendable (ProcessStream, Data) -> Void)?
    private var onFinished: (@Sendable (ProcessOutcome) -> Void)?
    private var waiters: [CheckedContinuation<ProcessOutcome, Never>] = []

    var currentPID: pid_t? {
        pidLock.lock()
        defer { pidLock.unlock() }
        return publishedPID
    }

    private func setPublishedPID(_ pid: pid_t) {
        pidLock.lock()
        publishedPID = pid
        pidLock.unlock()
    }

    init(
        id: ProcessRunID,
        gracePeriod: TimeInterval,
        awaitingLaunch: Bool = false,
        onData: @escaping @Sendable (ProcessStream, Data) -> Void,
        onFinished: @escaping @Sendable (ProcessOutcome) -> Void
    ) {
        self.id = id
        self.awaitingLaunch = awaitingLaunch
        self.gracePeriod = max(0.05, gracePeriod)
        self.queue = DispatchQueue(label: "dev.ccui.pre.process.\(id.rawValue.uuidString)")
        self.onData = onData
        self.onFinished = onFinished
        self.selfRetain = self
    }

    func failImmediately(_ outcome: ProcessOutcome) {
        queue.async {
            guard !self.completed else { return }
            self.awaitingLaunch = false
            self.stdoutFinished = true
            self.stderrFinished = true
            self.processReaped = true
            self.groupConfirmedDead = true
            self.rawOutcome = outcome
            self.finishLocked(with: outcome)
        }
    }

    func attach(pid: pid_t, stdoutReadFD: Int32, stderrReadFD: Int32) {
        setPublishedPID(pid)
        queue.async { [self] in
            self.attachLocked(pid: pid, stdoutReadFD: stdoutReadFD, stderrReadFD: stderrReadFD)
        }
    }

    fileprivate func startDeferred(
        prepare: @escaping @Sendable () async -> ProcessRequest,
        launch: @escaping @Sendable (ProcessRequest) -> Result<SpawnedProcess, SpawnError>
    ) {
        queue.async { [self] in
            guard !self.completed, !self.cancellationRequested else { return }
            self.deferredLaunchTask = Task { [weak self] in
                let request = await prepare()
                guard let self else { return }
                self.queue.async { [self] in
                    self.deferredLaunchTask = nil
                    guard !self.completed, !self.cancellationRequested else { return }
                    self.awaitingLaunch = false
                    switch launch(request) {
                    case .success(let spawned):
                        self.setPublishedPID(spawned.pid)
                        self.attachLocked(
                            pid: spawned.pid,
                            stdoutReadFD: spawned.stdoutReadFD,
                            stderrReadFD: spawned.stderrReadFD
                        )
                    case .failure(let error):
                        self.stdoutFinished = true
                        self.stderrFinished = true
                        self.processReaped = true
                        self.groupConfirmedDead = true
                        self.rawOutcome = .failedToLaunch(error.message)
                        self.finishLocked(with: .failedToLaunch(error.message))
                    }
                }
            }
        }
    }

    private func attachLocked(pid: pid_t, stdoutReadFD: Int32, stderrReadFD: Int32) {
        self.pid = pid
        self.stdoutSource = self.makeReadSource(fd: stdoutReadFD, stream: .stdout)
        self.stderrSource = self.makeReadSource(fd: stderrReadFD, stream: .stderr)

        let processSource = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: self.queue)
        processSource.setEventHandler { [weak self] in
            self?.reapIfReadyLocked()
        }
        self.exitSource = processSource

        self.stdoutSource?.resume()
        self.stderrSource?.resume()
        processSource.resume()

        // Probe once in case the child exited before the process source was armed.
        self.reapIfReadyLocked()

        // If `cancel()` was called between spawn and `attachLocked`, honour it immediately.
        if self.cancellationRequested && !self.completed {
            self.applyCancellationLocked()
        }
    }

    func cancel() {
        queue.async {
            guard !self.completed, !self.cancellationRequested else { return }
            self.cancellationRequested = true
            if self.awaitingLaunch {
                self.awaitingLaunch = false
                self.deferredLaunchTask?.cancel()
                self.deferredLaunchTask = nil
                self.stdoutFinished = true
                self.stderrFinished = true
                self.processReaped = true
                self.groupConfirmedDead = true
                self.finishLocked(with: .cancelled)
                return
            }
            guard self.pid > 0 else { return }
            self.applyCancellationLocked()
        }
    }

    private func applyCancellationLocked() {
        if self.processReaped {
            if Self.isProcessGroupAlive(self.pid) {
                // Leader exited normally earlier, which set `groupConfirmedDead = true`;
                // clear it so pipe EOF cannot finish the run and disarm `killTimer` while children survive.
                self.groupConfirmedDead = false
                Self.signalProcessGroup(self.pid, signal: SIGTERM)
                self.scheduleKillEscalationLocked()
                self.startGroupPollLocked()
            } else {
                self.groupConfirmedDead = true
                self.scheduleCancelledPipeDrainLocked()
                self.maybeCompleteLocked()
            }
        } else {
            self.groupConfirmedDead = false
            Self.signalProcessGroup(self.pid, signal: SIGTERM)
            self.scheduleKillEscalationLocked()
        }
    }

    func wait() async -> ProcessOutcome {
        await withCheckedContinuation { continuation in
            queue.async {
                if let finalOutcome = self.finalOutcome {
                    continuation.resume(returning: finalOutcome)
                } else {
                    self.waiters.append(continuation)
                }
            }
        }
    }

    // MARK: - Queue-confined helpers

    private func makeReadSource(fd: Int32, stream: ProcessStream) -> DispatchSourceRead {
        setNonBlocking(fd)
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        source.setEventHandler { [weak self] in
            self?.readAvailableLocked(fd: fd, stream: stream)
        }
        source.setCancelHandler {
            Darwin.close(fd)
        }
        return source
    }

    private func readAvailableLocked(fd: Int32, stream: ProcessStream) {
        var buffer = [UInt8](repeating: 0, count: 16_384)
        // Bound reads per callback so cancellation and the sibling stream cannot starve.
        for _ in 0..<4 {
            let count = Darwin.read(fd, &buffer, buffer.count)
            if count > 0 {
                let chunk = Data(buffer[0..<count])
                onData?(stream, chunk)
            } else if count == 0 {
                finishStreamLocked(stream)
                return
            } else {
                let err = errno
                if err == EINTR { continue }
                if err == EAGAIN || err == EWOULDBLOCK { return }
                finishStreamLocked(stream)
                return
            }
        }
    }

    private func finishStreamLocked(_ stream: ProcessStream) {
        switch stream {
        case .stdout:
            guard !stdoutFinished else { return }
            stdoutFinished = true
            stdoutSource?.cancel()
            stdoutSource = nil
        case .stderr:
            guard !stderrFinished else { return }
            stderrFinished = true
            stderrSource?.cancel()
            stderrSource = nil
        }
        maybeCompleteLocked()
    }

    private func reapIfReadyLocked() {
        guard !processReaped, pid > 0 else { return }
        var status: Int32 = 0
        while true {
            let result = Darwin.waitpid(pid, &status, WNOHANG)
            if result == pid {
                markReapedLocked(outcome: Self.decodeWaitStatus(status))
                return
            } else if result == 0 {
                return
            } else if errno == EINTR {
                continue
            } else if errno == ECHILD {
                markReapedLocked(outcome: .exitStatusUnavailable("waitpid returned ECHILD"))
                return
            } else {
                return
            }
        }
    }

    private func markReapedLocked(outcome: ProcessOutcome) {
        processReaped = true
        exitSource?.cancel()
        exitSource = nil
        rawOutcome = rawOutcome ?? outcome

        if cancellationRequested {
            if !Self.isProcessGroupAlive(pid) {
                groupConfirmedDead = true
                killTimer?.cancel()
                killTimer = nil
                groupPollTimer?.cancel()
                groupPollTimer = nil
                scheduleCancelledPipeDrainLocked()
            } else {
                startGroupPollLocked()
            }
        } else {
            groupConfirmedDead = true
        }
        maybeCompleteLocked()
    }

    private func scheduleKillEscalationLocked() {
        guard killTimer == nil else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self, !self.completed, self.pid > 0 else { return }
            if !self.processReaped || Self.isProcessGroupAlive(self.pid) {
                Self.signalProcessGroup(self.pid, signal: SIGKILL)
                if self.processReaped {
                    self.startGroupPollLocked()
                }
            } else {
                self.groupConfirmedDead = true
                self.scheduleCancelledPipeDrainLocked()
                self.maybeCompleteLocked()
            }
        }
        killTimer = work
        queue.asyncAfter(deadline: .now() + gracePeriod, execute: work)
    }

    private func startGroupPollLocked() {
        guard groupPollTimer == nil, pid > 0 else { return }
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + .milliseconds(25), repeating: .milliseconds(25))
        timer.setEventHandler { [weak self] in
            guard let self, !self.completed else { return }
            if !Self.isProcessGroupAlive(self.pid) {
                self.groupConfirmedDead = true
                self.groupPollTimer?.cancel()
                self.groupPollTimer = nil
                self.killTimer?.cancel()
                self.killTimer = nil
                self.scheduleCancelledPipeDrainLocked()
                self.maybeCompleteLocked()
            }
        }
        groupPollTimer = timer
        timer.resume()
    }

    private func scheduleCancelledPipeDrainLocked() {
        guard cancellationRequested, pipeDrainTimer == nil, (!stdoutFinished || !stderrFinished) else { return }
        // In the rare event a descendant called setsid() and kept stdout/stderr open,
        // avoid hanging cancellation forever once our process group is confirmed dead.
        let work = DispatchWorkItem { [weak self] in
            guard let self, !self.completed else { return }
            self.finishStreamLocked(.stdout)
            self.finishStreamLocked(.stderr)
        }
        pipeDrainTimer = work
        queue.asyncAfter(deadline: .now() + 0.25, execute: work)
    }

    private func maybeCompleteLocked() {
        guard !completed, processReaped, groupConfirmedDead, stdoutFinished, stderrFinished else { return }
        let outcome: ProcessOutcome = cancellationRequested
            ? .cancelled
            : (rawOutcome ?? .exitStatusUnavailable("Process exit status unavailable"))
        finishLocked(with: outcome)
    }

    private func finishLocked(with outcome: ProcessOutcome) {
        completed = true
        finalOutcome = outcome
        awaitingLaunch = false
        deferredLaunchTask?.cancel()
        deferredLaunchTask = nil
        killTimer?.cancel()
        killTimer = nil
        groupPollTimer?.cancel()
        groupPollTimer = nil
        pipeDrainTimer?.cancel()
        pipeDrainTimer = nil
        exitSource?.cancel()
        exitSource = nil
        stdoutSource?.cancel()
        stdoutSource = nil
        stderrSource?.cancel()
        stderrSource = nil

        let finishCallback = onFinished
        onData = nil
        onFinished = nil
        finishCallback?(outcome)

        let pending = waiters
        waiters.removeAll()
        for waiter in pending {
            waiter.resume(returning: outcome)
        }
        selfRetain = nil
    }

    private static func decodeWaitStatus(_ status: Int32) -> ProcessOutcome {
        let signalBits = status & 0x7F
        if signalBits == 0 {
            return .exited((status >> 8) & 0xFF)
        }
        return .signaled(signalBits)
    }

    private static func signalProcessGroup(_ pgid: pid_t, signal: Int32) {
        guard pgid > 0 else { return }
        _ = Darwin.kill(-pgid, signal)
    }

    private static func isProcessGroupAlive(_ pgid: pid_t) -> Bool {
        guard pgid > 0 else { return false }
        if Darwin.kill(-pgid, 0) == 0 {
            return true
        }
        return errno != ESRCH
    }
}
