import Foundation
import PreCore
import PreExecution

/// How Pre launches an agent CLI and which protocol it speaks (PLAN › Foundation › Agent framework).
/// Provider differences are data here, so a user-configured agent can later plug in with its own
/// binary and arguments. ACP (Antigravity), Codex `app-server` and Claude stream-json are implemented.
public struct AgentLaunchSpec: Sendable, Equatable {
    public enum WireProtocol: String, Sendable {
        /// Agent Client Protocol: JSON-RPC 2.0 lines on stdio, many sessions per process.
        case acp
        /// `codex app-server`: JSON-RPC 2.0 lines on stdio, many threads per process.
        case codexAppServer
        /// `claude -p` stream-json with the SDK control protocol: one session per process
        /// (`ClaudeSessionPool`); the per-chat options follow `arguments`.
        case claudeStreamJSON
    }

    public var provider: AgentProvider
    public var executable: String
    public var arguments: [String]
    public var wireProtocol: WireProtocol
    /// Host skill roots to expose to the CLI process (e.g. bundled `Skills/` via Codex `skills/extraRoots/set`).
    public var skillFolders: [URL]
    /// Added to the login-shell environment (the window's agent profile: `CLAUDE_CONFIG_DIR`, `CODEX_HOME`…).
    public var environment: [String: String]

    public init(provider: AgentProvider, executable: String, arguments: [String], wireProtocol: WireProtocol,
                skillFolders: [URL] = [], environment: [String: String] = [:]) {
        self.provider = provider
        self.executable = executable.isEmpty ? provider.defaultExecutableName : executable
        self.arguments = arguments
        self.wireProtocol = wireProtocol
        self.skillFolders = skillFolders
        self.environment = environment
    }

    /// `base` with this spec's environment on top.
    public func environment(over base: [String: String]) -> [String: String] {
        base.merging(environment) { $1 }
    }

    /// An environment provider that adds this spec's environment to `base`.
    public func environmentProvider(_ base: @escaping @Sendable () async -> [String: String]) -> @Sendable () async -> [String: String] {
        let extra = environment
        guard !extra.isEmpty else { return base }
        return { await base().merging(extra) { $1 } }
    }

    public static func antigravity(executable: String, skillFolders: [URL] = [],
                                   additionalDirectories: [URL] = [], profile: AgentProfile? = nil) -> AgentLaunchSpec {
        AgentProviderDescriptor.antigravity.launchSpec(executable: executable, skillFolders: skillFolders,
                                                       additionalDirectories: additionalDirectories, profile: profile)!
    }

    public static func claude(executable: String, skillFolders: [URL] = [], profile: AgentProfile? = nil) -> AgentLaunchSpec {
        AgentProviderDescriptor.claude.launchSpec(executable: executable, skillFolders: skillFolders, profile: profile)!
    }

    /// `codex app-server`, with the named config profile (`-c profile=…`) when there is one.
    public static func codex(executable: String, configProfile: String? = nil, skillFolders: [URL] = [],
                             profile: AgentProfile? = nil) -> AgentLaunchSpec {
        AgentProviderDescriptor.codex.launchSpec(executable: executable, configProfile: configProfile,
                                                 skillFolders: skillFolders, profile: profile)!
    }

    /// The spec without skill folders or `--add-dir` reference folders, so changing them
    /// while another chat is mid-turn waits until the process is idle instead of cancelling it.
    public var ignoringDynamicFolders: AgentLaunchSpec {
        var spec = self
        spec.skillFolders = []
        var filtered: [String] = []
        var i = 0
        while i < spec.arguments.count {
            if spec.arguments[i] == "--add-dir", i + 1 < spec.arguments.count {
                i += 2
            } else {
                filtered.append(spec.arguments[i])
                i += 1
            }
        }
        spec.arguments = filtered
        return spec
    }

    static func tomlString(_ value: String) -> String {
        "\"" + value.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }
}

