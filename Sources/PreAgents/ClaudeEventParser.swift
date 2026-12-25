import Foundation
import PreCore
import PreExecution

/// Permission modes supported by `claude --permission-mode` (Claude Code 2.1.329).
/// `bypassPermissions` is used only when the person picks Full Access.
public enum ClaudePermissionMode: String, Codable, Hashable, Sendable, CaseIterable {
    case manual
    case acceptEdits
    case plan
    case dontAsk
    case auto
    case bypassPermissions
}

/// Launch options for headless Claude Code runs (verified against Claude Code 2.1.329).
public struct ClaudeLaunchOptions: Equatable, Sendable {
    public var model: String?
    public var permissionMode: ClaudePermissionMode
    /// When true, uses `--input-format stream-json --permission-prompts host` so Pre can
    /// answer `control_request` (`can_use_tool`) prompts interactively.
    /// When false, uses one-shot `-p --output-format stream-json --verbose --permission-prompts none`.
    public var interactiveHostPrompts: Bool
    public var resumeSessionID: String?
    public var additionalDirectories: [URL]
    /// Host plugin directories passed via `--plugin-dir` so Claude discovers Pre's bundled/user skills.
    public var pluginDirectories: [URL]
    public var includePartialMessages: Bool
    public var effort: String?
    /// Tools the run may not use (`--disallowedTools`), e.g. edit tools for a read-only profile.
    public var disallowedTools: [String]
    /// `pre-mcp` for this chat (`--mcp-config`, with its tools allowed without prompts).
    public var planServer: PlanMCPLaunch?

    public init(
        model: String? = nil,
        permissionMode: ClaudePermissionMode = .manual,
        interactiveHostPrompts: Bool = true,
        resumeSessionID: String? = nil,
        additionalDirectories: [URL] = [],
        pluginDirectories: [URL] = [],
        includePartialMessages: Bool = true,
        effort: String? = nil,
        disallowedTools: [String] = [],
        planServer: PlanMCPLaunch? = nil
    ) {
        self.planServer = planServer
        self.disallowedTools = disallowedTools
        self.model = model
        self.permissionMode = permissionMode
        self.interactiveHostPrompts = interactiveHostPrompts
        self.resumeSessionID = resumeSessionID
        self.additionalDirectories = additionalDirectories
        self.pluginDirectories = pluginDirectories
        self.includePartialMessages = includePartialMessages
        self.effort = effort
    }

    /// Builds CLI arguments for `claude`. Prompt text is passed as a trailing argument
    /// after `--` in one-shot mode, or sent over stdin as a `user` JSON message in
    /// interactive `stream-json` mode.
    public func arguments(prompt: String? = nil) -> [String] {
        var args = ["-p", "--output-format", "stream-json", "--verbose"]
        if includePartialMessages {
            args.append("--include-partial-messages")
        }
        if interactiveHostPrompts {
            // `host` alone isn't enough outside the SDK: `--permission-prompt-tool stdio` routes
            // prompts to stdin/stdout as `can_use_tool` (verified live against 2.1.329; without it
            // prompts were denied with `system` `permission_denied`).
            args.append(contentsOf: ["--input-format", "stream-json", "--permission-prompts", "host",
                                     "--permission-prompt-tool", "stdio"])
        } else {
            args.append(contentsOf: ["--permission-prompts", "none"])
        }
        args.append(contentsOf: ["--permission-mode", permissionMode.rawValue])
        if let model, !model.isEmpty {
            args.append(contentsOf: ["--model", model])
        }
        if let effort, !effort.isEmpty {
            args.append(contentsOf: ["--effort", effort])
        }
        if !disallowedTools.isEmpty {
            args.append(contentsOf: ["--disallowedTools", disallowedTools.joined(separator: ",")])
        }
        if let resumeSessionID, !resumeSessionID.isEmpty {
            args.append(contentsOf: ["--resume", resumeSessionID])
        }
        for dir in additionalDirectories {
            args.append(contentsOf: ["--add-dir", dir.path])
        }
        for dir in pluginDirectories {
            args.append(contentsOf: ["--plugin-dir", dir.path])
        }
        if let planServer {
            args.append(contentsOf: ["--mcp-config", planServer.claudeConfigJSON,
                                     "--allowedTools", PlanMCPLaunch.claudeAllowedTool])
        }
        if !interactiveHostPrompts, let prompt {
            args.append("--")
            args.append(prompt)
        }
        return args
    }
}

