import Foundation
import PreCore
import PreExecution

/// The client side of one Codex turn over `codex app-server` (JSON-RPC 2.0 lines on stdio),
/// checked against the offline schema of codex-cli 0.171.0 (`codex app-server
/// generate-json-schema`) and the live `codex-appserver-approval.jsonl` recording.
///
/// A process gets `initialize`, then the `initialized` notification and (when host skill folders
/// are configured) `skills/extraRoots/set` once. A chat's first turn in the process opens its
/// thread (`thread/start`, or `thread/resume` with the saved thread ID), and every turn sends
/// `turn/start` (with per-turn `sandboxPolicy`, `approvalPolicy`, and any file-backed pinned
/// skills as `SkillUserInput` items so switching modes or settings keeps the same thread). Items
/// stream as notifications routed by `threadId`, and approvals arrive as server requests answered
/// with a decision. `turn/completed` ends the turn. A message typed mid-reply goes out as
/// `turn/steer`, and Stop sends `turn/interrupt`.
public struct CodexAppServerClient: AgentSessionClient {
    /// Per-thread defaults and custom-override tracking across turns on one open thread.
    public struct SessionState: Sendable, Equatable {
        public var defaultModel: String?
        public var defaultEffort: String?
        public var usedCustomModel: Bool
        public var usedCustomEffort: Bool
        public var additionalDirectories: [String]

        public init(defaultModel: String? = nil, defaultEffort: String? = nil,
                    usedCustomModel: Bool = false, usedCustomEffort: Bool = false,
                    additionalDirectories: [String] = []) {
            self.defaultModel = defaultModel
            self.defaultEffort = defaultEffort
            self.usedCustomModel = usedCustomModel
            self.usedCustomEffort = usedCustomEffort
            self.additionalDirectories = additionalDirectories
        }
    }

    /// Process-level request id for `skills/extraRoots/set` (0 is ignored by `AgentConnection`'s turn router).
    public static let extraRootsID = 0
    public static let initializeID = 1
    public static let threadID = 2
    public static let turnID = 3
    public static let interruptID = 4
    /// Steering messages use ids from here up to 99 in the turn's block.
    public static let firstSteerID = 10

    public var workingDirectory: String
    /// Reference folders passed via `developerInstructions` on `thread/start` and `thread/resume`.
    public var additionalDirectories: [String]
    public var resumeSessionID: String?
    public var prompt: String
    public var sandbox: CodexSandboxMode
    public var approvalPolicy: CodexApprovalPolicy
    /// Forces the read-only sandbox (Plan level); approval requests still prompt the user.
    public var readOnly: Bool
    public var model: String?
    public var effort: String?
    /// File-backed pinned skills attached to `turn/start` `input` as `SkillUserInput`.
    public var pinnedSkills: [AgentSkill]
    /// `pre-mcp` for this chat, added to the thread's `config` when it opens.
    public var planServer: PlanMCPLaunch?
    /// Pasted images (`.pre/chats/images/…`), sent on `turn/start` as `localImage` inputs.
    public var imagePaths: [String] = []
    public var idBase = 0

    public private(set) var sessionID: String?
    public private(set) var sessionState: SessionState?
    /// The running turn's id, from the `turn/start` reply or `turn/started`.
    public private(set) var codexTurnID: String?
    public private(set) var finished = false
    /// Stop came before the turn's id was known; interrupt as soon as it is.
    private var interruptPending = false
    private var parser = CodexAppServerEventParser()
    /// Approval requests waiting for an answer, by key, with the id as Codex sent it.
    private var pendingApprovals: [String: PendingApproval] = [:]
    /// `item/tool/requestUserInput` requests waiting for an answer, by key.
    private var pendingUserInputs: [String: AgentJSON.JSONID] = [:]

    struct PendingApproval: Sendable {
        var id: AgentJSON.JSONID
        var method: String
        /// A permissions request's `permissions` (JSON), granted as asked on allow.
        var requested: Data?
        /// The plain-string decisions the request offered (`availableDecisions`), if it listed any.
        var offered: Set<String>?