/// What one line from the agent produces for a turn: events for its chat and lines to write back.
public struct AgentClientStep: Sendable {
    public var events: [AgentEvent] = []
    public var writes: [Data] = []
    /// The turn is over.
    public var closesInput = false
    public init() {}
}

/// Default empty per-session state for clients that don't need to persist state across turns.
public struct EmptyAgentSessionState: Sendable, Equatable {
    public init() {}
}

/// The client side of one chat turn in a process that holds many sessions (`AgentConnection`).
/// Each protocol (ACP, Codex app-server) implements it; the connection does the process,
/// routing and lifetime.
public protocol AgentSessionClient: Sendable {
    /// Per-session state carried by `AgentConnection` across turns on the same open session
    /// (e.g. CLI defaults and current config values so switching back to Default/Code restores them).
    associatedtype SessionState: Sendable = EmptyAgentSessionState

    /// The request id of `initialize`, sent once per process.
    static var initializeID: Int { get }
    static func initializeRequest() -> Data
    /// Lines to send once `initialize` succeeds (Codex's `initialized` notification).
    static func afterInitialize() -> [Data]
    /// Lines to send once `initialize` succeeds, with access to the launch spec (e.g. skill roots).
    static func afterInitialize(spec: AgentLaunchSpec) -> [Data]
    /// The failure every waiting turn reports when `initialize` fails.
    static func failure(_ error: [String: Any]) -> AgentEvent
    /// The session (ACP) or thread (Codex) a notification or agent request belongs to.
    static func sessionKey(_ params: [String: Any]) -> String?
    /// The agent's own turn id in a notification (Codex `turnId`), so a stopped turn's late
    /// lines never reach the next turn on the same session. Nil for ACP, whose turns aren't named.
    static func turnKey(_ params: [String: Any]) -> String?
    /// The answer to an agent request for a session with no running turn (or a stopped one).
    static func unroutedReply(method: String, id: Any) -> Data?
    /// Extracts a process-wide rate-limit snapshot from a server notification (for example Codex's
    /// `account/rateLimits/updated`), if this protocol sends one.
    static func processRateLimits(fromNotification method: String, params: [String: Any]) -> AgentRateLimitSnapshot?
    /// Builds a process-wide rate-limit read request (for example Codex's `account/rateLimits/read`),
    /// or nil when the protocol doesn't support on-demand reads.
    static func rateLimitsRequest(id: Int) -> Data?
    /// Parses the `result` object of a `rateLimitsRequest` reply.
    static func parseRateLimitsResponse(_ result: [String: Any]) -> AgentRateLimitSnapshot?
    /// Builds a request listing the skills the CLI loads for `cwd` (Codex `skills/list`), if any.
    static func skillsListRequest(id: Int, cwd: URL) -> Data?
    /// Parses the `result` object of a `skillsListRequest` reply.
    static func parseSkillsListResponse(_ result: [String: Any]) -> [AgentSkill]?

    /// Added to this turn's request ids; the connection gives each turn its own block of 100.
    var idBase: Int { get set }
    var resumeSessionID: String? { get }
    var sessionID: String? { get }
    /// Latest per-session state learned during this turn, saved by `AgentConnection`.
    var sessionState: SessionState? { get }
    /// This turn's id as the agent named it, once known.
    var turnKey: String? { get }
    /// The turn has its final event; after Stop, false while it still needs the agent's lines
    /// (Codex sends `turn/interrupt` only once it knows the turn's id).
    var finished: Bool { get }

    func openRequest() -> Data
    /// True when this turn must re-send `openRequest()` (`thread/resume` / `session/resume`)
    /// instead of continuing the already-open session (e.g. reverting to an unknown CLI default).
    func shouldReopenSession(state: SessionState) -> Bool
    mutating func continueOpenSession() -> AgentClientStep
    mutating func continueOpenSession(state: SessionState?) -> AgentClientStep
    mutating func steer(_ text: String) -> Data?
    mutating func cancel() -> [Data]
    mutating func receive(_ line: String) -> AgentClientStep
    mutating func receiveStderr(_ line: String) -> [AgentEvent]
    mutating func answer(_ id: String, _ decision: AgentApprovalDecision) -> Data?
    mutating func answerUserInput(_ id: String, _ response: AgentUserInputResponse) -> Data?
    mutating func finish(outcome: ProcessOutcome) -> [AgentEvent]
}

