import Foundation

/// The client side of one Antigravity turn over the Agent Client Protocol (`agy acp`, JSON-RPC
/// over stdio), verified live against Antigravity CLI 1.5.16.
///
/// A turn is `initialize` → `session/new` (or `session/resume` with the saved session ID) →
/// `session/prompt`. `session/update` notifications become text, tool and edit events, and
/// `session/request_permission` requests become approvals that the chat answers with one of
/// the request's own options. The prompt's response (`stopReason`) ends the turn.
public struct AntigravityACPClient: AgentSessionClient {
    public static let initializeID = 1
    public static let sessionID = 2
    public static let promptID = 3
    public static let modelID = 4
    public static let effortID = 5
    /// Steering prompts sent mid-reply use ids from here up to 99 in the turn's block.
    public static let firstSteerID = 10

    public var workingDirectory: String
    public var resumeSessionID: String?
    public var prompt: String
    /// Read-only profiles decline edits and commands without asking.
    public var readOnly: Bool
    /// Model family and thinking level (`configOptions` `model` / `thought_level`); nil keeps the CLI's.
    public var model: String?
    public var effort: String?
    /// Added to this turn's request ids, so turns sharing one process (`ACPAgentConnection`)
    /// get distinct ids: the connection gives each turn its own block of 100.
    public var idBase = 0

    public private(set) var sessionID: String?
    /// Set once the turn has a final event, so process exit adds nothing.
    public private(set) var finished = false
    /// Stop was sent; waiting for the agent to answer what's in flight.
    private var cancelling = false
    private var pendingPermissions: [String: Permission] = [:]
    private var stderrTail: [String] = []
    private var tools: [String: AgentToolActivity] = [:]
    /// Prompt requests (local ids) sent and not yet answered: the turn's prompt and any steering.
    private var openPrompts: Set<Int> = []
    private var nextSteerID = firstSteerID
    /// How the newest answered prompt ends the turn.
    private var lastPromptEnd: (id: Int, events: [AgentEvent])?

    struct Permission: Sendable {
        /// The request's JSON-RPC id, echoed back as sent (Antigravity uses strings).
        var rawID: JSONID
        var options: [(id: String, kind: String)]
    }

    enum JSONID: Sendable {
        case string(String)
        case number(Int)
        var value: Any { switch self { case let .string(s): s; case let .number(n): n } }
    }

    public init(workingDirectory: String, resumeSessionID: String?, prompt: String, readOnly: Bool = false,
                model: String? = nil, effort: String? = nil) {
        self.model = model
        self.effort = effort
        self.workingDirectory = workingDirectory
        self.resumeSessionID = resumeSessionID?.isEmpty == false ? resumeSessionID : nil
        self.prompt = prompt
        self.readOnly = readOnly
    }

    /// The first line Pre writes.
    public func start() -> Data { Self.initializeRequest() }

    /// `initialize`, once per process.
    public static func initializeRequest() -> Data {
        request(initializeID, "initialize", [
            "protocolVersion": 1,
            "clientCapabilities": ["fs": ["readTextFile": false, "writeTextFile": false], "terminal": false],
            "clientInfo": ["name": "Pre", "version": "1"],
        ])
    }

    /// `session/new`, or `session/resume` with the saved ID, once the process is initialized.
    public func openRequest() -> Data {
        if let resumeSessionID {
            return request(Self.sessionID, "session/resume", ["sessionId": resumeSessionID, "cwd": workingDirectory, "mcpServers": []])
        }
        return request(Self.sessionID, "session/new", ["cwd": workingDirectory, "mcpServers": []])
    }

    /// The start of a turn on a session the process already holds: no open request, straight
    /// to the settings and the prompt.
    public mutating func continueOpenSession() -> Step {
        let session = resumeSessionID ?? ""
        sessionID = session
        var step = Step()
        step.events = [.sessionStarted(sessionID: session, model: nil, permissionMode: nil), .turnStarted(turnID: nil)]
        step.writes = [nextSetup(after: Self.sessionID)]
        return step
    }