        func response(_ decision: AgentApprovalDecision) -> Data? {
            let requested = self.requested.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
            return CodexAppServerClient.approvalResponse(method: method, id: id.value, decision: decision, requested: requested, offered: offered)
        }
    }
    private var nextSteerID = firstSteerID
    private var stderrTail: [String] = []
    private var lastError: String?

    public init(workingDirectory: String, additionalDirectories: [String] = [],
                resumeSessionID: String?, prompt: String,
                sandbox: CodexSandboxMode = .workspaceWrite, approvalPolicy: CodexApprovalPolicy = .onRequest,
                readOnly: Bool = false, model: String? = nil, effort: String? = nil,
                pinnedSkills: [AgentSkill] = [], planServer: PlanMCPLaunch? = nil) {
        self.planServer = planServer
        self.workingDirectory = workingDirectory
        self.additionalDirectories = additionalDirectories
        self.resumeSessionID = resumeSessionID?.isEmpty == false ? resumeSessionID : nil
        self.prompt = prompt
        self.sandbox = readOnly ? .readOnly : sandbox
        self.approvalPolicy = approvalPolicy
        self.readOnly = readOnly
        self.model = model
        self.effort = effort
        self.pinnedSkills = pinnedSkills
    }

    // MARK: Process-wide

    public static func initializeRequest() -> Data {
        CodexAppServerCodec.initializeRequest(id: initializeID) ?? Data()
    }

    public static func afterInitialize() -> [Data] {
        [CodexAppServerCodec.initializedNotification()].compactMap { $0 }
    }

    public static func afterInitialize(spec: AgentLaunchSpec) -> [Data] {
        var lines = afterInitialize()
        let roots = spec.skillFolders.map { $0.standardizedFileURL.path }
        if !roots.isEmpty,
           let extraRoots = CodexAppServerCodec.setExtraSkillRootsRequest(id: extraRootsID, roots: roots) {
            lines.append(extraRoots)
        }
        return lines
    }

    public static func failure(_ error: [String: Any]) -> AgentEvent {
        let message = AgentJSON.string(error, "message") ?? "Codex reported an error."
        let kind = classifyCodexError(message, fallback: .protocolError)
        return .failed(kind: kind, message: kind == .missingLogin ? "Codex isn’t signed in. " + message : message)
    }

    /// `threadId`, or `thread.id` on `thread/started`.
    public static func sessionKey(_ params: [String: Any]) -> String? {
        AgentJSON.string(params, "threadId") ?? AgentJSON.dict(params, "thread").flatMap { AgentJSON.string($0, "id") }
    }

    /// `turnId`, or `turn.id` on `turn/started` and `turn/completed`.
    public static func turnKey(_ params: [String: Any]) -> String? {
        AgentJSON.string(params, "turnId") ?? AgentJSON.dict(params, "turn").flatMap { AgentJSON.string($0, "id") }
    }

    public var turnKey: String? { codexTurnID }

    /// Approvals and questions for a thread with no running turn are cancelled; other requests aren't supported.
    public static func unroutedReply(method: String, id: Any) -> Data? {
        if approvalMethods.contains(method) {
            return approvalResponse(method: method, id: id, decision: .cancel, requested: nil)
        }
        if method == userInputMethod {
            return userInputResponse(id: id, response: .cancelled)
        }
        return unsupported(method, id: id)
    }

    public static func processRateLimits(fromNotification method: String, params: [String: Any]) -> AgentRateLimitSnapshot? {
        guard method == "account/rateLimits/updated" else { return nil }
        return AgentRateLimitParser.parseCodexEnvelope(params)
    }

    public static func rateLimitsRequest(id: Int) -> Data? {
        CodexAppServerCodec.readRateLimitsRequest(id: id)
    }

    public static func parseRateLimitsResponse(_ result: [String: Any]) -> AgentRateLimitSnapshot? {
        AgentRateLimitParser.parseCodexEnvelope(result)
    }