public extension AgentSessionClient {
    static func afterInitialize(spec: AgentLaunchSpec) -> [Data] { afterInitialize() }
    static func processRateLimits(fromNotification method: String, params: [String: Any]) -> AgentRateLimitSnapshot? { nil }
    static func rateLimitsRequest(id: Int) -> Data? { nil }
    static func parseRateLimitsResponse(_ result: [String: Any]) -> AgentRateLimitSnapshot? { nil }
    static func skillsListRequest(id: Int, cwd: URL) -> Data? { nil }
    static func parseSkillsListResponse(_ result: [String: Any]) -> [AgentSkill]? { nil }
    func shouldReopenSession(state: SessionState) -> Bool { false }
    mutating func continueOpenSession(state: SessionState?) -> AgentClientStep {
        continueOpenSession()
    }
    mutating func answerUserInput(_ id: String, _ response: AgentUserInputResponse) -> Data? { nil }
}

public extension AgentSessionClient where SessionState == EmptyAgentSessionState {
    var sessionState: EmptyAgentSessionState? { nil }
}

public typealias ACPAgentConnection = AgentConnection<AntigravityACPClient>
public typealias CodexAgentConnection = AgentConnection<CodexAppServerClient>

/// What a window needs from any agent process it keeps: the spec and folder it was made for, and
/// ways to close one session, update its idle timeout, or stop the process.
public protocol AgentProcessConnection: AnyObject, Sendable {
    var spec: AgentLaunchSpec { get }
    var workingDirectory: URL { get }
    func close(session sessionID: String)
    func updateIdleTimeout(_ seconds: TimeInterval?)
    func fetchRateLimits(timeout: TimeInterval) async -> AgentRateLimitSnapshot?
    func shutdown()
}

public extension AgentProcessConnection {
    func close(session sessionID: String) {}
    func updateIdleTimeout(_ seconds: TimeInterval?) {}
    func fetchRateLimits(timeout: TimeInterval = 10) async -> AgentRateLimitSnapshot? { nil }
}

/// One long-lived agent process shared by a window's chats (PLAN step 19d), with one session
/// (Codex: thread) per chat. It starts on the first turn and sends `initialize` once. Each turn
/// opens its chat's session the first time it reaches this process (new, or resumed with the
/// saved ID) and then only prompts. Replies are routed by request id, because each turn gets its
/// own block of 100 ids, and notifications and agent requests are routed by session.
///
/// Stop cancels that session's turn only (`session/cancel`, `turn/interrupt`). If a stopped ACP turn
/// doesn't finish within `cancelGrace`, the connection drops it so follow-ups on that session
/// aren't blocked forever. If the process exits, its running turns fail and the next turn starts a
/// new process, which resumes each chat by its saved ID. The process stops on `shutdown()` (window
/// close and quit), or after `idleTimeout` seconds with no running turns when configured (off by
/// default for shared Codex/Antigravity processes).
public final class AgentConnection<Client: AgentSessionClient>: AgentProcessConnection, @unchecked Sendable {
    public let spec: AgentLaunchSpec
    public let workingDirectory: URL
    private let environment: @Sendable () async -> [String: String]
    private let runner: ProcessRunner
    /// How long a stopped turn may stay detached before being dropped so follow-ups aren't blocked.
    private let cancelGrace: TimeInterval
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
    /// Per-session state carried across turns on open sessions.
    private var sessionStates: [String: Client.SessionState] = [:]
    /// Agent turn ids of turns that are over or stopped; their late lines are dropped.
    private var retiredTurns: Set<String> = []
    private var launches = 0
    /// Optional idle timeout in seconds (nil or <= 0 keeps the process running until shutdown).
    private var idleTimeout: TimeInterval?
    private var idleToken = 0
    private var idleWorkItem: DispatchWorkItem?
    /// Process-level request IDs live above turn slots (`slot * 100 + local`).
    private var nextProcessRequestID = 1_000_000_000
    private var pendingProcessRequests: [Int: PendingProcessRequest] = [:]
    private var rateLimitsHandler: (@Sendable (AgentRateLimitSnapshot) -> Void)?