    /// A message typed while the reply is running, sent as another `session/prompt` on the same
    /// session. Antigravity's ACP server steers the running turn with it: the agent reads it after
    /// its current step (agy changelog). Nil when the turn can't take it yet (its prompt isn't
    /// out) or anymore, so the chat queues it instead.
    public mutating func steer(_ text: String) -> Data? {
        guard !finished, !cancelling, !openPrompts.isEmpty, let sessionID, nextSteerID < 100 else { return nil }
        let id = nextSteerID
        nextSteerID += 1
        openPrompts.insert(id)
        return request(id, "session/prompt", ["sessionId": sessionID, "prompt": [["type": "text", "text": text]]])
    }

    /// Stopping the turn: `session/cancel`, and a cancelled outcome for each approval still
    /// waiting, as ACP asks of the client. The turn isn't finished until its prompt is answered
    /// (`cancelled`), because ACP sends the prompt's last updates before that answer; until then
    /// the connection keeps it, so those updates can't reach the chat's next turn. Stopped before
    /// the prompt went out, it sends nothing more and ends with the next reply.
    public mutating func cancel() -> [Data] {
        guard !finished, !cancelling else { return [] }
        cancelling = true
        var lines = pendingPermissions.values.compactMap { Self.permissionResponse($0, .cancel) }
        pendingPermissions.removeAll()
        if let sessionID, let line = Self.line(["jsonrpc": "2.0", "method": "session/cancel", "params": ["sessionId": sessionID]]) {
            lines.append(line)
        }
        return lines
    }

    public typealias Step = AgentClientStep

    public static func afterInitialize() -> [Data] { [] }

    public static func sessionKey(_ params: [String: Any]) -> String? { AgentJSON.string(params, "sessionId") }

    /// ACP turns have no id of their own.
    public static func turnKey(_ params: [String: Any]) -> String? { nil }
    public var turnKey: String? { nil }

    /// A permission request for a session with no running turn is cancelled; other requests
    /// aren't supported.
    public static func unroutedReply(method: String, id: Any) -> Data? {
        line(method == "session/request_permission"
            ? ["jsonrpc": "2.0", "id": id, "result": ["outcome": ["outcome": "cancelled"]]]
            : ["jsonrpc": "2.0", "id": id, "error": ["code": -32601, "message": "Pre doesn't support \(method)."]])
    }

    public mutating func receive(_ line: String) -> Step {
        var step = receiveLine(line)
        if cancelling, !finished, !step.writes.isEmpty {
            // A setup reply after Stop: send no further setting or prompt.
            step.writes.removeAll()
            openPrompts.remove(Self.promptID)
            finished = true
            step.closesInput = true
        }
        return step
    }

    private mutating func receiveLine(_ line: String) -> Step {
        var step = Step()
        guard let message = AgentJSON.parseObject(line) else {
            if !line.trimmingCharacters(in: .whitespaces).isEmpty { step.events.append(.stderr(line)) }
            return step
        }
        if let method = message["method"] as? String {
            if let id = Self.jsonID(message["id"]) {
                handleRequest(method, id: id, params: AgentJSON.dict(message, "params") ?? [:], into: &step)
            } else if method == "session/update", let update = AgentJSON.dict(AgentJSON.dict(message, "params") ?? [:], "update") {
                step.events += handleUpdate(update)
            }
            return step
        }
        guard let globalID = AgentJSON.int(message, "id") else { return step }
        let id = globalID - idBase
        if let error = AgentJSON.dict(message, "error"), id == Self.modelID || id == Self.effortID {
            // A setting the CLI refuses doesn't stop the turn; it runs with the CLI's own choice.
            let what = id == Self.modelID ? "model “\(model ?? "")”" : "thinking level “\(effort ?? "")”"
            step.events.append(.warning("Antigravity didn’t accept the \(what): " + (AgentJSON.string(error, "message") ?? "error") + "."))
            step.writes.append(nextSetup(after: id))
            return step
        }
        if let error = AgentJSON.dict(message, "error"), id >= Self.firstSteerID, openPrompts.remove(id) != nil {
            // A refused steering message leaves the running reply alone.
            step.events.append(.warning("Antigravity didn’t take the message sent during the reply: "
                + (AgentJSON.string(error, "message") ?? "error") + ". Send it again when the reply ends."))
            if openPrompts.isEmpty { endTurn(into: &step) }
            return step
        }
        if let error = AgentJSON.dict(message, "error") {
            finished = true
            step.closesInput = true
            step.events.append(Self.failure(error))
            return step
        }
        let result = AgentJSON.dict(message, "result") ?? [:]
        switch id {
        case Self.initializeID:
            step.writes.append(openRequest())
        case Self.sessionID:
            let session = AgentJSON.string(result, "sessionId") ?? resumeSessionID ?? ""
            sessionID = session
            let model = AgentJSON.dict(result, "models").flatMap { AgentJSON.string($0, "currentModelId") }
            let mode = AgentJSON.dict(result, "modes").flatMap { AgentJSON.string($0, "currentModeId") }
            step.events += [.sessionStarted(sessionID: session, model: model, permissionMode: mode), .turnStarted(turnID: nil)]
            let models = Self.models(in: result)
            if !models.isEmpty { step.events.append(.modelsReported(models)) }
            step.writes.append(nextSetup(after: Self.sessionID))
        case Self.modelID, Self.effortID:
            step.writes.append(nextSetup(after: id))
        case Self.promptID, Self.firstSteerID..<100:
            guard openPrompts.remove(id) != nil else { break }
            if id >= (lastPromptEnd?.id ?? 0) { lastPromptEnd = (id, Self.completion(result)) }
            // With steering, the turn ends when every prompt sent in it has its answer.
            if openPrompts.isEmpty { endTurn(into: &step) }
        default:
            break
        }
        return step
    }

