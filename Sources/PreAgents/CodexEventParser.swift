import Foundation
import PreCore
import PreExecution

/// Sandbox policy passed to `codex exec --sandbox` or `codex app-server` `thread/start` / `turn/start`.
public enum CodexSandboxMode: String, Codable, Hashable, Sendable, CaseIterable {
    case readOnly = "read-only"
    case workspaceWrite = "workspace-write"
    case dangerFullAccess = "danger-full-access"

    /// The `sandboxPolicy.type` value accepted by `codex app-server` `turn/start`.
    public var appServerPolicyType: String {
        switch self {
        case .readOnly: "readOnly"
        case .workspaceWrite: "workspaceWrite"
        case .dangerFullAccess: "dangerFullAccess"
        }
    }
}

/// Approval policy for `codex app-server` sessions (codex-cli 0.171.0).
public enum CodexApprovalPolicy: String, Codable, Hashable, Sendable, CaseIterable {
    case untrusted
    case onRequest = "on-request"
    case never
}

/// Launch options for headless Codex CLI runs (verified against codex-cli 0.171.0).
public struct CodexLaunchOptions: Equatable, Sendable {
    public var model: String?
    public var sandbox: CodexSandboxMode
    public var profile: String?
    public var resumeSessionID: String?
    public var additionalDirectories: [URL]
    /// Allows running in workspace folders that are not Git repositories.
    public var skipGitRepoCheck: Bool

    public init(
        model: String? = nil,
        sandbox: CodexSandboxMode = .workspaceWrite,
        profile: String? = nil,
        resumeSessionID: String? = nil,
        additionalDirectories: [URL] = [],
        skipGitRepoCheck: Bool = true
    ) {
        self.model = model
        self.sandbox = sandbox
        self.profile = profile
        self.resumeSessionID = resumeSessionID
        self.additionalDirectories = additionalDirectories
        self.skipGitRepoCheck = skipGitRepoCheck
    }

    /// Builds CLI arguments for `codex exec --json` or `codex exec resume <id> --json`.
    /// Note: in codex-cli 0.171.0, `--sandbox`, `--profile` and `--add-dir` are accepted on
    /// `codex exec`, while `codex exec resume` inherits the thread's session settings.
    public func execArguments(prompt: String) -> [String] {
        var args: [String]
        if let resumeSessionID, !resumeSessionID.isEmpty {
            args = ["exec", "resume", "--json"]
            if skipGitRepoCheck {
                args.append("--skip-git-repo-check")
            }
            if let model, !model.isEmpty {
                args.append(contentsOf: ["--model", model])
            }
            args.append("--")
            args.append(resumeSessionID)
            args.append(prompt)
            return args
        }

        args = ["exec", "--json", "--sandbox", sandbox.rawValue]
        if skipGitRepoCheck {
            args.append("--skip-git-repo-check")
        }
        if let model, !model.isEmpty {
            args.append(contentsOf: ["--model", model])
        }
        if let profile, !profile.isEmpty {
            args.append(contentsOf: ["--profile", profile])
        }
        for dir in additionalDirectories {
            args.append(contentsOf: ["--add-dir", dir.path])
        }
        args.append("--")
        args.append(prompt)
        return args
    }
}

/// Outgoing JSON-RPC 2.0 messages for `codex app-server --stdio` (codex-cli 0.171.0).
public enum CodexAppServerCodec {
    public static func initializeRequest(id: Int, clientVersion: String = "0.1.0") -> Data? {
        AgentJSON.encodeLine([
            "jsonrpc": "2.0",
            "id": id,
            "method": "initialize",
            "params": [
                "clientInfo": [
                    "name": "pre",
                    "title": "Pre",
                    "version": clientVersion
                ],
                "capabilities": [
                    "experimentalApi": true
                ]
            ]
        ])
    }

    public static func initializedNotification() -> Data? {
        AgentJSON.encodeLine([
            "jsonrpc": "2.0",
            "method": "initialized"
        ])
    }

