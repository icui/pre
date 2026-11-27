import Foundation

/// How Pre launches an agent CLI and which protocol it speaks (PLAN › Foundation › Agent framework).
/// Provider differences are data here, so a user-configured agent can later plug in with its own
/// binary and arguments. Only ACP is implemented so far; Codex (`app-server`) and Claude
/// (stream-json) follow in step 19d.
public struct AgentLaunchSpec: Sendable, Equatable {
    public enum WireProtocol: String, Sendable {
        /// Agent Client Protocol: JSON-RPC 2.0 lines on stdio, many sessions per process.
        case acp
    }

    public var provider: AgentProvider
    public var executable: String
    public var arguments: [String]
    public var wireProtocol: WireProtocol
    /// How long the process stays up with no turn running.
    public var idleTimeout: TimeInterval

    public init(provider: AgentProvider, executable: String, arguments: [String], wireProtocol: WireProtocol,
                idleTimeout: TimeInterval = 15 * 60) {
        self.provider = provider
        self.executable = executable.isEmpty ? provider.defaultExecutableName : executable
        self.arguments = arguments
        self.wireProtocol = wireProtocol
        self.idleTimeout = idleTimeout
    }

    public static func antigravity(executable: String) -> AgentLaunchSpec {
        AgentLaunchSpec(provider: .antigravity, executable: executable, arguments: ["acp"], wireProtocol: .acp)
    }
}

/// One long-lived ACP agent process shared by a window's chats (PLAN step 19d), with one session
/// per chat. It starts on the first turn and sends `initialize` once. Each turn opens its chat's
/// session the first time it reaches this process (`session/new`, or `session/resume` with the
/// saved ID) and then only prompts. Replies are routed by request id, because each turn gets its
/// own block of 100 ids, and updates and permission requests are routed by `sessionId`.
///
/// Stop sends `session/cancel` for that session only. If the process exits, its running turns
/// fail and the next turn starts a new process, which resumes each chat by its saved ID. The
/// process stops on `shutdown()` (window close) or after `spec.idleTimeout` with no turn running.
public final class ACPAgentConnection: @unchecked Sendable {
    public let spec: AgentLaunchSpec
    public let workingDirectory: URL
    private let environment: @Sendable () async -> [String: String]
    private let runner: ProcessRunner
    private let lock = NSRecursiveLock()

    private var run: ProcessRun?
    /// Bumped per launch, so a late exit from an old process changes nothing.
    private var generation = 0
    private var initialized = false
    private var stdout = LineStreamDecoder()
    private var stderr = LineStreamDecoder()
    private var nextSlot = 0
    private var turns: [Int: Turn] = [:]
    /// Sessions this process has open, so a chat's next turn skips `session/resume`.
    private var openSessions: Set<String> = []
    private var idleToken = 0
    private var launches = 0

    final class Turn: @unchecked Sendable {
        let slot: Int
        var client: AntigravityACPClient
        let emit: @Sendable (AgentEvent) -> Void
        let finish: @Sendable () -> Void
        /// Waiting for `initialize` before opening its session.
        var waiting: Bool

        init(slot: Int, client: AntigravityACPClient, emit: @escaping @Sendable (AgentEvent) -> Void,
             finish: @escaping @Sendable () -> Void, waiting: Bool) {
            self.slot = slot
            self.client = client
            self.emit = emit
            self.finish = finish
            self.waiting = waiting
        }
    }

    /// A running turn, for answers and Stop.
    public struct TurnHandle: Sendable, Hashable {
        let slot: Int
        let generation: Int
    }

    /// Work collected under the lock and done after it, so callbacks never run while it's held.
    private struct Effects {
        var writes: [(ProcessRun, Data)] = []
        var actions: [@Sendable () -> Void] = []
        func perform() {
            for (run, data) in writes { run.writeStdin(data) }
            for action in actions { action() }
        }
    }