    private struct PendingProcessRequest {
        let id: Int
        let payload: Data
        var sent: Bool
        let complete: @Sendable (AgentJSONObject?) -> Void
    }

    /// Invoked whenever the server pushes a process-wide rate-limit update or answers a read.
    public var onRateLimits: (@Sendable (AgentRateLimitSnapshot) -> Void)? {
        get { lock.withLock { rateLimitsHandler } }
        set { lock.withLock { rateLimitsHandler = newValue } }
    }

    final class Turn: @unchecked Sendable {
        let slot: Int
        var client: Client
        /// Stopped: its events are dropped, but its lines still reach the client until it's done.
        var detached = false
        let emit: @Sendable (AgentEvent) -> Void
        let finish: @Sendable () -> Void
        /// Waiting for `initialize` before opening its session.
        var waiting: Bool
        /// Waiting for a stopped turn on the same session to wind down before prompting.
        var blocked = false

        init(slot: Int, client: Client, emit: @escaping @Sendable (AgentEvent) -> Void,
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
                runner: ProcessRunner = .shared,
                cancelGrace: TimeInterval = 5,
                idleTimeout: TimeInterval? = nil) {
        self.spec = spec
        self.workingDirectory = workingDirectory
        self.environment = environment
        self.runner = runner
        self.cancelGrace = cancelGrace
        self.idleTimeout = idleTimeout.flatMap { $0 > 0 ? $0 : nil }
    }

    deinit { shutdown() }

    /// Whether the agent process is up.
    public var isRunning: Bool { lock.withLock { run != nil } }
    /// Whether any turn is running, waiting, or winding down after Stop.
    public var hasTurns: Bool { lock.withLock { !turns.isEmpty } }
    /// How many processes this connection has started.
    public var launchCount: Int { lock.withLock { launches } }
    public var processIdentifier: pid_t? { lock.withLock { run?.pid } }

    /// Updates the idle timeout in seconds (nil or <= 0 disables it). Takes effect immediately
    /// without disturbing running turns.
    public func updateIdleTimeout(_ seconds: TimeInterval?) {
        lock.withLock {
            let normalized = seconds.flatMap { $0 > 0 ? $0 : nil }
            guard idleTimeout != normalized else { return }
            idleTimeout = normalized
            if run != nil, turns.isEmpty {
                scheduleIdleTimerIfNeeded()
            } else {
                cancelIdleTimer()
            }
        }
    }

    // MARK: Turns

