import Foundation
import PreCore
import PreExecution

/// The client side of one Antigravity turn over the Agent Client Protocol (`agy acp`, JSON-RPC
/// over stdio), verified live against Antigravity CLI 1.5.16–1.5.18.
///
/// A turn is `initialize` → `session/new` (or `session/resume` with the saved session ID) →
/// optional `session/set_config_option` (`model`, `thought_level`, `mode`) → `session/prompt`.
/// `session/update` notifications become text, tool and edit events, and
/// `session/request_permission` requests become approvals that the chat answers with one of
/// the request's own options. The prompt's response (`stopReason`) ends the turn.
public struct AntigravityACPClient: AgentSessionClient {
    /// Per-session defaults and current config option values tracked across turns on one open session.
    public struct SessionState: Sendable, Equatable {
        public var defaultModel: String?
        public var defaultEffort: String?
        public var defaultMode: String?
        public var currentModel: String?
        public var currentEffort: String?
        public var currentMode: String?

        public init(defaultModel: String? = nil, defaultEffort: String? = nil, defaultMode: String? = nil,
                    currentModel: String? = nil, currentEffort: String? = nil, currentMode: String? = nil) {
            self.defaultModel = defaultModel
            self.defaultEffort = defaultEffort
            self.defaultMode = defaultMode
            self.currentModel = currentModel
            self.currentEffort = currentEffort
            self.currentMode = currentMode
        }
    }

    public static let initializeID = 1
    public static let sessionID = 2
    public static let promptID = 3
    public static let modelID = 4
    public static let effortID = 5
    public static let modeID = 6
    /// Steering prompts sent mid-reply use ids from here up to 99 in the turn's block.
    public static let firstSteerID = 10

    public var workingDirectory: String
    public var resumeSessionID: String?
    public var prompt: String
    /// Permission level mapped to ACP `mode` (`plan`, `default`, `accept-edits`, `auto`).
    /// `.plan` requires confirmed `plan` mode, auto-allows read-only commands, and prompts for edits or other commands.
    public var permission: AgentPermissionLevel
    public var isPlan: Bool { permission.isPlan }
    /// Model family and thinking level (`configOptions` `model` / `thought_level`); nil keeps/restores the CLI's default.
    public var model: String?
    public var effort: String?
    /// `pre-mcp` for this chat, listed in the session's `mcpServers`.
    public var planServer: PlanMCPLaunch?
    /// Pasted images, sent as ACP `image` blocks after the prompt text (agy reports
    /// `promptCapabilities.image: true` in every recorded `initialize`).
    public var images: [ChatImages.Payload] = []
    /// Added to this turn's request ids, so turns sharing one process (`ACPAgentConnection`)
    /// get distinct ids: the connection gives each turn its own block of 100.
    public var idBase = 0

    public private(set) var sessionID: String?
    public private(set) var sessionState: SessionState?
    /// Set once the turn has a final event, so process exit adds nothing.
    public private(set) var finished = false
    /// Stop was sent; waiting for the agent to answer what's in flight.
    private var cancelling = false
    private var pendingPermissions: [String: Permission] = [:]
    private var pendingElicitations: [String: PendingElicitation] = [:]
    private var stderrTail: [String] = []
    private var tools: [String: AgentToolActivity] = [:]
    /// Value sent in the currently in-flight `session/set_config_option` request.
    private var pendingConfigValue: String?
    /// Prompt requests (local ids) sent and not yet answered: the turn's prompt and any steering.
    private var openPrompts: Set<Int> = []
    private var nextSteerID = firstSteerID
    /// How the newest answered prompt ends the turn.
    private var lastPromptEnd: (id: Int, events: [AgentEvent])?

    struct Permission: Sendable {
        /// The request's JSON-RPC id, echoed back as sent (Antigravity uses strings).
        var rawID: AgentJSON.JSONID
        var options: [(id: String, kind: String)]
    }

    struct PendingElicitation: Sendable {
        var rawID: AgentJSON.JSONID
        /// JSON Schema property name -> `"string"|"array"|"boolean"|"number"|"integer"`.
        var fieldTypes: [String: String]
    }