    private mutating func endTurn(into step: inout Step) {
        finished = true
        step.closesInput = true
        step.events += lastPromptEnd?.events ?? Self.completion([:])
    }

    /// The next request after `id`: the model, then the thinking level, then the prompt.
    private mutating func nextSetup(after id: Int) -> Data {
        let session = sessionID ?? ""
        if id == Self.sessionID, let model {
            return request(Self.modelID, "session/set_config_option", ["sessionId": session, "configId": "model", "value": model])
        }
        if id < Self.effortID, id != Self.promptID, let effort {
            return request(Self.effortID, "session/set_config_option", ["sessionId": session, "configId": "thought_level", "value": effort])
        }
        openPrompts.insert(Self.promptID)
        return request(Self.promptID, "session/prompt", ["sessionId": session, "prompt": [["type": "text", "text": prompt]]])
    }

    /// The model families in `configOptions`, each with the thinking levels its `availableModels`
    /// entries offer (`gemini-4-neon-high` → Gemini 4 Neon, high), after the CLI's default.
    public static func models(in result: [String: Any]) -> [AgentModelOption] {
        let options = (AgentJSON.array(result, "configOptions") ?? []).compactMap { $0 as? [String: Any] }
        guard let model = options.first(where: { AgentJSON.string($0, "id") == "model" }) else { return [] }
        let levels = options.first { AgentJSON.string($0, "id") == "thought_level" }
            .map { (AgentJSON.array($0, "options") ?? []).compactMap { ($0 as? [String: Any]).flatMap { AgentJSON.string($0, "value") } } } ?? []
        let ids = (AgentJSON.dict(result, "models").flatMap { AgentJSON.array($0, "availableModels") } ?? [])
            .compactMap { ($0 as? [String: Any]).flatMap { AgentJSON.string($0, "modelId") } }
        let families = (AgentJSON.array(model, "options") ?? []).compactMap { $0 as? [String: Any] }.compactMap { option -> AgentModelOption? in
            guard let value = AgentJSON.string(option, "value") else { return nil }
            let efforts = levels.filter { ids.contains(value + "-" + $0) }
            return AgentModelOption(value: value, displayName: AgentJSON.string(option, "name") ?? value, effortLevels: efforts)
        }
        return families.isEmpty ? [] : AgentModelOption.builtInModels(for: .antigravity) + families
    }

    public mutating func receiveStderr(_ line: String) -> [AgentEvent] {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        stderrTail = Array((stderrTail + [trimmed]).suffix(5))
        return [.stderr(trimmed)]
    }

    /// The line answering approval `id`, or nil when it isn't pending.
    public mutating func answer(_ id: String, _ decision: AgentApprovalDecision) -> Data? {
        guard let permission = pendingPermissions.removeValue(forKey: id) else { return nil }
        return Self.permissionResponse(permission, decision)
    }

    public mutating func finish(outcome: ProcessOutcome) -> [AgentEvent] {
        guard !finished else { return [] }
        finished = true
        if AgentJSON.isCancellationOutcome(outcome) { return [.cancelled(message: nil)] }
        if case let .failedToLaunch(reason) = outcome { return [.failed(kind: .processFailed, message: reason)] }
        let detail = stderrTail.last.map { ": " + $0 } ?? "."
        return [.failed(kind: .processFailed, message: "Antigravity stopped before finishing the reply" + detail)]
    }