/// Outgoing JSONL messages for Claude Code's `--input-format stream-json` control protocol.
public enum ClaudeControlCodec {
    public static func initializeRequest(requestID: String) -> Data? {
        AgentJSON.encodeLine([
            "type": "control_request",
            "request_id": requestID,
            "request": ["subtype": "initialize"]
        ])
    }

    /// Stops the running turn and keeps the session (the SDK's `interrupt()`). Verified live with
    /// 2.1.329: a success response, the turn's last output, then `result` `error_during_execution`.
    public static func interruptRequest(requestID: String) -> Data? {
        AgentJSON.encodeLine([
            "type": "control_request",
            "request_id": requestID,
            "request": ["subtype": "interrupt"]
        ])
    }

    /// A change to a running session.
    public enum Switch: Equatable, Sendable {
        case model(String)
        case permissionMode(ClaudePermissionMode)
    }

    /// Changes a running session's model or permission mode, keeping its background work. Verified
    /// live with 2.1.329 (`claude-live-switch.jsonl`): applies to the next message.
    public static func switchRequest(requestID: String, _ change: Switch) -> Data? {
        let request = switch change {
        case let .model(model): ["subtype": "set_model", "model": model]
        case let .permissionMode(mode): ["subtype": "set_permission_mode", "mode": mode.rawValue]
        }
        return AgentJSON.encodeLine(["type": "control_request", "request_id": requestID, "request": request])
    }

    /// A `user` line: plain text, or with images an array of base64 `image` blocks followed by the text.
    public static func userMessage(_ text: String, images: [ChatImages.Payload] = []) -> Data? {
        var content: Any = text
        if !images.isEmpty {
            var blocks: [[String: Any]] = images.map { image in
                ["type": "image", "source": ["type": "base64", "media_type": image.mediaType, "data": image.base64]]
            }
            if !text.isEmpty { blocks.append(["type": "text", "text": text]) }
            content = blocks
        }
        return AgentJSON.encodeLine([
            "type": "user",
            "message": [
                "role": "user",
                "content": content
            ]
        ])
    }

    /// The session-scoped Accept Edits suggestions Allow for Session may echo back. Others (for
    /// example rules saved to settings files) outlast the session, so they leave only Allow and Deny.
    static func sessionPermissions(in request: [String: Any]) -> [[String: Any]]? {
        guard let updates = request["permission_suggestions"] as? [[String: Any]], !updates.isEmpty,
              updates.allSatisfy({ update in
                  update["destination"] as? String == "session" && update["type"] as? String == "setMode"
                      && update["mode"] as? String == "acceptEdits"
              }) else { return nil }
        return updates
    }

    public static func approvalResponse(
        requestID: String,
        decision: AgentApprovalDecision,
        reason: String? = nil,
        updatedPermissions: [Any]? = nil
    ) -> Data? {
        var responseBody: [String: Any]
        switch decision {
        case .approveOnce:
            responseBody = ["behavior": "allow"]
        case .approveForSession:
            responseBody = ["behavior": "allow"]
            if let updatedPermissions, !updatedPermissions.isEmpty {
                responseBody["updatedPermissions"] = updatedPermissions
            }
        case .deny, .cancel:
            responseBody = [
                "behavior": "deny",
                "message": reason ?? "User denied tool use."
            ]
        }
        return AgentJSON.encodeLine([
            "type": "control_response",
            "response": [
                "subtype": "success",
                "request_id": requestID,
                "response": responseBody
            ]
        ])
    }

