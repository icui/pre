import Foundation

/// Long-lived `claude -p --input-format stream-json` processes for a window's Claude chats
/// (PLAN step 19d). Claude holds one session per process, so each chat gets its own process,
/// found again by the session ID the chat saved. A follow-up goes to the same stdin as another
/// `user` message, with no new launch. The process is relaunched with `--resume` when it isn't
/// running (first message after a restart, an idle stop, or a crash) or when the turn needs other
/// launch options (model, effort, permission mode, reference folders, disallowed tools).
///
/// Stop sends Claude's `interrupt` control request and keeps the process: output is ignored
/// until the stopped turn's `result`, and a message sent meanwhile waits for it. If no `result`
/// comes within `interruptGrace`, the process is ended instead.
///
/// A process being replaced, closed or ended after a failed interrupt or idle timeout stays in the
/// pool as **stopping** until it exits: its running turn ends as cancelled, and the session's next
/// turn waits for the exit before launching, so two processes never hold one session at once. When
/// `idleTimeout` is set (default 15 minutes in Pre's settings), an idle chat process stops after
/// that duration and resumes transparently on the next message.
///
/// Claude's control protocol isn't JSON-RPC and has no session routing, so this doesn't use
/// `AgentConnection`; it shares `AgentLaunchSpec` and `AgentProcessConnection` with it.
public final class ClaudeSessionPool: AgentProcessConnection, @unchecked Sendable {
    public let spec: AgentLaunchSpec
    public let workingDirectory: URL
    private let environment: @Sendable () async -> [String: String]
    private let runner: ProcessRunner
    /// How long a stopped turn may take to end after `interrupt` before its process is ended.
    private let interruptGrace: TimeInterval
    private let lock = NSRecursiveLock()

    private var processes: [Int: Process] = [:]
    private var nextID = 0
    private var nextSerial = 0
    private var launches = 0
    /// Optional idle timeout in seconds per chat process (nil or <= 0 disables reaping).
    private var idleTimeout: TimeInterval?

    final class Process: @unchecked Sendable {
        let id: Int
        /// Launch arguments without `--resume`; a turn that needs others relaunches.
        let options: [String]
        var run: ProcessRun?
        var sessionID: String?
        var turn: Turn?
        /// Being ended; its output is ignored and `pending` launches once it exits.
        var stopping = false
        /// The session's next turn, waiting for this process to exit or its interrupt to finish.
        var pending: Turn?
        /// Interrupt sent for this stopped turn serial; output is ignored until its `result`.
        var interrupting: Int?
        /// Bumped whenever the interrupt deadline restarts, so only the latest timer fires.
        var interruptDeadline = 0
        /// Bumped whenever an idle timer is cancelled or rescheduled, so stale timers are ignored.
        var idleToken = 0
        var idleWorkItem: DispatchWorkItem?
        /// `can_use_tool` requests of the running turn that haven't been answered, mapped to
        /// serialized `permission_suggestions` JSON (when offered) for `approveForSession`.
        var openApprovals: [String: Data?] = [:]
        /// Open `AskUserQuestion` requests, mapped to the serialized original `input` JSON object
        /// so `updatedInput` preserves `questions` alongside `answers`.
        var openUserInputs: [String: Data] = [:]
        var stdout = LineStreamDecoder()
        var stderr = LineStreamDecoder()

        init(id: Int, options: [String], sessionID: String?) {
            self.id = id
            self.options = options
            self.sessionID = sessionID
        }
    }

    struct Turn {
        let serial: Int
        let options: ClaudeLaunchOptions
        let message: Data
        var parser = ClaudeStreamEventParser()
        /// Sent to a process that was already running.
        var reused = false
        /// The process has written a line since this turn's message.
        var heardBack = false
        let emit: @Sendable (AgentEvent) -> Void
        let finish: @Sendable () -> Void

        /// Ends the turn as stopped (its process was replaced or closed).
        var cancelled: [@Sendable () -> Void] {
            let emit = emit
            return [{ emit(.cancelled(message: nil)) }, finish]
        }
    }

    /// A turn, for answers and Stop.
    public struct TurnHandle: Sendable, Hashable {
        let serial: Int
    }