    // MARK: Requests from the agent

    private mutating func handleRequest(_ method: String, id: JSONID, params: [String: Any], into step: inout Step) {
        guard method == "session/request_permission" else {
            // Pre offers no file system, terminal or question methods.
            if let line = Self.line(["jsonrpc": "2.0", "id": id.value,
                                     "error": ["code": -32601, "message": "Pre doesn't support \(method)."]]) {
                step.writes.append(line)
            }
            return
        }
        let call = AgentJSON.dict(params, "toolCall") ?? [:]
        let options = (AgentJSON.array(params, "options") ?? []).compactMap { $0 as? [String: Any] }.compactMap { option -> (id: String, kind: String)? in
            guard let id = AgentJSON.string(option, "optionId") else { return nil }
            return (id, AgentJSON.string(option, "kind") ?? "")
        }
        let permission = Permission(rawID: id, options: options)
        let key = Self.key(id)
        let kind = AgentJSON.string(call, "kind") ?? ""
        let summary = summary(of: call)
        let name = AgentJSON.string(call, "name") ?? kind
        if readOnly, ["edit", "delete", "move", "execute"].contains(kind) {
            if let line = Self.permissionResponse(permission, .deny) { step.writes.append(line) }
            step.events.append(.permissionDenied(AgentPermissionDenial(toolName: name, toolUseID: AgentJSON.string(call, "toolCallId"),
                                                                       summary: summary)))
            return
        }
        pendingPermissions[key] = permission
        let approvalKind: AgentApprovalKind = switch kind {
        case "execute": .command
        case "edit", "delete", "move": .fileEdit
        default: .tool
        }
        step.events.append(.approvalRequested(AgentApprovalRequest(
            id: key, kind: approvalKind, toolName: name, summary: summary, detail: detail(of: call).flatMap { $0 == summary ? nil : $0 },
            allowsSessionGrant: options.contains { $0.kind == "allow_always" })))
    }

    static func permissionResponse(_ permission: Permission, _ decision: AgentApprovalDecision) -> Data? {
        func option(_ kinds: [String]) -> String? {
            kinds.lazy.compactMap { kind in permission.options.first { $0.kind == kind }?.id }.first
        }
        let chosen: String? = switch decision {
        case .approveOnce: option(["allow_once", "allow_always"])
        case .approveForSession: option(["allow_always", "allow_once"])
        case .deny: option(["reject_once", "reject_always"])
        case .cancel: nil
        }
        let outcome: [String: Any] = chosen.map { ["outcome": "selected", "optionId": $0] } ?? ["outcome": "cancelled"]
        return line(["jsonrpc": "2.0", "id": permission.rawID.value, "result": ["outcome": outcome]])
    }

    // MARK: Session updates

    private mutating func handleUpdate(_ update: [String: Any]) -> [AgentEvent] {
        switch AgentJSON.string(update, "sessionUpdate") {
        case "agent_message_chunk":
            guard let content = AgentJSON.dict(update, "content"), AgentJSON.string(content, "type") == "text",
                  let text = AgentJSON.string(content, "text"), !text.isEmpty else { return [] }
            return [.assistantTextDelta(messageID: nil, text: text)]
        case "tool_call":
            return toolEvents(update, isNew: true)
        case "tool_call_update":
            return toolEvents(update, isNew: false)
        default:
            // Thoughts, usage, titles, commands and modes aren't shown yet.
            return []
        }
    }

    private mutating func toolEvents(_ update: [String: Any], isNew: Bool) -> [AgentEvent] {
        guard let id = AgentJSON.string(update, "toolCallId") else { return [] }
        let status = AgentJSON.string(update, "status")
        var tool = tools[id] ?? AgentToolActivity(id: id, name: AgentJSON.string(update, "name") ?? AgentJSON.string(update, "kind") ?? "tool",
                                                  summary: summary(of: update), status: .running)
        let known = tools[id] != nil
        switch status {
        case "completed", "failed":
            tool.status = status == "completed" ? .completed : .failed
            tool.isError = status == "failed"
            if let output = AgentJSON.dict(update, "rawOutput") {
                tool.output = AgentJSON.string(output, "output")
                tool.exitCode = AgentJSON.int(output, "exit_code")
            }
            tools[id] = nil
            var events: [AgentEvent] = known ? [] : [.toolStarted(AgentToolActivity(id: id, name: tool.name, summary: tool.summary, status: .running))]
            events.append(.toolCompleted(tool))
            if status == "completed" {
                let edits = Self.edits(in: update)
                if !edits.isEmpty { events.append(.fileEdited(edits)) }
            }
            return events
        default:
            guard !known else { return [] }
            tools[id] = tool
            return isNew || status == "in_progress" || status == "pending" ? [.toolStarted(tool)] : []
        }
    }