    public static func skillsListRequest(id: Int, cwd: URL) -> Data? {
        CodexAppServerCodec.skillsListRequest(id: id, cwd: cwd.path)
    }

    public static func parseSkillsListResponse(_ result: [String: Any]) -> [AgentSkill]? {
        CodexAppServerCodec.parseSkillsList(result)
    }

    static let permissionsMethod = "item/permissions/requestApproval"
    static let userInputMethod = "item/tool/requestUserInput"
    static let approvalMethods: Set<String> = [
        "item/commandExecution/requestApproval", "item/fileChange/requestApproval", permissionsMethod,
    ]

    /// Encodes a `ToolRequestUserInputResponse` (`{"answers": {"<qid>": {"answers": [...]}}}`).
    static func userInputResponse(id: Any, response: AgentUserInputResponse) -> Data? {
        var encoded: [String: Any] = [:]
        if case let .submitted(answers) = response {
            for (qid, values) in answers {
                let cleaned = values
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
                if !cleaned.isEmpty {
                    encoded[qid] = ["answers": cleaned]
                }
            }
        }
        return AgentJSON.encodeLine(["jsonrpc": "2.0", "id": id, "result": ["answers": encoded]])
    }

    /// The answer to an approval request. Commands and file changes take a `decision`. A
    /// permissions request takes the granted profile (`PermissionsRequestApprovalResponse`):
    /// what it asked for on allow, for the turn or the session, and nothing on deny or cancel.
    ///
    /// When the request lists `availableDecisions`, a decision it leaves out falls back to one it
    /// offers: deny to `cancel` (live under `untrusted`, 0.171.0 offered no `decline`), and allow for
    /// the session to `accept`.
    static func approvalResponse(method: String, id: Any, decision: AgentApprovalDecision, requested: [String: Any]?,
                                 offered: Set<String>? = nil) -> Data? {
        let result: [String: Any]
        if method == permissionsMethod {
            switch decision {
            case .approveOnce: result = ["permissions": requested ?? [:], "scope": "turn"]
            case .approveForSession: result = ["permissions": requested ?? [:], "scope": "session"]
            case .deny, .cancel: result = ["permissions": [String: Any]()]
            }
        } else {
            var value: String = switch decision {
            case .approveOnce: "accept"
            case .approveForSession: "acceptForSession"
            case .deny: "decline"
            case .cancel: "cancel"
            }
            if let offered, !offered.contains(value) {
                if value == "decline", offered.contains("cancel") { value = "cancel" }
                if value == "acceptForSession", offered.contains("accept") { value = "accept" }
            }
            result = ["decision": value]
        }
        return AgentJSON.encodeLine(["jsonrpc": "2.0", "id": id, "result": result])
    }

    // MARK: Turn

    /// Developer instructions listing read-only reference folders for Codex, or nil when none exist.
    public static func referenceFoldersInstructions(_ directories: [String]) -> String? {
        guard !directories.isEmpty else { return nil }
        let list = directories.map { "- \($0)" }.joined(separator: "\n")
        return "Additional read-only reference folders open in this workspace:\n\(list)\nYou can read files in these folders when relevant; do not edit them unless asked."
    }

    /// `thread/start`, or `thread/resume` with the saved thread ID.
    public func openRequest() -> Data {
        var params: [String: Any] = ["cwd": workingDirectory, "sandbox": sandbox.rawValue, "approvalPolicy": approvalPolicy.rawValue]
        if let model { params["model"] = model }
        if let instructions = Self.referenceFoldersInstructions(additionalDirectories) {
            params["developerInstructions"] = instructions
        } else if resumeSessionID != nil {
            params["developerInstructions"] = ""
        }
        var config: [String: Any] = planServer?.codexConfig ?? [:]
        // Codex disables `request_user_input` in default mode unless this feature flag is enabled.
        config["features.default_mode_request_user_input"] = true
        params["config"] = config
        if let resumeSessionID {
            params["threadId"] = resumeSessionID
            return request(Self.threadID, "thread/resume", params)
        }
        return request(Self.threadID, "thread/start", params)
    }