    public init(workingDirectory: String, resumeSessionID: String?, prompt: String,
                permission: AgentPermissionLevel = .ask,
                model: String? = nil, effort: String? = nil, planServer: PlanMCPLaunch? = nil) {
        self.planServer = planServer
        self.model = model
        self.effort = effort
        self.workingDirectory = workingDirectory
        self.resumeSessionID = resumeSessionID?.isEmpty == false ? resumeSessionID : nil
        self.prompt = prompt
        self.permission = permission
    }

    /// The first line Pre writes.
    public func start() -> Data { Self.initializeRequest() }

    /// `initialize`, once per process.
    public static func initializeRequest() -> Data {
        request(initializeID, "initialize", [
            "protocolVersion": 1,
            "clientCapabilities": [
                "fs": ["readTextFile": false, "writeTextFile": false],
                "terminal": false,
                "elicitation": ["form": [String: Any]()]
            ],
            "clientInfo": ["name": "Pre", "version": "1"],
        ])
    }

    private var mcpServers: [[String: Any]] { planServer.map { [$0.acpServer] } ?? [] }

    /// `session/new`, or `session/resume` with the saved ID, once the process is initialized.
    public func openRequest() -> Data {
        if let resumeSessionID {
            return request(Self.sessionID, "session/resume", ["sessionId": resumeSessionID, "cwd": workingDirectory, "mcpServers": mcpServers])
        }
        return request(Self.sessionID, "session/new", ["cwd": workingDirectory, "mcpServers": mcpServers])
    }

    /// The start of a turn on a session the process already holds: no open request, straight
    /// to any changed settings and the prompt.
    public mutating func continueOpenSession() -> Step {
        continueOpenSession(state: nil)
    }