    /// Encodes a `control_response` answering an `AskUserQuestion` `can_use_tool` request.
    /// Claude expects `updatedInput` with the original `questions` preserved and `answers`
    /// mapping each question's exact text to its answer string (comma-separated for multi-select).
    public static func userInputResponse(
        requestID: String,
        originalInput: [String: Any],
        response: AgentUserInputResponse
    ) -> Data? {
        let responseBody: [String: Any]
        switch response {
        case let .submitted(answers):
            var updatedInput = originalInput
            var flatAnswers: [String: String] = [:]
            for (question, values) in answers {
                let joined = values
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
                    .joined(separator: ", ")
                if !joined.isEmpty {
                    flatAnswers[question] = joined
                }
            }
            updatedInput["answers"] = flatAnswers
            responseBody = [
                "behavior": "allow",
                "updatedInput": updatedInput
            ]
        case .cancelled:
            responseBody = [
                "behavior": "deny",
                "message": "User cancelled the question."
            ]
        }
        return AgentJSON.encodeLine([
            "type": "control_response",
            "response": [
                "subtype": "success",
                "request_id": requestID,
                "response": responseBody
            ]
        ])
    }
}

/// Parses Claude Code `stream-json` stdout lines (verified against Claude Code 2.1.329).
public struct ClaudeStreamEventParser: AgentStreamParser {
    public let provider: AgentProvider = .claude

    private struct TrackedTool: Sendable {
        var name: String
        var summary: String
        var filePath: String?
        var editKind: AgentFileEditKind?
    }

    private var activeTools: [String: TrackedTool] = [:]
    private var sawTerminalEvent = false
    private var emittedFailureMessage: String?

    public init() {}

    public mutating func parseStdoutLine(_ line: String) -> [AgentEvent] {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        guard let object = AgentJSON.parseObject(trimmed) else {
            return [.warning("Unparsed Claude output: \(trimmed)")]
        }
        guard let type = AgentJSON.string(object, "type") else {
            return []
        }

        switch type {
        case "system":
            return parseSystem(object)
        case "stream_event":
            return parseStreamEvent(object)
        case "assistant":
            return parseAssistant(object)
        case "user":
            return parseUser(object)
        case "control_request":
            return parseControlRequest(object)
        case "control_response":
            // The `initialize` response lists the models this install offers.
            guard let response = AgentJSON.dict(object, "response").flatMap({ AgentJSON.dict($0, "response") }) else { return [] }
            let models = AgentModelOption.claudeModels(from: response)
            return models.isEmpty ? [] : [.modelsReported(models)]
        case "rate_limit_event":
            return parseRateLimit(object)
        case "result":
            return parseResult(object)
        default:
            return []
        }
    }

    public mutating func parseStderrLine(_ line: String) -> [AgentEvent] {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        return [.stderr(trimmed)]
    }

    public mutating func finish(outcome: ProcessOutcome) -> [AgentEvent] {
        if AgentJSON.isCancellationOutcome(outcome) {
            if !sawTerminalEvent {
                sawTerminalEvent = true
                return [.cancelled(message: nil)]
            }
            return []
        }
        switch outcome {
        case .exited(0):
            return []
        case .exited(130), .exited(143):
            // Claude's Node/Bun runtime exits 128+SIGINT (130) or 128+SIGTERM (143) when stopped.
            if !sawTerminalEvent {
                sawTerminalEvent = true
                return [.cancelled(message: nil)]
            }
            return []
        case .exited(let code):
            if !sawTerminalEvent && emittedFailureMessage == nil {
                sawTerminalEvent = true
                return [.failed(kind: .processFailed, message: "Claude exited with status \(code).")]
            }
            return []
        case .signaled(let sig):
            if !sawTerminalEvent {
                sawTerminalEvent = true
                return [.failed(kind: .processFailed, message: "Claude terminated by signal \(sig).")]
            }
            return []
        case .failedToLaunch(let reason):
            sawTerminalEvent = true
            return [.failed(kind: .processFailed, message: reason)]
        case .exitStatusUnavailable(let reason):
            if !sawTerminalEvent {
                sawTerminalEvent = true
                return [.failed(kind: .processFailed, message: reason)]
            }
            return []
        case .cancelled:
            return []
        }
    }

    // MARK: - Event handlers