    /// Reopen via `thread/resume` when switching back to Default after a custom model/effort
    /// and the CLI's default wasn't observed on an earlier turn, or when reference folders changed.
    public func shouldReopenSession(state: SessionState) -> Bool {
        if model == nil && state.usedCustomModel && state.defaultModel == nil { return true }
        if effort == nil && state.usedCustomEffort && state.defaultEffort == nil { return true }
        if state.additionalDirectories != additionalDirectories { return true }
        return false
    }

    public mutating func continueOpenSession() -> AgentClientStep {
        continueOpenSession(state: nil)
    }

    public mutating func continueOpenSession(state: SessionState?) -> AgentClientStep {
        let thread = resumeSessionID ?? ""
        sessionID = thread
        sessionState = state
        var step = AgentClientStep()
        step.events = [.sessionStarted(sessionID: thread, model: nil, permissionMode: nil)]
        step.writes = [turnStartRequest()]
        return step
    }

    private mutating func turnStartRequest() -> Data {
        var input: [[String: Any]] = [["type": "text", "text": prompt]]
        input += imagePaths.map { ["type": "localImage", "path": $0] }
        for skill in pinnedSkills {
            if let fileURL = skill.fileURL {
                input.append([
                    "type": "skill",
                    "name": skill.name,
                    "path": fileURL.standardizedFileURL.path
                ])
            }
        }
        var params: [String: Any] = [
            "threadId": sessionID ?? "",
            "input": input,
            "approvalPolicy": approvalPolicy.rawValue,
            "sandboxPolicy": ["type": sandbox.appServerPolicyType],
        ]
        var state = sessionState ?? SessionState()
        let effectiveModel = model ?? (state.usedCustomModel ? state.defaultModel : nil)
        let effectiveEffort = effort ?? (state.usedCustomEffort ? state.defaultEffort : nil)
        if let effectiveModel { params["model"] = effectiveModel }
        if let effectiveEffort { params["effort"] = effectiveEffort }
        if model != nil {
            state.usedCustomModel = true
        } else if effectiveModel != nil {
            state.usedCustomModel = false
        }
        if effort != nil {
            state.usedCustomEffort = true
        } else if effectiveEffort != nil {
            state.usedCustomEffort = false
        }
        sessionState = state
        return request(Self.turnID, "turn/start", params)
    }

    /// `turn/steer` into the running turn; nil until Codex has said which turn that is.
    public mutating func steer(_ text: String) -> Data? {
        guard !finished, let sessionID, let codexTurnID, nextSteerID < 100 else { return nil }
        let id = nextSteerID
        nextSteerID += 1
        return request(id, "turn/steer", ["threadId": sessionID, "expectedTurnId": codexTurnID,
                                          "input": [["type": "text", "text": text]]])
    }

    /// Cancels waiting approvals and questions, and interrupts the turn (or waits for its id).
    public mutating func cancel() -> [Data] {
        guard !finished else { return [] }
        var lines = pendingApprovals.values.compactMap { $0.response(.cancel) }
        pendingApprovals.removeAll()
        lines += pendingUserInputs.values.compactMap { Self.userInputResponse(id: $0.value, response: .cancelled) }
        pendingUserInputs.removeAll()
        if let interrupt = interruptRequest() {
            finished = true
            lines.append(interrupt)
        } else {
            interruptPending = true
        }
        return lines
    }

    private func interruptRequest() -> Data? {
        guard let sessionID, let codexTurnID else { return nil }
        return request(Self.interruptID, "turn/interrupt", ["threadId": sessionID, "turnId": codexTurnID])
    }