    public init(spec: AgentLaunchSpec, workingDirectory: URL,
                environment: @escaping @Sendable () async -> [String: String] = { ProcessInfo.processInfo.environment },
                runner: ProcessRunner = .shared) {
        self.spec = spec
        self.workingDirectory = workingDirectory
        self.environment = environment
        self.runner = runner
    }

    /// Whether the agent process is up (for the chat's status).
    public var isRunning: Bool { lock.withLock { run != nil } }
    /// How many processes this connection has started.
    public var launchCount: Int { lock.withLock { launches } }
    public var processIdentifier: pid_t? { lock.withLock { run?.pid } }

    // MARK: Turns

    /// Starts a turn: launches the process if needed, then opens the chat's session or, if this
    /// process holds it already, prompts it. `emit` gets the turn's events and `finish` runs once.
    public func startTurn(_ client: AntigravityACPClient, emit: @escaping @Sendable (AgentEvent) -> Void,
                          finish: @escaping @Sendable () -> Void) -> TurnHandle {
        var effects = Effects()
        let handle: TurnHandle = lock.withLock {
            idleToken += 1
            let slot = nextSlot
            nextSlot += 1
            var client = client
            client.idBase = slot * 100
            let turn = Turn(slot: slot, client: client, emit: emit, finish: finish, waiting: false)
            turns[slot] = turn
            let run = run ?? launch()
            if let session = client.resumeSessionID, openSessions.contains(session) {
                let step = turn.client.continueOpenSession()
                apply(step, to: turn, run: run, into: &effects)
            } else if initialized {
                effects.writes.append((run, turn.client.openRequest()))
            } else {
                turn.waiting = true
            }
            return TurnHandle(slot: slot, generation: generation)
        }
        effects.perform()
        return handle
    }

    /// Sends an approval answer for a running turn; false when it isn't waiting for `id`.
    public func answer(_ handle: TurnHandle, _ id: String, _ decision: AgentApprovalDecision) -> Bool {
        lock.withLock {
            guard handle.generation == generation, let run, let turn = turns[handle.slot],
                  let line = turn.client.answer(id, decision) else { return false }
            run.writeStdin(line)
            return true
        }
    }

    /// Stops one turn without touching other chats: `session/cancel` for its session, and
    /// cancelled outcomes for its waiting approvals. Its later output is dropped.
    public func cancel(_ handle: TurnHandle) {
        var effects = Effects()
        lock.withLock {
            guard handle.generation == generation, let turn = turns.removeValue(forKey: handle.slot) else { return }
            if let run { effects.writes += turn.client.cancel().map { (run, $0) } }
            scheduleIdleStopIfNeeded()
        }
        effects.perform()
    }

    /// Ends the process (window close). Running turns end as cancelled.
    public func shutdown() {
        let run: ProcessRun? = lock.withLock {
            idleToken += 1
            return self.run
        }
        run?.closeStdin()
        run?.cancel()
    }

    // MARK: Process

    /// Starts the process with `initialize` as its first line. Call with the lock held.
    private func launch() -> ProcessRun {
        generation += 1
        launches += 1
        initialized = false
        openSessions.removeAll()
        stdout = LineStreamDecoder()
        stderr = LineStreamDecoder()
        let generation = generation
        var request = ProcessRequest(executable: spec.executable, arguments: spec.arguments, workingDirectory: workingDirectory,
                                     stdin: AntigravityACPClient.initializeRequest(), terminationGracePeriod: 2)
        request.keepsStdinOpen = true
        let run = runner.startRaw(request, environmentProvider: environment, onData: { [weak self] stream, chunk in
            self?.received(stream, chunk, generation: generation)
        }, onFinished: { [weak self] outcome in
            self?.exited(outcome, generation: generation)
        })
        self.run = run
        return run
    }