    private mutating func parseSystem(_ object: [String: Any]) -> [AgentEvent] {
        guard AgentJSON.string(object, "subtype") == "init",
              let sessionID = AgentJSON.string(object, "session_id") else {
            return []
        }
        return [.sessionStarted(
            sessionID: sessionID,
            model: AgentJSON.string(object, "model"),
            permissionMode: AgentJSON.string(object, "permissionMode")
        )]
    }

    private func parseStreamEvent(_ object: [String: Any]) -> [AgentEvent] {
        guard let event = AgentJSON.dict(object, "event") else { return [] }
        let messageID = AgentJSON.string(object, "api_message_id")
        guard AgentJSON.string(event, "type") == "content_block_delta",
              let delta = AgentJSON.dict(event, "delta"),
              AgentJSON.string(delta, "type") == "text_delta",
              let text = AgentJSON.string(delta, "text"),
              !text.isEmpty else {
            return []
        }
        return [.assistantTextDelta(messageID: messageID, text: text)]
    }

    private mutating func parseAssistant(_ object: [String: Any]) -> [AgentEvent] {
        let message = AgentJSON.dict(object, "message")
        let messageID = message.flatMap { AgentJSON.string($0, "id") }
        let content = message.flatMap { AgentJSON.array($0, "content") } ?? []

        if let errorCode = AgentJSON.string(object, "error") {
            let text = extractText(from: content) ?? errorCode
            let kind = classifyClaudeError(
                errorCode: errorCode,
                apiErrorType: AgentJSON.string(object, "api_error_type"),
                apiStatus: AgentJSON.int(object, "api_error_status"),
                message: text
            )
            emittedFailureMessage = text
            return [.failed(kind: kind, message: text)]
        }

        var events: [AgentEvent] = []
        for item in content {
            guard let block = item as? [String: Any],
                  let blockType = AgentJSON.string(block, "type") else {
                continue
            }
            switch blockType {
            case "text":
                if let text = AgentJSON.string(block, "text"), !text.isEmpty {
                    events.append(.assistantMessage(messageID: messageID, text: text))
                }
            case "tool_use":
                let id = AgentJSON.string(block, "id") ?? UUID().uuidString
                let name = AgentJSON.string(block, "name") ?? "Tool"
                let input = AgentJSON.dict(block, "input") ?? [:]
                let summary = summarizeClaudeTool(name: name, input: input)
                let (filePath, editKind) = extractClaudeFileEdit(name: name, input: input)
                activeTools[id] = TrackedTool(
                    name: name,
                    summary: summary,
                    filePath: filePath,
                    editKind: editKind
                )
                events.append(.toolStarted(AgentToolActivity(
                    id: id,
                    name: name,
                    summary: summary,
                    status: .running
                )))
            default:
                break
            }
        }
        return events
    }

    private mutating func parseUser(_ object: [String: Any]) -> [AgentEvent] {
        guard let message = AgentJSON.dict(object, "message"),
              let content = AgentJSON.array(message, "content") else {
            return []
        }

        var events: [AgentEvent] = []
        for item in content {
            guard let block = item as? [String: Any],
                  AgentJSON.string(block, "type") == "tool_result",
                  let toolUseID = AgentJSON.string(block, "tool_use_id") else {
                continue
            }
            let tracked = activeTools.removeValue(forKey: toolUseID)
            let isError = AgentJSON.bool(block, "is_error") ?? false
            let output = extractToolResultText(block["content"])
            let declined = isError && (output?.lowercased().contains("rejected") == true
                || output?.lowercased().contains("denied") == true)
            let status: AgentToolStatus = declined ? .declined : (isError ? .failed : .completed)
            let name = tracked?.name ?? "Tool"
            let summary = tracked?.summary ?? name

            events.append(.toolCompleted(AgentToolActivity(
                id: toolUseID,
                name: name,
                summary: summary,
                status: status,
                output: output,
                isError: isError
            )))

            if !isError, let filePath = tracked?.filePath, let editKind = tracked?.editKind {
                events.append(.fileEdited([AgentFileEdit(path: filePath, kind: editKind)]))
            }
        }
        return events
    }