    public init(spec: AgentLaunchSpec, workingDirectory: URL,
                environment: @escaping @Sendable () async -> [String: String] = { ProcessInfo.processInfo.environment },
                runner: ProcessRunner = .shared, interruptGrace: TimeInterval = 5,
                idleTimeout: TimeInterval? = nil) {
        self.interruptGrace = interruptGrace
        self.idleTimeout = idleTimeout.flatMap { $0 > 0 ? $0 : nil }
        self.spec = spec
        self.workingDirectory = workingDirectory
        self.environment = environment
        self.runner = runner
    }

    deinit { shutdown() }

    /// How many processes this pool has started.
    public var launchCount: Int { lock.withLock { launches } }
    /// The live (not stopping) process holding `sessionID`, if any.
    public func processIdentifier(session sessionID: String) -> pid_t? {
        lock.withLock { processes.values.first { !$0.stopping && $0.sessionID == sessionID }?.run?.pid }
    }

    /// Updates the per-chat idle timeout in seconds (nil or <= 0 disables it). Takes effect
    /// immediately on currently idle processes without disturbing running turns.
    public func updateIdleTimeout(_ seconds: TimeInterval?) {
        lock.withLock {
            let normalized = seconds.flatMap { $0 > 0 ? $0 : nil }
            guard idleTimeout != normalized else { return }
            idleTimeout = normalized
            for process in processes.values {
                if !process.stopping, process.run != nil,
                   process.turn == nil, process.interrupting == nil, process.pending == nil {
                    scheduleIdleTimerIfNeeded(process)
                } else {
                    cancelIdleTimer(process)
                }
            }
        }
    }

    /// Work collected under the lock and done after it, so callbacks never run while it's held.
    private struct Effects {
        var writes: [(ProcessRun, Data)] = []
        var kills: [ProcessRun] = []
        var actions: [@Sendable () -> Void] = []
        func perform() {
            for (run, data) in writes { run.writeStdin(data) }
            for run in kills {
                run.closeStdin()
                run.cancel()
            }
            for action in actions { action() }
        }
    }

    /// Sends a message: to the idle process that holds `resumeSessionID` when its launch options
    /// match, else to a new process (with `--resume` when there's a session), after the old one
    /// exits. `emit` gets the turn's events, and `finish` runs once when its `result` arrives,
    /// the process ends, or the turn is replaced.
    public func startTurn(_ options: ClaudeLaunchOptions, message: Data,
                          emit: @escaping @Sendable (AgentEvent) -> Void, finish: @escaping @Sendable () -> Void) -> TurnHandle {
        var effects = Effects()
        let key = Self.key(options)
        let handle: TurnHandle = lock.withLock {
            nextSerial += 1
            var turn = Turn(serial: nextSerial, options: options, message: message, emit: emit, finish: finish)
            let handle = TurnHandle(serial: turn.serial)
            guard let session = options.resumeSessionID, !session.isEmpty,
                  let existing = processes.values.first(where: { $0.sessionID == session }) else {
                launch(turn)
                return handle
            }
            cancelIdleTimer(existing)
            if !existing.stopping, existing.interrupting != nil, existing.turn == nil, existing.options == key {
                // Goes out once the stopped turn's `result` arrives.
                if let replaced = existing.pending { effects.actions += replaced.cancelled }
                existing.pending = turn
                return handle
            }
            if !existing.stopping, existing.turn == nil, existing.options == key, let run = existing.run {
                turn.reused = true
                existing.turn = turn
                effects.writes.append((run, message))
                return handle
            }
            // Other launch options, or still busy: end this process, then launch once it exits.
            retire(existing, into: &effects)
            if let replaced = existing.pending { effects.actions += replaced.cancelled }
            existing.pending = turn
            return handle
        }
        effects.perform()
        return handle
    }