    public mutating func receive(_ line: String) -> AgentClientStep {
        var step = AgentClientStep()
        guard let message = AgentJSON.parseObject(line) else {
            if !line.trimmingCharacters(in: .whitespaces).isEmpty { step.events.append(.stderr(line)) }
            return step
        }
        if let method = message["method"] as? String {
            let params = AgentJSON.dict(message, "params") ?? [:]
            if let id = message["id"], !(id is NSNull) {
                handleRequest(method, id: id, params: params, line: line, into: &step)
            } else {
                handleNotification(method, params: params, line: line, into: &step)
            }
            return step
        }
        guard let globalID = AgentJSON.int(message, "id") else { return step }
        let id = globalID - idBase
        if let error = AgentJSON.dict(message, "error") {
            switch id {
            case Self.firstSteerID..<100:
                step.events.append(.warning("Codex didn’t take the message sent during the reply: "
                    + (AgentJSON.string(error, "message") ?? "error") + ". Send it again when the reply ends."))
            case Self.interruptID:
                break
            default:
                end(with: [Self.failure(error)], into: &step)
            }
            return step
        }
        let result = AgentJSON.dict(message, "result") ?? [:]
        switch id {
        case Self.threadID:
            let thread = AgentJSON.dict(result, "thread")
            let session = thread.flatMap { AgentJSON.string($0, "id") } ?? resumeSessionID ?? ""
            sessionID = session
            var state = sessionState ?? SessionState()
            if model == nil, let reportedModel = AgentJSON.string(result, "model"), !reportedModel.isEmpty {
                state.defaultModel = reportedModel
                state.usedCustomModel = false
            }
            if effort == nil, let reportedEffort = AgentJSON.string(result, "reasoningEffort"), !reportedEffort.isEmpty {
                state.defaultEffort = reportedEffort
                state.usedCustomEffort = false
            }
            state.additionalDirectories = additionalDirectories
            sessionState = state
            if interruptPending {
                // Stopped before the thread opened: keep the thread for next time, start no turn.
                interruptPending = false
                finished = true
                step.closesInput = true
                return step
            }
            step.events.append(.sessionStarted(sessionID: session, model: AgentJSON.string(result, "model"),
                                               permissionMode: AgentJSON.string(result, "approvalPolicy")))
            step.writes.append(turnStartRequest())
        case Self.turnID:
            if let turn = AgentJSON.dict(result, "turn").flatMap({ AgentJSON.string($0, "id") }) { learnTurn(turn, into: &step) }
        default:
            break
        }
        return step
    }

    private mutating func learnTurn(_ id: String, into step: inout AgentClientStep) {
        guard codexTurnID == nil else { return }
        codexTurnID = id
        if interruptPending, let interrupt = interruptRequest() {
            interruptPending = false
            finished = true
            step.writes.append(interrupt)
            step.closesInput = true
        }
    }

    private mutating func handleNotification(_ method: String, params: [String: Any], line: String, into step: inout AgentClientStep) {
        switch method {
        case "thread/started":
            // The `thread/start` reply already reported the thread.
            return
        case "turn/started":
            if let turn = AgentJSON.dict(params, "turn").flatMap({ AgentJSON.string($0, "id") }) { learnTurn(turn, into: &step) }
        case "error":
            // Retries are worth a line; the final error comes back on `turn/completed`.
            let error = AgentJSON.dict(params, "error") ?? [:]
            let text = AgentJSON.string(error, "message") ?? "Codex reported an error."
            lastError = Self.errorInfo(error) == "unauthorized" ? "unauthorized: " + text : text
            if AgentJSON.bool(params, "willRetry") == true { step.events.append(.warning("Codex is retrying: " + text)) }
            return
        case "turn/completed":
            guard !finished, isThisTurn(params) else { return }
            var events = parser.parseStdoutLine(line)
            if let turn = AgentJSON.dict(params, "turn"), AgentJSON.string(turn, "status") == "failed" {
                let error = AgentJSON.dict(turn, "error") ?? [:]
                let message = AgentJSON.string(error, "message") ?? lastError ?? "Codex turn failed."
                let unauthorized = Self.errorInfo(error) == "unauthorized" || lastError?.hasPrefix("unauthorized") == true
                events = [unauthorized ? .failed(kind: .missingLogin, message: "Codex isn’t signed in. " + message)
                                       : .failed(kind: classifyCodexError(message), message: message)]
            }
            end(with: events, into: &step)
            return
        default:
            break
        }
        guard !finished, isThisTurn(params) else { return }
        step.events += parser.parseStdoutLine(line).filter {
            if case .sessionStarted = $0 { return false }
            return true
        }
    }