    private func parseControlRequest(_ object: [String: Any]) -> [AgentEvent] {
        guard let requestID = AgentJSON.string(object, "request_id"),
              let request = AgentJSON.dict(object, "request"),
              AgentJSON.string(request, "subtype") == "can_use_tool" else {
            return []
        }
        let toolName = AgentJSON.string(request, "tool_name") ?? "Tool"
        let input = AgentJSON.dict(request, "input") ?? [:]
        if toolName == "AskUserQuestion", let prompt = Self.parseAskUserQuestion(id: requestID, input: input) {
            return [.userInputRequested(prompt)]
        }
        let summary = summarizeClaudeTool(name: toolName, input: input)
        let reason = AgentJSON.string(request, "decision_reason")
        let allowsSession = ClaudeControlCodec.sessionPermissions(in: request) != nil
        let kind: AgentApprovalKind
        if toolName == "Bash" || toolName == "PowerShell" {
            kind = .command
        } else if extractClaudeFileEdit(name: toolName, input: input).0 != nil {
            kind = .fileEdit
        } else {
            kind = .tool
        }
        return [.approvalRequested(AgentApprovalRequest(
            id: requestID,
            kind: kind,
            toolName: toolName,
            summary: summary,
            detail: reason,
            allowsSessionGrant: allowsSession
        ))]
    }

    static func parseAskUserQuestion(id: String, input: [String: Any]) -> AgentUserInputRequest? {
        guard let rawQuestions = AgentJSON.array(input, "questions") else { return nil }
        let questions: [AgentUserInputQuestion] = rawQuestions.compactMap { item in
            guard let dict = item as? [String: Any],
                  let question = AgentJSON.string(dict, "question"),
                  !question.isEmpty else {
                return nil
            }
            let header = AgentJSON.string(dict, "header")
            let kind = AgentJSON.string(dict, "kind")
            let multiSelect = AgentJSON.bool(dict, "multiSelect") ?? false
            let options: [AgentUserInputOption]
            if kind == "text" || kind == "number" {
                options = []
            } else {
                options = (AgentJSON.array(dict, "options") ?? []).compactMap { rawOption in
                    guard let opt = rawOption as? [String: Any],
                          let label = AgentJSON.string(opt, "label"),
                          !label.isEmpty else {
                        return nil
                    }
                    let description = AgentJSON.string(opt, "description")
                    return AgentUserInputOption(
                        label: label,
                        description: description?.isEmpty == true ? nil : description
                    )
                }
            }
            return AgentUserInputQuestion(
                id: question,
                header: header?.isEmpty == true ? nil : header,
                question: question,
                options: options,
                allowsMultiple: multiSelect,
                allowsOther: true,
                isSecret: false,
                isRequired: false
            )
        }
        guard !questions.isEmpty else { return nil }
        let title = AgentJSON.string(input, "title")
        return AgentUserInputRequest(
            id: id,
            title: title?.isEmpty == true ? nil : title,
            questions: questions
        )
    }

    private func parseRateLimit(_ object: [String: Any]) -> [AgentEvent] {
        var events: [AgentEvent] = []
        if let snapshot = AgentRateLimitParser.parseClaudeRateLimitEvent(object) {
            events.append(.rateLimitsReported(snapshot))
        }
        guard let info = AgentJSON.dict(object, "rate_limit_info"),
              AgentJSON.string(info, "status") == "allowed_warning" else {
            return events
        }
        if let utilization = AgentJSON.double(info, "utilization") {
            let pct = Int((utilization * 100).rounded())
            events.append(.warning("Claude rate limit warning (\(pct)% of window used)."))
        } else {
            events.append(.warning("Claude rate limit warning."))
        }
        return events
    }