    /// Edits a completed edit tool reports as `diff` content.
    static func edits(in update: [String: Any]) -> [AgentFileEdit] {
        let kind = AgentJSON.string(update, "kind")
        return (AgentJSON.array(update, "content") ?? []).compactMap { $0 as? [String: Any] }.compactMap { item in
            guard AgentJSON.string(item, "type") == "diff", let path = AgentJSON.string(item, "path") else { return nil }
            let editKind: AgentFileEditKind = kind == "delete" ? .delete : (item["oldText"] is String ? .update : .create)
            return AgentFileEdit(path: path, kind: editKind)
        }
    }

    /// The file path for file tools, else the CLI's title (the command for shell tools).
    private func summary(of call: [String: Any]) -> String {
        let kind = AgentJSON.string(call, "kind")
        if ["edit", "delete", "move", "read"].contains(kind),
           let path = (AgentJSON.array(call, "locations")?.first as? [String: Any]).flatMap({ AgentJSON.string($0, "path") }) {
            return path
        }
        return AgentJSON.string(call, "title") ?? AgentJSON.string(call, "name") ?? "tool"
    }

    private func detail(of call: [String: Any]) -> String? {
        if let input = AgentJSON.dict(call, "rawInput"), let command = AgentJSON.string(input, "CommandLine") { return command }
        let diff = (AgentJSON.array(call, "content") ?? []).compactMap { $0 as? [String: Any] }.first { AgentJSON.string($0, "type") == "diff" }
        return diff.flatMap { AgentJSON.string($0, "newText") }.map { String($0.prefix(2000)) }
    }

    // MARK: Responses

    static func completion(_ result: [String: Any]) -> [AgentEvent] {
        let usage = AgentJSON.dict(result, "usage").map {
            AgentUsage(inputTokens: AgentJSON.int($0, "inputTokens") ?? 0, outputTokens: AgentJSON.int($0, "outputTokens") ?? 0,
                       cachedInputTokens: AgentJSON.int($0, "cachedReadTokens") ?? 0)
        }
        switch AgentJSON.string(result, "stopReason") {
        case "cancelled":
            return [.cancelled(message: nil)]
        case "refusal":
            return [.failed(kind: .other, message: "Antigravity declined to continue this request.")]
        case "max_tokens", "max_turn_requests":
            return [.warning("Antigravity stopped at its length limit."), .turnCompleted(summary: nil, usage: usage)]
        default:
            return [.turnCompleted(summary: nil, usage: usage)]
        }
    }

    public static func failure(_ error: [String: Any]) -> AgentEvent {
        let message = AgentJSON.string(error, "message") ?? "Antigravity reported an error."
        let lowered = message.lowercased()
        if AgentJSON.int(error, "code") == -32000 || lowered.contains("auth") || lowered.contains("log in") || lowered.contains("sign in") {
            return .failed(kind: .missingLogin, message: "Antigravity isn’t signed in. " + message)
        }
        return .failed(kind: .protocolError, message: message)
    }

    // MARK: JSON-RPC

    /// A request with this turn's id for local `id`.
    func request(_ id: Int, _ method: String, _ params: [String: Any]) -> Data {
        Self.request(idBase + id, method, params)
    }

    static func request(_ id: Int, _ method: String, _ params: [String: Any]) -> Data {
        line(["jsonrpc": "2.0", "id": id, "method": method, "params": params]) ?? Data()
    }

    static func line(_ object: [String: Any]) -> Data? {
        guard JSONSerialization.isValidJSONObject(object),
              var data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes]) else { return nil }
        data.append(0x0A)
        return data
    }

    static func jsonID(_ value: Any?) -> JSONID? {
        if let s = value as? String { return .string(s) }
        if let n = value as? Int { return .number(n) }
        return nil
    }

    static func key(_ id: JSONID) -> String {
        switch id { case let .string(s): s; case let .number(n): String(n) }
    }
}