    /// False for lines naming another turn (one stopped earlier on this thread).
    private func isThisTurn(_ params: [String: Any]) -> Bool {
        guard let codexTurnID, let other = Self.turnKey(params) else { return true }
        return other == codexTurnID
    }

    private mutating func handleRequest(_ method: String, id: Any, params: [String: Any], line: String, into step: inout AgentClientStep) {
        if method == Self.userInputMethod, !finished {
            guard let jsonID = AgentJSON.jsonID(id) else { return }
            let key = jsonID.key
            pendingUserInputs[key] = jsonID
            step.events += parser.parseStdoutLine(line).map { event in
                guard case var .userInputRequested(request) = event else { return event }
                request.id = key
                return .userInputRequested(request)
            }
            return
        }
        guard Self.approvalMethods.contains(method), !finished else {
            if let reply = finished ? Self.unroutedReply(method: method, id: id) : Self.unsupported(method, id: id) {
                step.writes.append(reply)
            }
            return
        }
        let offered = (params["availableDecisions"] as? [Any]).map { Set($0.compactMap { $0 as? String }) }
        guard let jsonID = AgentJSON.jsonID(id) else { return }
        let key = jsonID.key
        let requested = AgentJSON.dict(params, "permissions").flatMap { try? JSONSerialization.data(withJSONObject: $0) }
        pendingApprovals[key] = PendingApproval(id: jsonID, method: method, requested: requested, offered: offered)
        step.events += parser.parseStdoutLine(line).map { event in
            // The key matches what `answer` looks up, whatever JSON type the id had.
            guard case var .approvalRequested(request) = event else { return event }
            request.id = key
            return .approvalRequested(request)
        }
    }

    public mutating func answer(_ id: String, _ decision: AgentApprovalDecision) -> Data? {
        pendingApprovals.removeValue(forKey: id)?.response(decision)
    }

    public mutating func answerUserInput(_ id: String, _ response: AgentUserInputResponse) -> Data? {
        guard let jsonID = pendingUserInputs.removeValue(forKey: id) else { return nil }
        return Self.userInputResponse(id: jsonID.value, response: response)
    }

    public mutating func receiveStderr(_ line: String) -> [AgentEvent] {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        stderrTail = Array((stderrTail + [trimmed]).suffix(5))
        // Codex logs to stderr freely; keep it for a failure message instead of the transcript.
        return []
    }

    public mutating func finish(outcome: ProcessOutcome) -> [AgentEvent] {
        guard !finished else { return [] }
        finished = true
        if AgentJSON.isCancellationOutcome(outcome) { return [.cancelled(message: nil)] }
        if case let .failedToLaunch(reason) = outcome { return [.failed(kind: .processFailed, message: reason)] }
        let detail = stderrTail.last.map { ": " + $0 } ?? "."
        return [.failed(kind: .processFailed, message: "Codex stopped before finishing the reply" + detail)]
    }

    private mutating func end(with events: [AgentEvent], into step: inout AgentClientStep) {
        finished = true
        pendingApprovals.removeAll()
        pendingUserInputs.removeAll()
        step.closesInput = true
        step.events += events
    }

    // MARK: JSON-RPC

    func request(_ id: Int, _ method: String, _ params: [String: Any]) -> Data {
        AgentJSON.encodeLine(["jsonrpc": "2.0", "id": idBase + id, "method": method, "params": params]) ?? Data()
    }

    static func unsupported(_ method: String, id: Any) -> Data? {
        AgentJSON.encodeLine(["jsonrpc": "2.0", "id": id, "error": ["code": -32601, "message": "Pre doesn't support \(method)."]])
    }

    /// `codexErrorInfo` when it's a plain string (`unauthorized`, `usageLimitExceeded`, …).
    static func errorInfo(_ error: [String: Any]) -> String? { AgentJSON.string(error, "codexErrorInfo") }
}