    private mutating func parseResult(_ object: [String: Any]) -> [AgentEvent] {
        sawTerminalEvent = true
        var events: [AgentEvent] = []

        if let denials = AgentJSON.array(object, "permission_denials") {
            for item in denials {
                guard let denial = item as? [String: Any],
                      let toolName = AgentJSON.string(denial, "tool_name") else {
                    continue
                }
                let input = AgentJSON.dict(denial, "tool_input") ?? [:]
                let summary = summarizeClaudeTool(name: toolName, input: input)
                events.append(.permissionDenied(AgentPermissionDenial(
                    toolName: toolName,
                    toolUseID: AgentJSON.string(denial, "tool_use_id"),
                    summary: summary
                )))
            }
        }

        let isError = AgentJSON.bool(object, "is_error") ?? false
        let resultText = AgentJSON.string(object, "result")

        if isError {
            let message = resultText ?? "Claude run failed."
            if emittedFailureMessage != message {
                let kind = classifyClaudeError(
                    errorCode: AgentJSON.string(object, "api_error"),
                    apiErrorType: AgentJSON.string(object, "api_error_type"),
                    apiStatus: AgentJSON.int(object, "api_error_status"),
                    message: message
                )
                emittedFailureMessage = message
                events.append(.failed(kind: kind, message: message))
            }
            return events
        }

        let usage = parseUsage(object)
        events.append(.turnCompleted(summary: resultText, usage: usage))
        return events
    }

    private func parseUsage(_ object: [String: Any]) -> AgentUsage? {
        guard let usage = AgentJSON.dict(object, "usage") else {
            return nil
        }
        let input = AgentJSON.int(usage, "input_tokens") ?? 0
        let output = AgentJSON.int(usage, "output_tokens") ?? 0
        let cached = AgentJSON.int(usage, "cache_read_input_tokens") ?? 0
        let cost = AgentJSON.double(object, "total_cost_usd")
        return AgentUsage(
            inputTokens: input,
            outputTokens: output,
            cachedInputTokens: cached,
            costUSD: cost
        )
    }

    private func extractText(from content: [Any]) -> String? {
        let parts = content.compactMap { item -> String? in
            guard let block = item as? [String: Any],
                  AgentJSON.string(block, "type") == "text" else {
                return nil
            }
            return AgentJSON.string(block, "text")
        }
        let joined = parts.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return joined.isEmpty ? nil : joined
    }

    private func extractToolResultText(_ raw: Any?) -> String? {
        if let string = raw as? String {
            return string
        }
        if let blocks = raw as? [Any] {
            return extractText(from: blocks)
        }
        return nil
    }

    private func summarizeClaudeTool(name: String, input: [String: Any]) -> String {
        if let command = AgentJSON.string(input, "command"), !command.isEmpty {
            return command
        }
        if let path = AgentJSON.string(input, "file_path") ?? AgentJSON.string(input, "notebook_path"),
           !path.isEmpty {
            return path
        }
        if let pattern = AgentJSON.string(input, "pattern"), !pattern.isEmpty {
            return pattern
        }
        return name
    }

    private func extractClaudeFileEdit(name: String, input: [String: Any]) -> (String?, AgentFileEditKind?) {
        switch name {
        case "Edit", "MultiEdit", "NotebookEdit":
            let path = AgentJSON.string(input, "file_path") ?? AgentJSON.string(input, "notebook_path")
            return (path, path == nil ? nil : .update)
        case "Write":
            let path = AgentJSON.string(input, "file_path")
            return (path, path == nil ? nil : .create)
        default:
            return (nil, nil)
        }
    }

    private func classifyClaudeError(
        errorCode: String?,
        apiErrorType: String?,
        apiStatus: Int?,
        message: String
    ) -> AgentFailureKind {
        let lower = message.lowercased()
        if errorCode == "authentication_failed"
            || apiStatus == 401
            || lower.contains("not logged in")
            || lower.contains("please run /login") {
            return .missingLogin
        }
        if lower.contains("no conversation found")
            || lower.contains("session not found") {
            return .sessionNotFound
        }
        if errorCode == "rate_limit"
            || errorCode == "usage_limit_reached"
            || apiErrorType == "rate_limit_error"
            || apiStatus == 429
            || lower.contains("rate limit")
            || lower.contains("5-hour limit") {
            return .rateLimited
        }
        return .other
    }
}