/// Chat with the installed Antigravity CLI (PLAN steps 19b and 19d) through `agy acp`. The
/// window's chats share one long-lived process (`ACPAgentConnection`) with one ACP session per
/// chat. A chat's first turn in that process opens its session (new, or resumed by saved ID), and
/// later turns prompt it directly.
public struct AntigravityChatAdapter: ChatAdapter {
    public let provider = ChatProvider.antigravity
    public let connection: ACPAgentConnection

    public init(connection: ACPAgentConnection) {
        self.connection = connection
    }

    /// An adapter with its own connection, for tests and one-off use.
    public init(executable: String = "agy", workingDirectory: URL,
                environment: @escaping @Sendable () async -> [String: String] = { ProcessInfo.processInfo.environment },
                runner: ProcessRunner = .shared) {
        connection = ACPAgentConnection(spec: .antigravity(executable: executable), workingDirectory: workingDirectory,
                                        environment: environment, runner: runner)
    }

    public var executable: String { connection.spec.executable }
    public var workingDirectory: URL { connection.workingDirectory }

    public func availability() -> InterfaceModelAvailability {
        .available(variant: "Antigravity", contextSize: 1_000_000)
    }

    public func client(for request: ChatTurnRequest) -> AntigravityACPClient {
        AntigravityACPClient(workingDirectory: workingDirectory.standardizedFileURL.path, resumeSessionID: request.resumeSessionID,
                             prompt: AgentPromptBuilder.prompt(for: request), readOnly: request.profile?.autonomy == .readOnly,
                             model: AgentModelChoice.resolve(chat: request.model, profile: request.profile?.model, setting: nil),
                             effort: AgentModelChoice.resolve(chat: request.effort, profile: request.profile?.effort, setting: nil))
    }

    public func stream(_ request: ChatTurnRequest) -> AsyncStream<AgentEvent> {
        stream(request, control: ChatTurnControl())
    }

    public func stream(_ request: ChatTurnRequest, control: ChatTurnControl) -> AsyncStream<AgentEvent> {
        let client = client(for: request)
        let connection = connection
        let executable = executable
        // Antigravity reports paths both as given and resolved (`/private/tmp/…`).
        let folders = Set([workingDirectory.standardizedFileURL.path, workingDirectory.resolvingSymlinksInPath().path].map { $0 + "/" })
        return AsyncStream { continuation in
            let turn = connection.startTurn(client, emit: { event in
                if case let .failed(.processFailed, message) = event, message.hasPrefix("Executable not found") {
                    continuation.yield(.failed(kind: .missingExecutable, message: Self.missingExecutableMessage(executable)))
                } else {
                    continuation.yield(ClaudeChatAdapter.relativize(event, to: folders, executable: executable))
                }
            }, finish: {
                control.onAnswer(nil)
                control.onSteer(nil)
                continuation.finish()
            })
            control.onAnswer { id, decision in
                guard connection.answer(turn, id, decision) else { return false }
                continuation.yield(.approvalResolved(id: id))
                return true
            }
            control.onSteer { draft in
                // The session already has the instructions and history; send the text and its context.
                let text = AgentPromptBuilder.prompt(for: ChatTurnRequest(history: [], message: draft, resumeSessionID: "steer"))
                return connection.steer(turn, text)
            }
            continuation.onTermination = { _ in
                control.onAnswer(nil)
                control.onSteer(nil)
                connection.cancel(turn)
            }
        }
    }

    public static func missingExecutableMessage(_ executable: String) -> String {
        "Antigravity isn’t installed, or “\(executable)” isn’t on your PATH. Install the Antigravity CLI, "
            + "or set Settings › Agents › Antigravity Binary."
    }
}

final class LockedClient: @unchecked Sendable {
    private var client: AntigravityACPClient
    private let lock = NSLock()
    init(_ client: AntigravityACPClient) { self.client = client }
    func with<T>(_ body: (inout AntigravityACPClient) -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body(&client)
    }
}

final class LockedLines: @unchecked Sendable {
    private var decoder = LineStreamDecoder()
    private let lock = NSLock()
    func append(_ chunk: Data) -> [String] {
        lock.lock()
        defer { lock.unlock() }
        return decoder.append(chunk)
    }
}