    /// Starts a turn: launches the process if needed, then opens the chat's session or, if this
    /// process holds it already, prompts it. `emit` gets the turn's events and `finish` runs once.
    public func startTurn(_ client: Client, emit: @escaping @Sendable (AgentEvent) -> Void,
                          finish: @escaping @Sendable () -> Void) -> TurnHandle {
        var effects = Effects()
        let handle: TurnHandle = lock.withLock {
            cancelIdleTimer()
            let slot = nextSlot
            nextSlot += 1
            var client = client
            client.idBase = slot * 100
            let turn = Turn(slot: slot, client: client, emit: emit, finish: finish, waiting: false)
            turns[slot] = turn
            let run = run ?? launch()
            if let session = client.resumeSessionID, openSessions.contains(session) {
                let state = sessionStates[session]
                let reopen = state.map { turn.client.shouldReopenSession(state: $0) } ?? false
                if turns.values.contains(where: { $0.detached && $0.client.sessionID == session }) {
                    // Its prompt would join the stopped one (ACP steering); go once that one ends.
                    turn.blocked = true
                } else if reopen {
                    effects.writes.append((run, turn.client.openRequest()))
                } else {
                    apply(turn.client.continueOpenSession(state: state), to: turn, run: run, into: &effects)
                }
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
            guard handle.generation == generation, let run, let turn = turns[handle.slot], !turn.detached,
                  let line = turn.client.answer(id, decision) else { return false }
            run.writeStdin(line)
            return true
        }
    }

    /// Sends a user-input answer for a running turn; false when it isn't waiting for `id`.
    public func answerUserInput(_ handle: TurnHandle, _ id: String, _ response: AgentUserInputResponse) -> Bool {
        lock.withLock {
            guard handle.generation == generation, let run, let turn = turns[handle.slot], !turn.detached,
                  let line = turn.client.answerUserInput(id, response) else { return false }
            run.writeStdin(line)
            return true
        }
    }

    /// Sends a message typed mid-reply into a running turn; false when the turn can't take it
    /// (not prompted yet, or over), so the chat queues it.
    public func steer(_ handle: TurnHandle, _ text: String) -> Bool {
        lock.withLock {
            guard handle.generation == generation, let run, let turn = turns[handle.slot], !turn.detached,
                  let line = turn.client.steer(text) else { return false }
            run.writeStdin(line)
            return true
        }
    }

    /// Stops one turn without touching other chats: `session/cancel` or `turn/interrupt` for its
    /// session, and cancelled answers for its waiting approvals. Its later output is dropped.
    public func cancel(_ handle: TurnHandle) {
        var effects = Effects()
        lock.withLock {
            guard handle.generation == generation, let turn = turns[handle.slot], !turn.detached else { return }
            if turn.waiting || turn.blocked {
                // Nothing was sent for it yet; nothing to stop.
                turns[handle.slot] = nil
                if turns.isEmpty { scheduleIdleTimerIfNeeded() }
                return
            }
            if let run { effects.writes += turn.client.cancel().map { (run, $0) } }
            if turn.client.finished {
                remove(turn, into: &effects)
            } else {
                turn.detached = true
                // Only ACP turns time out. A Codex turn stopped before its turnId arrives stays
                // detached until `learnTurn` interrupts it, so it never overlaps the next turn.
                if spec.wireProtocol == .acp {
                    let slot = turn.slot
                    let gen = generation
                    let grace = cancelGrace
                    effects.actions.append { [weak self] in
                        DispatchQueue.global().asyncAfter(deadline: .now() + grace) { [weak self] in
                            self?.cancelTimedOut(slot: slot, generation: gen)
                        }
                    }
                }
            }
        }
        effects.perform()
    }

    /// Forgets cached state for a finished or removed chat session so it doesn't accumulate.
    public func close(session sessionID: String) {
        guard !sessionID.isEmpty else { return }
        lock.withLock {
            openSessions.remove(sessionID)
            sessionStates.removeValue(forKey: sessionID)
        }
    }

    /// Sends a process-wide rate-limit read (for example Codex `account/rateLimits/read`),
    /// launching the server if needed, and waits up to `timeout` seconds for its reply.
    public func fetchRateLimits(timeout: TimeInterval = 10) async -> AgentRateLimitSnapshot? {
        let result = await processRequest(timeout: timeout) { Client.rateLimitsRequest(id: $0) }
        guard let snapshot = result.flatMap({ Client.parseRateLimitsResponse($0.value) }) else { return nil }
        lock.withLock { rateLimitsHandler }?(snapshot)
        return snapshot
    }

    /// Lists the skills the CLI itself loads for this process's folder (Codex `skills/list`),
    /// launching the server if needed; nil when the protocol has no such request or it fails.
    public func fetchSkills(timeout: TimeInterval = 10) async -> [AgentSkill]? {
        let folder = workingDirectory
        let result = await processRequest(timeout: timeout) { Client.skillsListRequest(id: $0, cwd: folder) }
        return result.flatMap { Client.parseSkillsListResponse($0.value) }
    }

    /// Sends one process-level request built by `make` (given its request id) and returns the
    /// reply's `result`, or nil on error, timeout, or when `make` returns nil.
    private func processRequest(timeout: TimeInterval, _ make: @escaping (Int) -> Data?) async -> AgentJSONObject? {
        let box = ProcessRequestContinuationBox()
        return await withCheckedContinuation { continuation in
            box.install(continuation)
            var effects = Effects()
            var requestID: Int?
            lock.withLock {
                let id = nextProcessRequestID
                nextProcessRequestID += 1
                guard let payload = make(id) else {
                    effects.actions.append { box.resume(nil) }
                    return
                }
                requestID = id
                cancelIdleTimer()
                let run = self.run ?? launch()
                let sent = initialized
                pendingProcessRequests[id] = PendingProcessRequest(id: id, payload: payload, sent: sent) { result in
                    box.resume(result)
                }
                if sent {
                    effects.writes.append((run, payload))
                }
            }
            effects.perform()
            if let id = requestID {
                DispatchQueue.global().asyncAfter(deadline: .now() + max(1, timeout)) { [weak self] in
                    self?.timeoutProcessRequest(id: id)
                }
            }
        }
    }

    private func timeoutProcessRequest(id: Int) {
        let completion: (@Sendable (AgentJSONObject?) -> Void)? = lock.withLock {
            let pending = pendingProcessRequests.removeValue(forKey: id)
            if turns.isEmpty && pendingProcessRequests.isEmpty { scheduleIdleTimerIfNeeded() }
            return pending?.complete
        }
        completion?(nil)
    }

    /// Ends the process (window close). Running turns end as cancelled.
    public func shutdown() {
        var effects = Effects()
        let run: ProcessRun? = lock.withLock {
            cancelIdleTimer()
            failPendingProcessRequests(into: &effects)
            return self.run
        }
        effects.perform()
        run?.closeStdin()
        run?.cancel()
    }

    private func failPendingProcessRequests(into effects: inout Effects) {
        guard !pendingProcessRequests.isEmpty else { return }
        let pending = pendingProcessRequests.values
        pendingProcessRequests.removeAll()
        for req in pending {
            effects.actions.append { req.complete(nil) }
        }
    }

    // MARK: Process

    /// Cancels any scheduled idle stop. Call with the lock held.
    private func cancelIdleTimer() {
        idleToken += 1
        idleWorkItem?.cancel()
        idleWorkItem = nil
    }

    /// Schedules an idle stop when the process is running with no active or winding-down turns.
    /// Call with the lock held.
    private func scheduleIdleTimerIfNeeded() {
        cancelIdleTimer()
        guard run != nil, turns.isEmpty, pendingProcessRequests.isEmpty,
              let timeout = idleTimeout, timeout > 0 else { return }
        let gen = generation
        let token = idleToken
        let item = DispatchWorkItem { [weak self] in
            self?.idleTimedOut(generation: gen, token: token)
        }
        idleWorkItem = item
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: item)
    }