    private func received(_ stream: ProcessStream, _ chunk: Data, generation: Int) {
        var effects = Effects()
        lock.withLock {
            guard generation == self.generation, let run else { return }
            if stream == .stderr {
                // Not tied to a session; every running turn shows it (Antigravity rarely writes here).
                for line in stderr.append(chunk) {
                    for turn in turns.values {
                        let events = turn.client.receiveStderr(line)
                        effects.actions += events.map { event in { turn.emit(event) } }
                    }
                }
                return
            }
            for line in stdout.append(chunk) { route(line, run: run, into: &effects) }
        }
        effects.perform()
    }

    private func route(_ line: String, run: ProcessRun, into effects: inout Effects) {
        guard let message = AgentJSON.parseObject(line) else { return }
        if let method = message["method"] as? String {
            let session = AgentJSON.dict(message, "params").flatMap { AgentJSON.string($0, "sessionId") }
            if let turn = turns.values.first(where: { $0.client.sessionID != nil && $0.client.sessionID == session }) {
                apply(turn.client.receive(line), to: turn, run: run, into: &effects)
            } else if let id = AntigravityACPClient.jsonID(message["id"]) {
                // A request for a chat that isn't running a turn (or was stopped).
                let reply: [String: Any] = method == "session/request_permission"
                    ? ["jsonrpc": "2.0", "id": id.value, "result": ["outcome": ["outcome": "cancelled"]]]
                    : ["jsonrpc": "2.0", "id": id.value, "error": ["code": -32601, "message": "Pre doesn't support \(method)."]]
                if let data = AntigravityACPClient.line(reply) { effects.writes.append((run, data)) }
            }
            return
        }
        guard let id = AgentJSON.int(message, "id") else { return }
        if id == AntigravityACPClient.initializeID {
            initialized = true
            if let error = AgentJSON.dict(message, "error") {
                let failure = AntigravityACPClient.failure(error)
                for turn in turns.values { finish(turn, with: [failure], into: &effects) }
                return
            }
            for turn in turns.values where turn.waiting {
                turn.waiting = false
                effects.writes.append((run, turn.client.openRequest()))
            }
            return
        }
        guard let turn = turns[id / 100] else { return }
        apply(turn.client.receive(line), to: turn, run: run, into: &effects)
    }

    private func apply(_ step: AntigravityACPClient.Step, to turn: Turn, run: ProcessRun, into effects: inout Effects) {
        effects.writes += step.writes.map { (run, $0) }
        if let session = turn.client.sessionID, !session.isEmpty { openSessions.insert(session) }
        if step.closesInput {
            finish(turn, with: step.events, into: &effects)
        } else {
            effects.actions += step.events.map { event in { turn.emit(event) } }
        }
    }

    /// Ends a turn: its last events, then its stream. The process keeps running for other chats.
    private func finish(_ turn: Turn, with events: [AgentEvent], into effects: inout Effects) {
        turns[turn.slot] = nil
        effects.actions += events.map { event in { turn.emit(event) } }
        effects.actions.append(turn.finish)
        scheduleIdleStopIfNeeded()
    }

    private func exited(_ outcome: ProcessOutcome, generation: Int) {
        var effects = Effects()
        lock.withLock {
            guard generation == self.generation else { return }
            run = nil
            initialized = false
            openSessions.removeAll()
            for turn in turns.values.sorted(by: { $0.slot < $1.slot }) {
                finish(turn, with: turn.client.finish(outcome: outcome), into: &effects)
            }
        }
        effects.perform()
    }

    /// With no turn running, stops the process after the idle timeout. Call with the lock held.
    private func scheduleIdleStopIfNeeded() {
        guard turns.isEmpty, run != nil else { return }
        idleToken += 1
        let token = idleToken
        DispatchQueue.global().asyncAfter(deadline: .now() + spec.idleTimeout) { [weak self] in
            guard let self else { return }
            let idle = self.lock.withLock { self.idleToken == token && self.turns.isEmpty }
            if idle { self.shutdown() }
        }
    }
}