    public mutating func continueOpenSession(state: SessionState?) -> Step {
        let session = resumeSessionID ?? ""
        sessionID = session
        sessionState = state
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
        lines += pendingElicitations.values.compactMap { Self.elicitationResponse($0, .cancelled) }
        pendingElicitations.removeAll()
        if let sessionID, let line = AgentJSON.encodeLine(["jsonrpc": "2.0", "method": "session/cancel", "params": ["sessionId": sessionID]]) {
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

    /// A permission or elicitation request for a session with no running turn is cancelled;
    /// other requests aren't supported.
    public static func unroutedReply(method: String, id: Any) -> Data? {
        if method == "session/request_permission" {
            return AgentJSON.encodeLine(["jsonrpc": "2.0", "id": id, "result": ["outcome": ["outcome": "cancelled"]]])
        }
        if method == "elicitation/create" {
            return AgentJSON.encodeLine(["jsonrpc": "2.0", "id": id, "result": ["action": "cancel"]])
        }
        return AgentJSON.encodeLine(["jsonrpc": "2.0", "id": id, "error": ["code": -32601, "message": "Pre doesn't support \(method)."]])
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
            if let id = AgentJSON.jsonID(message["id"]) {
                handleRequest(method, id: id, params: AgentJSON.dict(message, "params") ?? [:], into: &step)
            } else if method == "session/update", let update = AgentJSON.dict(AgentJSON.dict(message, "params") ?? [:], "update") {
                step.events += handleUpdate(update)
            }
            return step
        }
        guard let globalID = AgentJSON.int(message, "id") else { return step }
        let id = globalID - idBase
        if let error = AgentJSON.dict(message, "error"),
           id == Self.modelID || id == Self.effortID || id == Self.modeID {
            // A setting the CLI refuses doesn't stop the turn; it runs with the CLI's own choice.
            let what = id == Self.modelID ? "model “\(pendingConfigValue ?? model ?? "")”"
                : id == Self.effortID ? "thinking level “\(pendingConfigValue ?? effort ?? "")”"
                : "mode “\(pendingConfigValue ?? "")”"
            if id == Self.modeID && isPlan {
                return unconfirmedPlanMode()
            }
            pendingConfigValue = nil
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
            // A resumed session reports its current config (maybe Plan from an earlier turn), not its defaults.
            updateSessionState(from: result, isInitial: resumeSessionID == nil)
            let model = AgentJSON.dict(result, "models").flatMap { AgentJSON.string($0, "currentModelId") }
            let mode = AgentJSON.dict(result, "modes").flatMap { AgentJSON.string($0, "currentModeId") }
            step.events += [.sessionStarted(sessionID: session, model: model, permissionMode: mode), .turnStarted(turnID: nil)]
            let models = Self.models(in: result)
            if !models.isEmpty { step.events.append(.modelsReported(models)) }
            step.writes.append(nextSetup(after: Self.sessionID))
        case Self.modelID:
            if let value = pendingConfigValue {
                var state = sessionState ?? SessionState()
                state.currentModel = value
                sessionState = state
            }
            pendingConfigValue = nil
            updateSessionState(from: result, isInitial: false)
            step.writes.append(nextSetup(after: Self.modelID))
        case Self.effortID:
            if let value = pendingConfigValue {
                var state = sessionState ?? SessionState()
                state.currentEffort = value
                sessionState = state
            }
            pendingConfigValue = nil
            updateSessionState(from: result, isInitial: false)
            step.writes.append(nextSetup(after: Self.effortID))
        case Self.modeID:
            if isPlan {
                // Send a Plan-level prompt only once Antigravity confirms Plan mode in its reply.
                updateSessionState(from: result, isInitial: false)
                guard sessionState?.currentMode == "plan" else { return unconfirmedPlanMode() }
                pendingConfigValue = nil
            } else {
                if let value = pendingConfigValue {
                    var state = sessionState ?? SessionState()
                    state.currentMode = value
                    sessionState = state
                }
                pendingConfigValue = nil
                updateSessionState(from: result, isInitial: false)
            }
            step.writes.append(nextSetup(after: Self.modeID))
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

    private mutating func unconfirmedPlanMode() -> Step {
        finished = true
        var step = Step()
        step.closesInput = true
        step.events = [.failed(kind: .permissionDenied, message: "Antigravity did not confirm Plan mode. Your message was withheld.")]
        return step
    }

    private mutating func updateSessionState(from object: [String: Any], isInitial: Bool) {
        var state = sessionState ?? SessionState()
        var updated = false
        let options = (AgentJSON.array(object, "configOptions") ?? []).compactMap { $0 as? [String: Any] }
        for option in options {
            guard let configID = AgentJSON.string(option, "id"),
                  let value = AgentJSON.string(option, "currentValue") else { continue }
            switch configID {
            case "model":
                state.currentModel = value
                if isInitial && state.defaultModel == nil { state.defaultModel = value }
                updated = true
            case "thought_level":
                state.currentEffort = value
                if isInitial && state.defaultEffort == nil { state.defaultEffort = value }
                updated = true
            case "mode":
                state.currentMode = value
                if isInitial && state.defaultMode == nil { state.defaultMode = value }
                updated = true
            default:
                break
            }
        }
        if let mode = AgentJSON.dict(object, "modes").flatMap({ AgentJSON.string($0, "currentModeId") }) {
            if state.currentMode == nil { state.currentMode = mode }
            if isInitial && state.defaultMode == nil { state.defaultMode = mode }
            updated = true
        }
        if updated { sessionState = state }
    }

    private mutating func endTurn(into step: inout Step) {
        finished = true
        step.closesInput = true
        step.events += lastPromptEnd?.events ?? Self.completion([:])
    }

    /// The next request after `id`: model, thinking level, mode (mapped from `permission`), then
    /// the prompt. Each config setter is sent only when the desired value differs from the
    /// session's current value.
    private mutating func nextSetup(after id: Int) -> Data {
        let session = sessionID ?? ""
        let desiredModel = model ?? sessionState?.defaultModel
        if id == Self.sessionID, let desiredModel, desiredModel != sessionState?.currentModel {
            pendingConfigValue = desiredModel
            return request(Self.modelID, "session/set_config_option", ["sessionId": session, "configId": "model", "value": desiredModel])
        }
        let desiredEffort = effort ?? sessionState?.defaultEffort
        if (id == Self.sessionID || id == Self.modelID), let desiredEffort, desiredEffort != sessionState?.currentEffort {
            pendingConfigValue = desiredEffort
            return request(Self.effortID, "session/set_config_option", ["sessionId": session, "configId": "thought_level", "value": desiredEffort])
        }
        let desiredMode: String? = switch permission {
        case .plan:
            AgentPermissionManager.antigravityMode(for: .plan)
        case .ask:
            sessionState?.currentMode == nil ? nil : (sessionState?.defaultMode ?? AgentPermissionManager.antigravityMode(for: .ask))
        case .acceptEdits, .auto, .fullAccess:
            AgentPermissionManager.antigravityMode(for: permission)
        }
        if (id == Self.sessionID || id == Self.modelID || id == Self.effortID),
           let desiredMode, desiredMode != sessionState?.currentMode {
            pendingConfigValue = desiredMode
            return request(Self.modeID, "session/set_config_option", ["sessionId": session, "configId": "mode", "value": desiredMode])
        }
        pendingConfigValue = nil
        openPrompts.insert(Self.promptID)
        let blocks: [[String: Any]] = [["type": "text", "text": prompt]]
            + images.map { ["type": "image", "mimeType": $0.mediaType, "data": $0.base64] }
        return request(Self.promptID, "session/prompt", ["sessionId": session, "prompt": blocks])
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

    /// The line answering an `elicitation/create` prompt `id`, or nil when it isn't pending.
    public mutating func answerUserInput(_ id: String, _ response: AgentUserInputResponse) -> Data? {
        guard let elicitation = pendingElicitations.removeValue(forKey: id) else { return nil }
        return Self.elicitationResponse(elicitation, response)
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

    private mutating func handleRequest(_ method: String, id: AgentJSON.JSONID, params: [String: Any], into step: inout Step) {
        if method == "elicitation/create" {
            handleElicitation(id: id, params: params, into: &step)
            return
        }
        guard method == "session/request_permission" else {
            // Pre offers no file system or terminal methods.
            if let line = AgentJSON.encodeLine(["jsonrpc": "2.0", "id": id.value,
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
        let key = id.key
        let kind = AgentJSON.string(call, "kind") ?? ""
        let summary = summary(of: call)
        let name = AgentJSON.string(call, "name") ?? kind
        // Pre's own plan server in propose mode only reads the plan and saves proposals the
        // person reviews, so its tools run without asking, even at the Plan level (live, agy 1.5.16:
        // they arrive as kind "other" named `mcp_pre_<tool>`).
        // Exact names only: a user's own server named `pre_…` gets the same `mcp_pre_` prefix.
        if planServer != nil, PlanMCPLaunch.toolNames.contains(where: { name == "mcp_\(PlanMCPLaunch.serverName)_\($0)" }) {
            if let line = Self.permissionResponse(permission, .approveOnce) { step.writes.append(line) }
            return
        }
        if self.permission == .fullAccess {
            if let line = Self.permissionResponse(permission, .approveOnce) { step.writes.append(line) }
            return
        }
        if isPlan {
            if ["read", "search", "think"].contains(kind) {
                if let line = Self.permissionResponse(permission, .approveOnce) { step.writes.append(line) }
                return
            }
            if kind == "execute",
               let command = AgentJSON.dict(call, "rawInput").flatMap({ AgentJSON.string($0, "CommandLine") ?? AgentJSON.string($0, "command") }),
               ReadOnlyCommandPolicy.isReadOnlyCommand(command) {
                if let line = Self.permissionResponse(permission, .approveOnce) { step.writes.append(line) }
                return
            }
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
        return AgentJSON.encodeLine(["jsonrpc": "2.0", "id": permission.rawID.value, "result": ["outcome": outcome]])
    }

    private mutating func handleElicitation(id: AgentJSON.JSONID, params: [String: Any], into step: inout Step) {
        let mode = AgentJSON.string(params, "mode") ?? "form"
        guard mode == "form", let schema = AgentJSON.dict(params, "requestedSchema") else {
            if let line = AgentJSON.encodeLine(["jsonrpc": "2.0", "id": id.value, "result": ["action": "decline"]]) {
                step.writes.append(line)
            }
            return
        }
        let message = AgentJSON.string(params, "message")
        let properties = AgentJSON.dict(schema, "properties") ?? [:]
        let required = Set((AgentJSON.array(schema, "required") ?? []).compactMap { $0 as? String })
        let sortedKeys = properties.keys.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        var fieldTypes: [String: String] = [:]
        var questions: [AgentUserInputQuestion] = []

        for key in sortedKeys {
            guard let prop = properties[key] as? [String: Any] else { continue }
            let type = AgentJSON.string(prop, "type") ?? "string"
            fieldTypes[key] = type
            let title = AgentJSON.string(prop, "title")
            let description = AgentJSON.string(prop, "description")
            let header: String?
            let promptText: String
            if let title, !title.isEmpty, let description, !description.isEmpty, title != description {
                header = title
                promptText = description
            } else {
                header = nil
                promptText = (title?.isEmpty == false ? title : nil)
                    ?? (description?.isEmpty == false ? description : nil)
                    ?? key
            }

            let options: [AgentUserInputOption]
            let allowsMultiple: Bool
            let allowsOther: Bool
            if type == "boolean" {
                options = [
                    AgentUserInputOption(value: "true", label: "Yes"),
                    AgentUserInputOption(value: "false", label: "No")
                ]
                allowsMultiple = false
                allowsOther = false
            } else if type == "array" {
                let items = AgentJSON.dict(prop, "items") ?? [:]
                options = Self.schemaOptions(in: items)
                allowsMultiple = true
                allowsOther = true
            } else {
                options = Self.schemaOptions(in: prop)
                allowsMultiple = false
                allowsOther = true
            }

            questions.append(AgentUserInputQuestion(
                id: key,
                header: header,
                question: promptText,
                options: options,
                allowsMultiple: allowsMultiple,
                allowsOther: allowsOther,
                isSecret: false,
                isRequired: required.contains(key)
            ))
        }

        if questions.isEmpty {
            if let line = AgentJSON.encodeLine(["jsonrpc": "2.0", "id": id.value, "result": ["action": "decline"]]) {
                step.writes.append(line)
            }
            return
        }
        let key = id.key
        pendingElicitations[key] = PendingElicitation(rawID: id, fieldTypes: fieldTypes)
        step.events.append(.userInputRequested(AgentUserInputRequest(
            id: key,
            title: message?.isEmpty == true ? nil : message,
            questions: questions
        )))
    }

    private static func schemaOptions(in schema: [String: Any]) -> [AgentUserInputOption] {
        if let choices = AgentJSON.array(schema, "oneOf") ?? AgentJSON.array(schema, "anyOf") {
            let parsed = choices.compactMap { raw -> AgentUserInputOption? in
                guard let dict = raw as? [String: Any],
                      let value = AgentJSON.string(dict, "const") else { return nil }
                let label = AgentJSON.string(dict, "title") ?? value
                let description = AgentJSON.string(dict, "description")
                return AgentUserInputOption(
                    value: value,
                    label: label,
                    description: description?.isEmpty == true ? nil : description
                )
            }
            if !parsed.isEmpty { return parsed }
        }
        if let values = AgentJSON.array(schema, "enum") {
            let names = (AgentJSON.array(schema, "enumNames") ?? []).compactMap { $0 as? String }
            return values.enumerated().compactMap { index, raw in
                guard let value = raw as? String else { return nil }
                let label = index < names.count && !names[index].isEmpty ? names[index] : value
                return AgentUserInputOption(value: value, label: label)
            }
        }
        return []
    }

    static func elicitationResponse(_ elicitation: PendingElicitation, _ response: AgentUserInputResponse) -> Data? {
        switch response {
        case let .submitted(answers):
            var content: [String: Any] = [:]
            for (field, values) in answers {
                let cleaned = values
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
                guard !cleaned.isEmpty else { continue }
                let type = elicitation.fieldTypes[field] ?? "string"
                switch type {
                case "array":
                    content[field] = cleaned
                case "boolean":
                    let first = cleaned[0].lowercased()
                    content[field] = (first == "true" || first == "yes" || first == "1")
                case "integer":
                    content[field] = Int(cleaned[0]) ?? cleaned[0]
                case "number":
                    content[field] = Double(cleaned[0]) ?? cleaned[0]
                default:
                    content[field] = cleaned[0]
                }
            }
            return AgentJSON.encodeLine([
                "jsonrpc": "2.0",
                "id": elicitation.rawID.value,
                "result": ["action": "accept", "content": content]
            ])
        case .cancelled:
            return AgentJSON.encodeLine([
                "jsonrpc": "2.0",
                "id": elicitation.rawID.value,
                "result": ["action": "cancel"]
            ])
        }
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
        case "config_option_update":
            updateSessionState(from: update, isInitial: false)
            return []
        case "current_mode_update":
            if let mode = AgentJSON.string(update, "currentModeId") {
                var state = sessionState ?? SessionState()
                state.currentMode = mode
                sessionState = state
            }
            return []
        default:
            // Thoughts, usage, titles and commands aren't shown yet.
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
        let rawMessage = AgentJSON.string(error, "message")
        let message = rawMessage ?? "Antigravity reported an error."
        let code = AgentJSON.int(error, "code")
        let lowered = message.lowercased()
        if code == -32002
            || lowered.contains("session not found")
            || lowered.contains("unknown session")
            || lowered.contains("no such session")
            || lowered.contains("invalid session") {
            return .failed(kind: .sessionNotFound, message: message)
        }
        let isAuthPhrase = lowered.contains("authentication")
            || lowered.contains("unauthenticated")
            || lowered.contains("not authenticated")
            || lowered.contains("not logged in")
            || lowered.contains("log in")
            || lowered.contains("sign in")
            || lowered.contains("login required")
            || lowered.contains("credentials")
            || lowered.contains("oauth")
        if isAuthPhrase || (code == -32000 && (rawMessage?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)) {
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
        AgentJSON.encodeLine(["jsonrpc": "2.0", "id": id, "method": method, "params": params]) ?? Data()
    }
}

/// Chat with the installed Antigravity CLI (PLAN steps 19b and 19d) through `agy acp`. The
/// window's chats share one long-lived process (`ACPAgentConnection`) with one ACP session per
/// chat. A chat's first turn in that process opens its session (new, or resumed by saved ID), and
/// later turns prompt it directly.
public struct AntigravityChatAdapter: ChatAdapter {
    public let provider = ChatProvider.antigravity
    public let connection: ACPAgentConnection
    public var model: String?
    public var effort: String?
    public var skillCatalog: SkillCatalog

    public init(connection: ACPAgentConnection, model: String? = nil, effort: String? = nil,
                skillCatalog: SkillCatalog = .bundled) {
        self.connection = connection
        self.model = model
        self.effort = effort
        self.skillCatalog = skillCatalog
    }

    /// An adapter with its own connection, for tests and one-off use.
    public init(executable: String = "agy", workingDirectory: URL, additionalDirectories: [URL] = [],
                model: String? = nil, effort: String? = nil,
                skillCatalog: SkillCatalog = .bundled,
                environment: @escaping @Sendable () async -> [String: String] = { ProcessInfo.processInfo.environment },
                runner: ProcessRunner = .shared) {
        self.init(connection: ACPAgentConnection(spec: .antigravity(executable: executable,
                                                                    additionalDirectories: additionalDirectories),
                                                 workingDirectory: workingDirectory,
                                                 environment: environment, runner: runner),
                  model: model, effort: effort, skillCatalog: skillCatalog)
    }

    public var executable: String { connection.spec.executable }
    public var workingDirectory: URL { connection.workingDirectory }

    public func client(for request: ChatTurnRequest) -> AntigravityACPClient {
        var client = AntigravityACPClient(
            workingDirectory: workingDirectory.standardizedFileURL.path,
            resumeSessionID: request.resumeSessionID,
            prompt: AgentPromptBuilder.prompt(for: request, delivery: .promptInjection, skillCatalog: skillCatalog),
            permission: request.permission,
            model: AgentModelChoice.resolve(chat: request.model, setting: model),
            effort: AgentModelChoice.resolve(chat: request.effort, setting: effort),
            planServer: request.planServer
        )
        client.images = ChatImages.payloads(in: request.message.attachments)
        return client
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
                continuation.yield(event
                    .relativized(to: folders)
                    .mappingMissingExecutable(provider: .antigravity, executable: executable))
            }, finish: {
                control.onAnswer(nil)
                control.onUserInput(nil)
                control.onSteer(nil)
                continuation.finish()
            })
            control.onAnswer { id, decision in
                guard connection.answer(turn, id, decision) else { return false }
                continuation.yield(.approvalResolved(id: id))
                return true
            }
            control.onUserInput { id, response in
                guard connection.answerUserInput(turn, id, response) else { return false }
                continuation.yield(.userInputResolved(id: id))
                return true
            }
            control.onSteer { draft, help in
                // The session already has the instructions and history; send the text and its context.
                let text = AgentPromptBuilder.prompt(for: ChatTurnRequest(history: [], message: draft, help: help, resumeSessionID: "steer"),
                                                     imagePaths: true)
                return connection.steer(turn, text)
            }
            continuation.onTermination = { _ in
                control.onAnswer(nil)
                control.onUserInput(nil)
                control.onSteer(nil)
                connection.cancel(turn)
            }
        }
    }

    public static func missingExecutableMessage(_ executable: String) -> String {
        AgentProvider.antigravity.missingExecutableMessage(executable)
    }
}