    private func idleTimedOut(generation: Int, token: Int) {
        let runToStop: ProcessRun? = lock.withLock {
            guard self.generation == generation, idleToken == token,
                  let run, turns.isEmpty else { return nil }
            idleWorkItem = nil
            self.run = nil
            self.generation += 1
            initialized = false
            openSessions.removeAll()
            sessionStates.removeAll()
            retiredTurns.removeAll()
            return run
        }
        runToStop?.closeStdin()
        runToStop?.cancel()
    }

    /// Starts the process with `initialize` as its first line. Call with the lock held.
    private func launch() -> ProcessRun {
        cancelIdleTimer()
        generation += 1
        launches += 1
        initialized = false
        openSessions.removeAll()
        sessionStates.removeAll()
        retiredTurns.removeAll()
        stdout = LineStreamDecoder()
        stderr = LineStreamDecoder()
        let generation = generation
        var request = ProcessRequest(executable: spec.executable, arguments: spec.arguments, workingDirectory: workingDirectory,
                                     stdin: Client.initializeRequest(), terminationGracePeriod: 2)
        request.keepsStdinOpen = true
        let run = runner.startRaw(request, environmentProvider: spec.environmentProvider(environment), onData: { [weak self] stream, chunk in
            self?.received(stream, chunk, generation: generation)
        }, onFinished: { [weak self] outcome in
            self?.exited(outcome, generation: generation)
        })
        self.run = run
        return run
    }