    /// Registers host skill directories (`skills/extraRoots/set`) after `initialize` (codex-cli 0.171.0).
    public static func setExtraSkillRootsRequest(id: Int, roots: [String]) -> Data? {
        AgentJSON.encodeLine([
            "jsonrpc": "2.0",
            "id": id,
            "method": "skills/extraRoots/set",
            "params": [
                "extraRoots": roots
            ]
        ])
    }

    /// Lists the skills Codex loads for `cwd` (`skills/list`, codex-cli 0.171.0), including its
    /// enabled plugins' skills.
    public static func skillsListRequest(id: Int, cwd: String) -> Data? {
        AgentJSON.encodeLine([
            "jsonrpc": "2.0",
            "id": id,
            "method": "skills/list",
            "params": [
                "cwds": [cwd], "forceReload": true
            ]
        ])
    }

    /// Parses a `SkillsListResponse` (`{"data": [{"cwd", "errors", "skills": [SkillMetadata]}]}`)
    /// into Codex-only skills. Disabled skills are left out. `repo` skills are kept, because Codex
    /// also reads `.agents/skills` in parent folders up to the repository root; ones Pre already
    /// loads are dropped by `SkillCatalog.setNativeSkills`.
    public static func parseSkillsList(_ result: [String: Any]) -> [AgentSkill] {
        var seen: Set<String> = []
        var skills: [AgentSkill] = []
        for entry in result["data"] as? [[String: Any]] ?? [] {
            for item in entry["skills"] as? [[String: Any]] ?? [] {
                guard let name = item["name"] as? String, !name.isEmpty,
                      let path = item["path"] as? String, !path.isEmpty,
                      item["enabled"] as? Bool != false,
                      seen.insert(path).inserted else { continue }
                let interface = item["interface"] as? [String: Any]
                let description = (item["description"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                    ?? (interface?["shortDescription"] as? String) ?? ""
                let plugin = (item["pluginId"] as? String).map { $0.split(separator: "@").first.map(String.init) ?? $0 }
                skills.append(AgentSkill(name: name, description: description, body: "",
                                         fileURL: URL(fileURLWithPath: path).standardizedFileURL,
                                         source: .codex, provider: .codex, plugin: plugin))
            }
        }
        return skills
    }

    /// Reads 5-hour and weekly account rate limits (`account/rateLimits/read`) without starting a turn.
    public static func readRateLimitsRequest(id: Int) -> Data? {
        AgentJSON.encodeLine([
            "jsonrpc": "2.0",
            "id": id,
            "method": "account/rateLimits/read",
            "params": [
                "excludeResetCreditDetails": true
            ]
        ])
    }

    public static func threadStartRequest(
        id: Int,
        cwd: String,
        sandbox: CodexSandboxMode,
        approvalPolicy: CodexApprovalPolicy,
        model: String? = nil
    ) -> Data? {
        var params: [String: Any] = [
            "cwd": cwd,
            "sandbox": sandbox.rawValue,
            "approvalPolicy": approvalPolicy.rawValue
        ]
        if let model, !model.isEmpty {
            params["model"] = model
        }
        return AgentJSON.encodeLine([
            "jsonrpc": "2.0",
            "id": id,
            "method": "thread/start",
            "params": params
        ])
    }

    public static func turnStartRequest(id: Int, threadID: String, prompt: String) -> Data? {
        AgentJSON.encodeLine([
            "jsonrpc": "2.0",
            "id": id,
            "method": "turn/start",
            "params": [
                "threadId": threadID,
                "input": [
                    ["type": "text", "text": prompt]
                ]
            ]
        ])
    }

    public static func approvalResponse(requestID: String, decision: AgentApprovalDecision) -> Data? {
        let decisionValue: String
        switch decision {
        case .approveOnce: decisionValue = "accept"
        case .approveForSession: decisionValue = "acceptForSession"
        case .deny: decisionValue = "decline"
        case .cancel: decisionValue = "cancel"
        }
        let idValue: Any = Int(requestID) ?? requestID
        return AgentJSON.encodeLine([
            "jsonrpc": "2.0",
            "id": idValue,
            "result": ["decision": decisionValue]
        ])
    }
}

/// Parses `codex exec --json` and `codex exec resume --json` JSONL output (codex-cli 0.171.0).
public struct CodexExecEventParser: AgentStreamParser {
    public let provider: AgentProvider = .codex

    private var sawTerminalEvent = false
    private var lastErrorMessage: String?

    public init() {}

    public mutating func parseStdoutLine(_ line: String) -> [AgentEvent] {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        guard let object = AgentJSON.parseObject(trimmed) else {
            return [.warning("Unparsed Codex output: \(trimmed)")]
        }
        guard let type = AgentJSON.string(object, "type") else {
            return []
        }

        switch type {
        case "thread.started":
            guard let threadID = AgentJSON.string(object, "thread_id") else { return [] }
            return [.sessionStarted(sessionID: threadID, model: nil, permissionMode: nil)]

        case "turn.started":
            return [.turnStarted(turnID: nil)]

        case "item.started":
            return parseItem(object, phase: .started)

        case "item.updated":
            return parseItem(object, phase: .updated)

        case "item.completed":
            return parseItem(object, phase: .completed)

        case "error":
            guard let message = AgentJSON.string(object, "message"), !message.isEmpty else {
                return []
            }
            lastErrorMessage = message
            return [.warning(message)]

        case "turn.completed":
            sawTerminalEvent = true
            let usage = parseUsage(AgentJSON.dict(object, "usage"))
            return [.turnCompleted(summary: nil, usage: usage)]

        case "turn.failed":
            sawTerminalEvent = true
            let message = AgentJSON.dict(object, "error").flatMap { AgentJSON.string($0, "message") }
                ?? lastErrorMessage
                ?? "Codex turn failed."
            return [.failed(kind: classifyCodexError(message), message: message)]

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
        case .exited(let code):
            if !sawTerminalEvent {
                sawTerminalEvent = true
                let message = lastErrorMessage ?? "Codex exited with status \(code)."
                return [.failed(kind: classifyCodexError(message, fallback: .processFailed), message: message)]
            }
            return []
        case .signaled(let sig):
            if !sawTerminalEvent {
                sawTerminalEvent = true
                return [.failed(kind: .processFailed, message: "Codex terminated by signal \(sig).")]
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

    // MARK: - Item parsing

    private enum ItemPhase { case started, updated, completed }

    private func parseItem(_ object: [String: Any], phase: ItemPhase) -> [AgentEvent] {
        guard let item = AgentJSON.dict(object, "item"),
              let itemType = AgentJSON.string(item, "type") else {
            return []
        }
        let id = AgentJSON.string(item, "id") ?? UUID().uuidString

        switch itemType {
        case "agent_message":
            guard phase == .completed,
                  let text = AgentJSON.string(item, "text"),
                  !text.isEmpty else {
                return []
            }
            return [.assistantMessage(messageID: id, text: text)]

        case "command_execution":
            let command = AgentJSON.string(item, "command") ?? "command"
            let output = AgentJSON.string(item, "aggregated_output")
            let exitCode = AgentJSON.int(item, "exit_code")
            let status = mapToolStatus(AgentJSON.string(item, "status"), phase: phase, exitCode: exitCode)
            let activity = AgentToolActivity(
                id: id,
                name: "command_execution",
                summary: command,
                status: status,
                output: output?.isEmpty == true ? nil : output,
                exitCode: exitCode,
                isError: status == .failed || status == .declined
            )
            return [wrapToolEvent(activity, phase: phase)]

        case "file_change":
            let edits = parseExecFileChanges(AgentJSON.array(item, "changes") ?? [])
            let summary = edits.map(\.path).joined(separator: ", ")
            let status = mapToolStatus(AgentJSON.string(item, "status"), phase: phase, exitCode: nil)
            let activity = AgentToolActivity(
                id: id,
                name: "file_change",
                summary: summary.isEmpty ? "file_change" : summary,
                status: status,
                isError: status == .failed || status == .declined
            )
            var events = [wrapToolEvent(activity, phase: phase)]
            if phase == .completed && status == .completed && !edits.isEmpty {
                events.append(.fileEdited(edits))
            }
            return events

        case "mcp_tool_call":
            let tool = AgentJSON.string(item, "tool") ?? "mcp_tool_call"
            let server = AgentJSON.string(item, "server")
            let summary = server.map { "\($0)/\(tool)" } ?? tool
            let status = mapToolStatus(AgentJSON.string(item, "status"), phase: phase, exitCode: nil)
            let activity = AgentToolActivity(
                id: id,
                name: tool,
                summary: summary,
                status: status,
                isError: status == .failed
            )
            return [wrapToolEvent(activity, phase: phase)]

        case "web_search":
            let query = AgentJSON.string(item, "query") ?? "web_search"
            let status: AgentToolStatus = phase == .completed ? .completed : .running
            let activity = AgentToolActivity(id: id, name: "web_search", summary: query, status: status)
            return [wrapToolEvent(activity, phase: phase)]

        case "error":
            if let message = AgentJSON.string(item, "message"), !message.isEmpty {
                return [.warning(message)]
            }
            return []

        default:
            return []
        }
    }

    private func wrapToolEvent(_ activity: AgentToolActivity, phase: ItemPhase) -> AgentEvent {
        switch phase {
        case .started: return .toolStarted(activity)
        case .updated: return .toolUpdated(activity)
        case .completed: return .toolCompleted(activity)
        }
    }

    private func mapToolStatus(_ raw: String?, phase: ItemPhase, exitCode: Int?) -> AgentToolStatus {
        switch raw {
        case "in_progress", "inProgress": return .running
        case "completed": return .completed
        case "failed": return .failed
        case "declined": return .declined
        default:
            if phase == .completed {
                if let exitCode, exitCode != 0 { return .failed }
                return .completed
            }
            return .running
        }
    }

    private func parseExecFileChanges(_ rawChanges: [Any]) -> [AgentFileEdit] {
        rawChanges.compactMap { entry -> AgentFileEdit? in
            guard let dict = entry as? [String: Any],
                  let path = AgentJSON.string(dict, "path") else {
                return nil
            }
            let kind: AgentFileEditKind
            switch AgentJSON.string(dict, "kind") {
            case "add": kind = .create
            case "delete": kind = .delete
            default: kind = .update
            }
            return AgentFileEdit(path: path, kind: kind)
        }
    }

    private func parseUsage(_ usage: [String: Any]?) -> AgentUsage? {
        guard let usage else { return nil }
        return AgentUsage(
            inputTokens: AgentJSON.int(usage, "input_tokens") ?? 0,
            outputTokens: AgentJSON.int(usage, "output_tokens") ?? 0,
            cachedInputTokens: AgentJSON.int(usage, "cached_input_tokens") ?? 0,
            costUSD: nil
        )
    }
}

/// Parses `codex app-server --stdio` JSON-RPC 2.0 output (verified against codex-cli 0.171.0).
public struct CodexAppServerEventParser: AgentStreamParser {
    public let provider: AgentProvider = .codex

    private var sawTerminalEvent = false

    public init() {}

    public mutating func parseStdoutLine(_ line: String) -> [AgentEvent] {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        guard let object = AgentJSON.parseObject(trimmed) else {
            return [.warning("Unparsed Codex app-server output: \(trimmed)")]
        }
        guard let method = AgentJSON.string(object, "method") else {
            // JSON-RPC response to a client request (e.g. initialize, thread/start, turn/start).
            if let error = AgentJSON.dict(object, "error"),
               let message = AgentJSON.string(error, "message") {
                return [.failed(kind: classifyCodexError(message, fallback: .protocolError), message: message)]
            }
            return []
        }

        let params = AgentJSON.dict(object, "params") ?? [:]

        // Server requests carry both `id` and `method` (e.g. interactive approval prompts).
        if let requestID = AgentJSON.stringID(object, "id") {
            return parseServerRequest(id: requestID, method: method, params: params)
        }

        // Notifications carry `method` without `id`.
        switch method {
        case "thread/started":
            if let thread = AgentJSON.dict(params, "thread"),
               let threadID = AgentJSON.string(thread, "id") {
                return [.sessionStarted(sessionID: threadID, model: nil, permissionMode: nil)]
            }
            return []

        case "turn/started":
            let turnID = AgentJSON.dict(params, "turn").flatMap { AgentJSON.string($0, "id") }
            return [.turnStarted(turnID: turnID)]

        case "item/agentMessage/delta":
            guard let delta = AgentJSON.string(params, "delta"), !delta.isEmpty else { return [] }
            return [.assistantTextDelta(messageID: AgentJSON.string(params, "itemId"), text: delta)]

        case "item/started":
            return parseAppServerItem(params, completed: false)

        case "item/completed":
            return parseAppServerItem(params, completed: true)

        case "serverRequest/resolved":
            guard let requestID = AgentJSON.stringID(params, "requestId") else { return [] }
            return [.approvalResolved(id: requestID)]

        case "turn/completed":
            sawTerminalEvent = true
            let turn = AgentJSON.dict(params, "turn")
            let status = turn.flatMap { AgentJSON.string($0, "status") } ?? "completed"
            switch status {
            case "interrupted":
                return [.cancelled(message: nil)]
            case "failed":
                let message = turn
                    .flatMap { AgentJSON.dict($0, "error") }
                    .flatMap { AgentJSON.string($0, "message") }
                    ?? "Codex turn failed."
                return [.failed(kind: classifyCodexError(message), message: message)]
            default:
                return [.turnCompleted(summary: nil, usage: nil)]
            }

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
        case .exited(let code):
            if !sawTerminalEvent {
                sawTerminalEvent = true
                return [.failed(kind: .processFailed, message: "Codex app-server exited with status \(code).")]
            }
            return []
        case .signaled(let sig):
            if !sawTerminalEvent {
                sawTerminalEvent = true
                return [.failed(kind: .processFailed, message: "Codex app-server terminated by signal \(sig).")]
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

    private func parseServerRequest(id: String, method: String, params: [String: Any]) -> [AgentEvent] {
        switch method {
        case "item/commandExecution/requestApproval":
            let command = AgentJSON.string(params, "command") ?? "Command"
            let reason = AgentJSON.string(params, "reason") ?? AgentJSON.string(params, "cwd")
            let allowsSession = hasSessionDecision(params["availableDecisions"])
            return [.approvalRequested(AgentApprovalRequest(
                id: id,
                kind: .command,
                toolName: "Command",
                summary: command,
                detail: reason,
                allowsSessionGrant: allowsSession
            ))]

        case "item/fileChange/requestApproval":
            let summary = AgentJSON.string(params, "grantRoot") ?? "File changes"
            let reason = AgentJSON.string(params, "reason")
            return [.approvalRequested(AgentApprovalRequest(
                id: id,
                kind: .fileEdit,
                toolName: "Edit",
                summary: summary,
                detail: reason,
                allowsSessionGrant: true
            ))]

        case "item/permissions/requestApproval":
            let reason = AgentJSON.string(params, "reason")
            return [.approvalRequested(AgentApprovalRequest(
                id: id,
                kind: .tool,
                toolName: "Permissions",
                summary: reason ?? "Additional permissions requested",
                detail: reason,
                allowsSessionGrant: true
            ))]

        case "item/tool/requestUserInput":
            guard let rawQuestions = AgentJSON.array(params, "questions") else { return [] }
            let questions: [AgentUserInputQuestion] = rawQuestions.compactMap { item in
                guard let dict = item as? [String: Any],
                      let qid = AgentJSON.string(dict, "id"), !qid.isEmpty,
                      let question = AgentJSON.string(dict, "question"), !question.isEmpty else {
                    return nil
                }
                let header = AgentJSON.string(dict, "header")
                let isOther = AgentJSON.bool(dict, "isOther") ?? false
                let isSecret = AgentJSON.bool(dict, "isSecret") ?? false
                let options = (AgentJSON.array(dict, "options") ?? []).compactMap { rawOpt -> AgentUserInputOption? in
                    guard let opt = rawOpt as? [String: Any],
                          let label = AgentJSON.string(opt, "label"), !label.isEmpty else {
                        return nil
                    }
                    let description = AgentJSON.string(opt, "description")
                    return AgentUserInputOption(
                        label: label,
                        description: description?.isEmpty == true ? nil : description
                    )
                }
                return AgentUserInputQuestion(
                    id: qid,
                    header: header?.isEmpty == true ? nil : header,
                    question: question,
                    options: options,
                    allowsMultiple: false,
                    allowsOther: options.isEmpty || isOther,
                    isSecret: isSecret,
                    isRequired: false
                )
            }
            guard !questions.isEmpty else { return [] }
            return [.userInputRequested(AgentUserInputRequest(id: id, title: nil, questions: questions))]

        default:
            return []
        }
    }

    private func parseAppServerItem(_ params: [String: Any], completed: Bool) -> [AgentEvent] {
        guard let item = AgentJSON.dict(params, "item"),
              let itemType = AgentJSON.string(item, "type") else {
            return []
        }
        let id = AgentJSON.string(item, "id") ?? UUID().uuidString

        switch itemType {
        case "agentMessage":
            guard completed,
                  let text = AgentJSON.string(item, "text"),
                  !text.isEmpty else {
                return []
            }
            return [.assistantMessage(messageID: id, text: text)]

        case "commandExecution":
            let command = AgentJSON.string(item, "command") ?? "command"
            let output = AgentJSON.string(item, "aggregatedOutput")
            let exitCode = AgentJSON.int(item, "exitCode")
            let rawStatus = AgentJSON.string(item, "status")
            let status: AgentToolStatus
            switch rawStatus {
            case "completed": status = .completed
            case "failed": status = .failed
            case "declined": status = .declined
            case "inProgress": status = .running
            default: status = completed ? .completed : .running
            }
            let activity = AgentToolActivity(
                id: id,
                name: "Command",
                summary: command,
                status: status,
                output: output?.isEmpty == true ? nil : output,
                exitCode: exitCode,
                isError: status == .failed || status == .declined
            )
            return [completed ? .toolCompleted(activity) : .toolStarted(activity)]

        case "fileChange":
            let edits = parseAppServerFileChanges(AgentJSON.array(item, "changes") ?? [])
            let summary = edits.map(\.path).joined(separator: ", ")
            let rawStatus = AgentJSON.string(item, "status")
            let status: AgentToolStatus
            switch rawStatus {
            case "completed": status = .completed
            case "failed": status = .failed
            case "declined": status = .declined
            default: status = completed ? .completed : .running
            }
            let activity = AgentToolActivity(
                id: id,
                name: "Edit",
                summary: summary.isEmpty ? "File changes" : summary,
                status: status,
                isError: status == .failed || status == .declined
            )
            var events: [AgentEvent] = [completed ? .toolCompleted(activity) : .toolStarted(activity)]
            if completed && status == .completed && !edits.isEmpty {
                events.append(.fileEdited(edits))
            }
            return events

        default:
            return []
        }
    }

    private func parseAppServerFileChanges(_ rawChanges: [Any]) -> [AgentFileEdit] {
        rawChanges.compactMap { entry -> AgentFileEdit? in
            guard let dict = entry as? [String: Any],
                  let path = AgentJSON.string(dict, "path") else {
                return nil
            }
            let kindType = AgentJSON.dict(dict, "kind").flatMap { AgentJSON.string($0, "type") }
                ?? AgentJSON.string(dict, "kind")
            let kind: AgentFileEditKind
            switch kindType {
            case "add": kind = .create
            case "delete": kind = .delete
            default: kind = .update
            }
            return AgentFileEdit(path: path, kind: kind, diff: AgentJSON.string(dict, "diff"))
        }
    }

    private func hasSessionDecision(_ raw: Any?) -> Bool {
        guard let list = raw as? [Any] else { return false }
        return list.contains { ($0 as? String) == "acceptForSession" }
    }
}

func classifyCodexError(_ message: String, fallback: AgentFailureKind = .other) -> AgentFailureKind {
    let lower = message.lowercased()
    if lower.contains("401 unauthorized")
        || lower.contains("missing bearer")
        || lower.contains("not logged in")
        || lower.contains("invalid_api_key") {
        return .missingLogin
    }
    if lower.contains("thread not found")
        || lower.contains("no rollout found")
        || lower.contains("session not found")
        || lower.contains("unknown thread")
        || lower.contains("no such thread") {
        return .sessionNotFound
    }
    if lower.contains("429") || lower.contains("rate limit") {
        return .rateLimited
    }
    return fallback
}