    /// Answers an approval in a running turn; false when it isn't running.
    public func answer(_ handle: TurnHandle, _ id: String, _ decision: AgentApprovalDecision) -> Bool {
        lock.withLock {
            guard let process = processes.values.first(where: { !$0.stopping && $0.turn?.serial == handle.serial }),
                  let run = process.run else { return false }
            guard let suggestionsData = process.openApprovals[id],
                  decision != .approveForSession || suggestionsData != nil else { return false }
            process.openApprovals.removeValue(forKey: id)
            let updatedPermissions: [Any]? = decision == .approveForSession
                ? suggestionsData.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [Any] }
                : nil
            guard let line = ClaudeControlCodec.approvalResponse(requestID: id, decision: decision,
                                                                 updatedPermissions: updatedPermissions) else { return false }
            run.writeStdin(line)
            return true
        }
    }

    /// Answers an `AskUserQuestion` prompt in a running turn; false when it isn't pending.
    public func answerUserInput(_ handle: TurnHandle, _ id: String, _ response: AgentUserInputResponse) -> Bool {
        lock.withLock {
            guard let process = processes.values.first(where: { !$0.stopping && $0.turn?.serial == handle.serial }),
                  let run = process.run,
                  let inputData = process.openUserInputs.removeValue(forKey: id) else { return false }
            let originalInput = (try? JSONSerialization.jsonObject(with: inputData) as? [String: Any]) ?? [:]
            guard let line = ClaudeControlCodec.userInputResponse(
                requestID: id,
                originalInput: originalInput,
                response: response
            ) else { return false }
            run.writeStdin(line)
            return true
        }
    }

    /// Stops one chat's turn with `interrupt`, keeping its process; other chats are untouched.
    /// The stream is already over, so nothing more is emitted for it.
    public func cancel(_ handle: TurnHandle) {
        var effects = Effects()
        lock.withLock {
            for process in processes.values {
                if process.pending?.serial == handle.serial {
                    process.pending = nil
                    if !process.stopping, process.turn == nil, process.interrupting == nil {
                        scheduleIdleTimerIfNeeded(process)
                    }
                } else if process.turn?.serial == handle.serial {
                    process.turn = nil
                    // Without a session ID yet (Stop before `system init`), the next message
                    // couldn't find this process again, so end it.
                    guard !process.stopping, process.sessionID?.isEmpty == false, let run = process.run,
                          let line = ClaudeControlCodec.interruptRequest(requestID: Self.interruptID(handle.serial)) else {
                        retire(process, into: &effects)
                        continue
                    }
                    process.interrupting = handle.serial
                    // Written under the lock, so they reach stdin before any later message:
                    // denials for approvals and questions Claude is waiting on, then the interrupt.
                    let openIDs = Set(process.openApprovals.keys).union(process.openUserInputs.keys).sorted()
                    for id in openIDs {
                        if let deny = ClaudeControlCodec.approvalResponse(requestID: id, decision: .cancel) { run.writeStdin(deny) }
                    }
                    process.openApprovals.removeAll()
                    process.openUserInputs.removeAll()
                    run.writeStdin(line)
                    restartInterruptDeadline(process)
                }
            }
        }
        effects.perform()
    }

    static func interruptID(_ serial: Int) -> String { "pre-stop-\(serial)" }

    /// Gives the stopped turn `interruptGrace` from now to end. Call with the lock held.
    private func restartInterruptDeadline(_ process: Process) {
        process.interruptDeadline += 1
        let (id, deadline) = (process.id, process.interruptDeadline)
        DispatchQueue.global().asyncAfter(deadline: .now() + interruptGrace) { [weak self] in
            self?.interruptTimedOut(process: id, deadline: deadline)
        }
    }

    /// The stopped turn never ended: end its process; a waiting message resumes in a new one.
    private func interruptTimedOut(process id: Int, deadline: Int) {
        var effects = Effects()
        lock.withLock {
            guard let process = processes[id], process.interrupting != nil, process.interruptDeadline == deadline else { return }
            retire(process, into: &effects)
        }
        effects.perform()
    }

    /// Cancels any scheduled idle stop for `process`. Call with the lock held.
    private func cancelIdleTimer(_ process: Process) {
        process.idleToken += 1
        process.idleWorkItem?.cancel()
        process.idleWorkItem = nil
    }

    /// Schedules an idle stop when `process` is alive with no running, interrupting, or pending turn.
    /// Call with the lock held.
    private func scheduleIdleTimerIfNeeded(_ process: Process) {
        cancelIdleTimer(process)
        guard !process.stopping, process.run != nil,
              process.turn == nil, process.interrupting == nil, process.pending == nil,
              let timeout = idleTimeout, timeout > 0 else { return }
        let id = process.id
        let token = process.idleToken
        let item = DispatchWorkItem { [weak self] in
            self?.idleTimedOut(process: id, token: token)
        }
        process.idleWorkItem = item
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: item)
    }

    private func idleTimedOut(process id: Int, token: Int) {
        var effects = Effects()
        lock.withLock {
            guard let process = processes[id], !process.stopping, process.idleToken == token,
                  process.turn == nil, process.interrupting == nil, process.pending == nil else { return }
            process.idleWorkItem = nil
            retire(process, into: &effects)
        }
        effects.perform()
    }

    /// Ends the process holding `sessionID` (the chat was removed), running or not.
    public func close(session sessionID: String) {
        var effects = Effects()
        lock.withLock {
            for process in processes.values where process.sessionID == sessionID {
                retire(process, into: &effects)
                if let pending = process.pending { effects.actions += pending.cancelled }
                process.pending = nil
            }
        }
        effects.perform()
    }

    /// Ends every process (window close and quit). Running and waiting turns end as cancelled.
    public func shutdown() {
        var effects = Effects()
        lock.withLock {
            for process in processes.values {
                retire(process, into: &effects)
                if let pending = process.pending { effects.actions += pending.cancelled }
                process.pending = nil
            }
        }
        effects.perform()
    }

    // MARK: Process

    private static func key(_ options: ClaudeLaunchOptions) -> [String] {
        var options = options
        options.resumeSessionID = nil
        return options.arguments()
    }

    private static func permissionSuggestionsData(in line: String) -> Data? {
        guard let object = AgentJSON.parseObject(line),
              AgentJSON.string(object, "type") == "control_request",
              let request = AgentJSON.dict(object, "request"),
              let suggestions = ClaudeControlCodec.sessionPermissions(in: request) else { return nil }
        return try? JSONSerialization.data(withJSONObject: suggestions)
    }

    private static func bashCommand(in line: String) -> String? {
        guard let object = AgentJSON.parseObject(line),
              AgentJSON.string(object, "type") == "control_request",
              let request = AgentJSON.dict(object, "request"),
              AgentJSON.string(request, "subtype") == "can_use_tool",
              AgentJSON.string(request, "tool_name") == "Bash",
              let input = AgentJSON.dict(request, "input") else { return nil }
        return AgentJSON.string(input, "command")
    }

    private static func toolInputData(in line: String) -> Data {
        guard let object = AgentJSON.parseObject(line),
              AgentJSON.string(object, "type") == "control_request",
              let request = AgentJSON.dict(object, "request"),
              let input = AgentJSON.dict(request, "input"),
              let data = try? JSONSerialization.data(withJSONObject: input) else {
            return Data("{}".utf8)
        }
        return data
    }

    /// Marks a process stopping and ends its running turn as cancelled. It stays in the pool
    /// until it exits. Call with the lock held.
    private func retire(_ process: Process, into effects: inout Effects) {
        cancelIdleTimer(process)
        if let turn = process.turn { effects.actions += turn.cancelled }
        process.turn = nil
        process.interrupting = nil
        process.openApprovals.removeAll()
        process.openUserInputs.removeAll()
        guard !process.stopping else { return }
        process.stopping = true
        if let run = process.run { effects.kills.append(run) }
    }

    /// Starts a process with `initialize` and the turn's message as its stdin. Call with the lock held.
    private func launch(_ turn: Turn) {
        nextID += 1
        launches += 1
        let process = Process(id: nextID, options: Self.key(turn.options), sessionID: turn.options.resumeSessionID)
        var turn = turn
        turn.reused = false
        process.turn = turn
        processes[process.id] = process
        var input = ClaudeControlCodec.initializeRequest(requestID: ClaudeChatAdapter.initializeRequestID) ?? Data()
        input.append(turn.message)
        var request = ProcessRequest(executable: spec.executable, arguments: spec.arguments + turn.options.arguments(),
                                     workingDirectory: workingDirectory, stdin: input, terminationGracePeriod: 2)
        request.keepsStdinOpen = true
        let id = process.id
        process.run = runner.startRaw(request, environmentProvider: spec.environmentProvider(environment), onData: { [weak self] stream, chunk in
            self?.received(stream, chunk, process: id)
        }, onFinished: { [weak self] outcome in
            self?.exited(outcome, process: id)
        })
    }

    private func received(_ stream: ProcessStream, _ chunk: Data, process id: Int) {
        var actions: [@Sendable () -> Void] = []
        lock.withLock {
            guard let process = processes[id], !process.stopping else { return }
            let lines = stream == .stdout ? process.stdout.append(chunk) : process.stderr.append(chunk)
            for line in lines {
                if let serial = process.interrupting {
                    // The stopped turn's last output. Its first `result` ends it: the interrupt went
                    // out before any later message, so no other turn's result can come first.
                    guard stream == .stdout, let object = AgentJSON.parseObject(line) else { continue }
                    switch AgentJSON.string(object, "type") {
                    case "system":
                        if AgentJSON.string(object, "subtype") == "init", let session = AgentJSON.string(object, "session_id") {
                            process.sessionID = session
                        }
                        continue
                    case "control_response":
                        // Claude took the interrupt: it may still be ending a long tool call.
                        if AgentJSON.dict(object, "response").flatMap({ AgentJSON.string($0, "request_id") }) == Self.interruptID(serial) {
                            restartInterruptDeadline(process)
                        }
                        continue
                    case "control_request":
                        if let id = AgentJSON.string(object, "request_id"),
                           AgentJSON.dict(object, "request").flatMap({ AgentJSON.string($0, "subtype") }) == "can_use_tool",
                           let deny = ClaudeControlCodec.approvalResponse(requestID: id, decision: .cancel) {
                            process.run?.writeStdin(deny)
                        }
                        continue
                    case "result": break
                    default: continue
                    }
                    process.interrupting = nil
                    if var next = process.pending, let run = process.run {
                        process.pending = nil
                        next.reused = true
                        process.turn = next
                        run.writeStdin(next.message)
                    } else {
                        scheduleIdleTimerIfNeeded(process)
                    }
                    continue
                }
                guard var turn = process.turn else { continue }
                if stream == .stdout { turn.heardBack = true }
                let events = stream == .stdout ? turn.parser.parseStdoutLine(line) : turn.parser.parseStderrLine(line)
                var emittedEvents: [AgentEvent] = []
                for event in events {
                    if case let .sessionStarted(session, _, _) = event { process.sessionID = session }
                    if case let .approvalRequested(request) = event {
                        if turn.options.permissionMode == .plan,
                           request.kind == .command,
                           let command = Self.bashCommand(in: line),
                           ReadOnlyCommandPolicy.isReadOnlyCommand(command),
                           let allow = ClaudeControlCodec.approvalResponse(requestID: request.id, decision: .approveOnce) {
                            process.run?.writeStdin(allow)
                            continue
                        }
                        process.openApprovals.updateValue(Self.permissionSuggestionsData(in: line), forKey: request.id)
                    }
                    if case let .userInputRequested(request) = event {
                        process.openUserInputs[request.id] = Self.toolInputData(in: line)
                    }
                    emittedEvents.append(event)
                }
                let emit = turn.emit
                actions += emittedEvents.map { event in { emit(event) } }
                let ended = events.contains {
                    switch $0 {
                    case .turnCompleted, .failed: true
                    default: false
                    }
                }
                if ended {
                    // The process stays for the chat's next message until closed or idle timeout.
                    process.turn = nil
                    process.openApprovals.removeAll()
                    process.openUserInputs.removeAll()
                    actions.append(turn.finish)
                    scheduleIdleTimerIfNeeded(process)
                } else {
                    process.turn = turn
                }
            }
        }
        for action in actions { action() }
    }

    private func exited(_ outcome: ProcessOutcome, process id: Int) {
        var actions: [@Sendable () -> Void] = []
        lock.withLock {
            guard let process = processes.removeValue(forKey: id) else { return }
            cancelIdleTimer(process)
            if var turn = process.turn {
                if turn.reused, !turn.heardBack {
                    // The idle process had died before this message reached it: resume in a new one.
                    var options = turn.options
                    options.resumeSessionID = process.sessionID ?? options.resumeSessionID
                    launch(Turn(serial: turn.serial, options: options, message: turn.message, emit: turn.emit, finish: turn.finish))
                } else {
                    var events: [AgentEvent] = []
                    if let trailing = process.stdout.finish() { events += turn.parser.parseStdoutLine(trailing) }
                    events += turn.parser.finish(outcome: outcome)
                    let emit = turn.emit
                    actions += events.map { event in { emit(event) } }
                    actions.append(turn.finish)
                }
            }
            if let pending = process.pending {
                // The session's next turn, now that its old process is gone.
                var options = pending.options
                options.resumeSessionID = process.sessionID ?? options.resumeSessionID
                launch(Turn(serial: pending.serial, options: options, message: pending.message, emit: pending.emit, finish: pending.finish))
            }
        }
        for action in actions { action() }
    }
}