    private func cancelTimedOut(slot: Int, generation: Int) {
        var effects = Effects()
        lock.withLock {
            guard generation == self.generation, let turn = turns[slot], turn.detached else { return }
            remove(turn, into: &effects)
        }
        effects.perform()
    }

    private func received(_ stream: ProcessStream, _ chunk: Data, generation: Int) {
        var effects = Effects()
        lock.withLock {
            guard generation == self.generation, let run else { return }
            if stream == .stderr {
                // Not tied to a session; every running turn shows it (Antigravity rarely writes here).
                for line in stderr.append(chunk) {
                    for turn in turns.values where !turn.detached {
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
            let params = AgentJSON.dict(message, "params") ?? [:]
            if let snapshot = Client.processRateLimits(fromNotification: method, params: params),
               let handler = rateLimitsHandler {
                effects.actions.append { handler(snapshot) }
            }
            let session = Client.sessionKey(params)
            let key = Client.turnKey(params)
            let candidates = turns.values.filter { $0.client.sessionID != nil && $0.client.sessionID == session }
                .sorted { $0.slot < $1.slot }
            let turn: Turn? = if let key {
                // The turn it names; else the oldest turn that hasn't learned its id (a stopped one
                // still waiting for it comes first). Lines of a finished turn go nowhere.
                retiredTurns.contains(key) ? nil
                    : candidates.first { $0.client.turnKey == key } ?? candidates.first { $0.client.turnKey == nil }
            } else {
                // The oldest: a stopped turn gets its last updates before the agent answers its
                // prompt, and the next turn on that session waits for that answer.
                candidates.first
            }
            if let turn, !(turn.detached && message["id"] != nil) {
                apply(turn.client.receive(line), to: turn, run: run, into: &effects)
            } else if let id = message["id"], !(id is NSNull), let data = Client.unroutedReply(method: method, id: id) {
                // A request for a chat that isn't running a turn (or was stopped).
                effects.writes.append((run, data))
            }
            return
        }
        guard let id = AgentJSON.int(message, "id") else { return }
        if id == Client.initializeID {
            if let error = AgentJSON.dict(message, "error") {
                // This process is unusable: fail its turns and stop it, so the next turn relaunches.
                let failure = Client.failure(error)
                for turn in turns.values.sorted(by: { $0.slot < $1.slot }) where !turn.detached {
                    finish(turn, with: [failure], into: &effects)
                }
                turns.removeAll()
                failPendingProcessRequests(into: &effects)
                cancelIdleTimer()
                self.run = nil
                generation += 1
                effects.actions.append { run.closeStdin(); run.cancel() }
                return
            }
            initialized = true
            effects.writes += Client.afterInitialize(spec: spec).map { (run, $0) }
            for id in pendingProcessRequests.keys.sorted() {
                if var req = pendingProcessRequests[id], !req.sent {
                    req.sent = true
                    pendingProcessRequests[id] = req
                    effects.writes.append((run, req.payload))
                }
            }
            for turn in turns.values.sorted(by: { $0.slot < $1.slot }) where turn.waiting {
                turn.waiting = false
                effects.writes.append((run, turn.client.openRequest()))
            }
            return
        }
        if let pending = pendingProcessRequests.removeValue(forKey: id) {
            let result = AgentJSON.dict(message, "result").map(AgentJSONObject.init)
            effects.actions.append { pending.complete(result) }
            if turns.isEmpty && pendingProcessRequests.isEmpty { scheduleIdleTimerIfNeeded() }
            return
        }
        guard id > 0, let turn = turns[id / 100] else { return }
        apply(turn.client.receive(line), to: turn, run: run, into: &effects)
    }

    private func apply(_ step: AgentClientStep, to turn: Turn, run: ProcessRun, into effects: inout Effects) {
        effects.writes += step.writes.map { (run, $0) }
        if let session = turn.client.sessionID, !session.isEmpty {
            openSessions.insert(session)
            if let state = turn.client.sessionState {
                sessionStates[session] = state
            }
        }
        if turn.detached {
            if step.closesInput || turn.client.finished { remove(turn, into: &effects) }
        } else if step.closesInput {
            finish(turn, with: step.events, into: &effects)
        } else {
            effects.actions += step.events.map { event in { turn.emit(event) } }
        }
    }

    /// Ends a turn: its last events, then its stream. The process keeps running for other chats.
    private func finish(_ turn: Turn, with events: [AgentEvent], into effects: inout Effects) {
        remove(turn, into: &effects)
        effects.actions += events.map { event in { turn.emit(event) } }
        effects.actions.append(turn.finish)
    }

    /// Forgets a turn. When it was the last stopped turn on its session, the turns blocked
    /// behind it start.
    private func remove(_ turn: Turn, into effects: inout Effects) {
        turns[turn.slot] = nil
        if let key = turn.client.turnKey { retiredTurns.insert(key) }
        if turn.detached, let session = turn.client.sessionID, let run,
           !turns.values.contains(where: { $0.detached && $0.client.sessionID == session }) {
            for next in turns.values.sorted(by: { $0.slot < $1.slot }) where next.blocked && next.client.resumeSessionID == session {
                next.blocked = false
                let state = sessionStates[session]
                if let state, next.client.shouldReopenSession(state: state) {
                    effects.writes.append((run, next.client.openRequest()))
                } else {
                    apply(next.client.continueOpenSession(state: state), to: next, run: run, into: &effects)
                }
            }
        }
        if turns.isEmpty { scheduleIdleTimerIfNeeded() }
    }

    private func exited(_ outcome: ProcessOutcome, generation: Int) {
        var effects = Effects()
        lock.withLock {
            guard generation == self.generation else { return }
            cancelIdleTimer()
            run = nil
            initialized = false
            openSessions.removeAll()
            sessionStates.removeAll()
            failPendingProcessRequests(into: &effects)
            turns = turns.filter { !$0.value.detached }
            for turn in turns.values.sorted(by: { $0.slot < $1.slot }) where !turn.detached {
                finish(turn, with: turn.client.finish(outcome: outcome), into: &effects)
            }
        }
        effects.perform()
    }
}

/// A decoded JSON object passed across concurrency domains (read-only after decoding).
public struct AgentJSONObject: @unchecked Sendable {
    public let value: [String: Any]
    public init(_ value: [String: Any]) { self.value = value }
}

/// Ensures a `CheckedContinuation` for a process-level request resumes at most once.
private final class ProcessRequestContinuationBox: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<AgentJSONObject?, Never>?
    private var resolved = false
    private var buffered: AgentJSONObject?

    func install(_ continuation: CheckedContinuation<AgentJSONObject?, Never>) {
        let immediate: (CheckedContinuation<AgentJSONObject?, Never>, AgentJSONObject?)? = lock.withLock {
            if resolved {
                return (continuation, buffered)
            }
            self.continuation = continuation
            return nil
        }
        if let (cont, value) = immediate {
            cont.resume(returning: value)
        }
    }

    func resume(_ value: AgentJSONObject?) {
        let cont: CheckedContinuation<AgentJSONObject?, Never>? = lock.withLock {
            guard !resolved else { return nil }
            resolved = true
            buffered = value
            let c = continuation
            continuation = nil
            return c
        }
        cont?.resume(returning: value)
    }
}
