import Foundation

/// Supported local coding-agent CLI providers.
public enum AgentProvider: String, Codable, Hashable, Sendable, CaseIterable {
    case claude
    case codex
    case antigravity

    public var descriptor: AgentProviderDescriptor { .descriptor(for: self) }

    public var displayName: String { descriptor.displayName }

    public var defaultExecutableName: String { descriptor.defaultExecutableName ?? rawValue }

    /// Whether a running turn accepts steering messages mid-reply instead of queueing them.
    public var supportsSteering: Bool { descriptor.supportsSteering }

    /// Interactive command to run in a Pre terminal (Step 13) when the provider is signed out.
    public var signInCommand: [String] { descriptor.signInCommand }

    /// Non-interactive command that reports authentication state.
    public var authStatusCommand: [String] { descriptor.authStatusCommand }

    /// User-facing guidance when the configured executable isn't found on launch.
    public func missingExecutableMessage(_ executable: String) -> String {
        descriptor.missingExecutableMessage(executable)
    }
}

/// Authentication state probed from an installed agent CLI.
public enum AgentAuthState: Equatable, Sendable {
    case authenticated(detail: String?)
    case unauthenticated(signInCommand: [String], message: String?)
    case unknown(String)
}

/// Parsers for each provider's non-interactive auth-status command output.
public enum AgentAuthProbe {
    /// Parses `claude auth status` JSON output (Claude Code 2.1.329).
    /// Exit code 0 with `"loggedIn": true` is authenticated; exit code 1 with `"loggedIn": false` is unauthenticated.
    public static func parseClaudeStatus(stdout: String, stderr: String = "", exitCode: Int32) -> AgentAuthState {
        if let data = stdout.data(using: .utf8),
           let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let loggedIn = object["loggedIn"] as? Bool {
            if loggedIn {
                let method = object["authMethod"] as? String
                let plan = object["planTier"] as? String ?? object["subscriptionType"] as? String
                let parts = [method, plan].compactMap { $0?.isEmpty == false ? $0 : nil }
                return .authenticated(detail: parts.isEmpty ? nil : parts.joined(separator: " · "))
            }
            return .unauthenticated(
                signInCommand: AgentProvider.claude.signInCommand,
                message: "Not logged in to Claude Code."
            )
        }
        let message = [stdout, stderr]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first(where: { !$0.isEmpty }) ?? "Unable to determine Claude auth status (exit \(exitCode))."
        return .unknown(message)
    }

    /// Parses `codex login status` output (codex-cli 0.171.0).
    /// Exit 0 prints e.g. `Logged in using ChatGPT`; exit 1 prints `Not logged in`.
    public static func parseCodexStatus(stdout: String, stderr: String = "", exitCode: Int32) -> AgentAuthState {
        let combined = [stdout, stderr]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
        let lowered = combined.lowercased()
        if exitCode == 0 && lowered.contains("logged in") && !lowered.contains("not logged in") {
            return .authenticated(detail: combined.isEmpty ? nil : combined)
        }
        if lowered.contains("not logged in") {
            return .unauthenticated(
                signInCommand: AgentProvider.codex.signInCommand,
                message: combined
            )
        }
        if exitCode == 0 {
            return .authenticated(detail: combined.isEmpty ? nil : combined)
        }
        return .unknown(combined.isEmpty ? "codex login status exited \(exitCode)." : combined)
    }
}

/// Token and cost accounting reported at the end of a turn.
public struct AgentUsage: Equatable, Sendable {
    public var inputTokens: Int
    public var outputTokens: Int
    public var cachedInputTokens: Int
    public var costUSD: Double?

    public init(
        inputTokens: Int = 0,
        outputTokens: Int = 0,
        cachedInputTokens: Int = 0,
        costUSD: Double? = nil
    ) {
        self.inputTokens = inputTokens
        self.outputTokens = outputTokens
        self.cachedInputTokens = cachedInputTokens
        self.costUSD = costUSD
    }
}

/// Execution status of a single agent tool call or command.
public enum AgentToolStatus: String, Equatable, Sendable {
    case running
    case completed
    case failed
    case declined
}

/// Type of file modification reported by an agent.
public enum AgentFileEditKind: String, Equatable, Sendable {
    case create
    case update
    case delete
}

/// A file modification reported by an agent event stream.
public struct AgentFileEdit: Equatable, Sendable {
    public var path: String
    public var kind: AgentFileEditKind
    public var diff: String?

    public init(path: String, kind: AgentFileEditKind, diff: String? = nil) {
        self.path = path
        self.kind = kind
        self.diff = diff
    }
}

/// Normalized tool/command activity emitted by either provider.
public struct AgentToolActivity: Equatable, Sendable {
    public var id: String
    public var name: String
    public var summary: String
    public var status: AgentToolStatus
    public var output: String?
    public var exitCode: Int?
    public var isError: Bool

    public init(
        id: String,
        name: String,
        summary: String,
        status: AgentToolStatus,
        output: String? = nil,
        exitCode: Int? = nil,
        isError: Bool = false
    ) {
        self.id = id
        self.name = name
        self.summary = summary
        self.status = status
        self.output = output
        self.exitCode = exitCode
        self.isError = isError
    }
}

/// Category of interactive approval requested by an agent host protocol.
public enum AgentApprovalKind: String, Equatable, Sendable {
    case command
    case fileEdit
    case tool
}

/// An interactive approval prompt that the host (Pre) can answer.
public struct AgentApprovalRequest: Equatable, Sendable {
    public var id: String
    public var kind: AgentApprovalKind
    public var toolName: String
    public var summary: String
    public var detail: String?
    public var allowsSessionGrant: Bool

    public init(
        id: String,
        kind: AgentApprovalKind,
        toolName: String,
        summary: String,
        detail: String? = nil,
        allowsSessionGrant: Bool = false
    ) {
        self.id = id
        self.kind = kind
        self.toolName = toolName
        self.summary = summary
        self.detail = detail
        self.allowsSessionGrant = allowsSessionGrant
    }

    /// For a simple single-program command (after unwrapping a shell launcher such as Codex's
    /// `/bin/zsh -lc '...'`), returns its program name. Returns `nil` for non-commands, compound
    /// shell expressions (`&&`, `;`, `|`, redirection, subshells, newlines), or shell/launcher
    /// wrappers (`sh`, `bash`, `zsh`, `cd`, `env`, etc.) so Pre never over-broadly auto-approves.
    public var sessionGrantProgram: String? {
        guard kind == .command else { return nil }
        let command = Self.unwrapShellCommand(summary.trimmingCharacters(in: .whitespacesAndNewlines))
        guard !command.isEmpty else { return nil }
        let compoundTokens = ["&&", "||", ";", "|", "`", "$(", ">", "<", "\n", "\r"]
        if compoundTokens.contains(where: { command.contains($0) }) { return nil }
        guard let first = command.split(whereSeparator: \.isWhitespace).first.map(String.init), !first.isEmpty else {
            return nil
        }
        let base = URL(fileURLWithPath: first).lastPathComponent
        let unsafeWrappers: Set<String> = ["sh", "bash", "zsh", "fish", "dash", "ksh", "cd", "env", "eval", "exec", "xargs", "sudo"]
        guard !unsafeWrappers.contains(base) else { return nil }
        return first
    }

    /// What Allow for Session covers when Pre remembers the grant itself: the same tool, or
    /// for simple commands the same program (`git status` → every simple `git` command). Compound
    /// or wrapped commands fall back to an exact-command key.
    public var sessionGrantKey: String {
        guard kind == .command else { return "\(kind):\(toolName)" }
        if let program = sessionGrantProgram {
            return "command:\(toolName):\(program)"
        }
        let trimmed = summary.trimmingCharacters(in: .whitespacesAndNewlines)
        return "command:\(toolName):exact:\(trimmed)"
    }

    private static func unwrapShellCommand(_ command: String) -> String {
        let parts = command.split(maxSplits: 2, omittingEmptySubsequences: true, whereSeparator: \.isWhitespace)
        guard parts.count == 3 else { return command }
        let shell = URL(fileURLWithPath: String(parts[0])).lastPathComponent
        guard ["sh", "bash", "zsh", "fish", "dash"].contains(shell) else { return command }
        let flag = String(parts[1])
        guard flag == "-c" || flag == "-lc" || flag == "-cl" else { return command }
        let body = String(parts[2]).trimmingCharacters(in: .whitespacesAndNewlines)
        if body.count >= 2, body.first == "'", body.last == "'" {
            let inner = String(body.dropFirst().dropLast())
            if !inner.contains("'") { return inner.trimmingCharacters(in: .whitespacesAndNewlines) }
        }
        if body.count >= 2, body.first == "\"", body.last == "\"" {
            let inner = String(body.dropFirst().dropLast())
            if !inner.contains("\"") { return inner.trimmingCharacters(in: .whitespacesAndNewlines) }
        }
        return command
    }
}

/// User response to an interactive `AgentApprovalRequest`.
public enum AgentApprovalDecision: String, Equatable, Sendable {
    case approveOnce
    case approveForSession
    case deny
    case cancel
}

/// A selectable choice for an `AgentUserInputQuestion`.
public struct AgentUserInputOption: Equatable, Sendable {
    public var value: String
    public var label: String
    public var description: String?

    public init(value: String? = nil, label: String, description: String? = nil) {
        self.value = value ?? label
        self.label = label
        self.description = description
    }
}

/// One question in an interactive `AgentUserInputRequest`.
public struct AgentUserInputQuestion: Equatable, Sendable, Identifiable {
    public var id: String
    public var header: String?
    public var question: String
    public var options: [AgentUserInputOption]
    public var allowsMultiple: Bool
    public var allowsOther: Bool
    public var isSecret: Bool
    public var isRequired: Bool

    public init(
        id: String,
        header: String? = nil,
        question: String,
        options: [AgentUserInputOption] = [],
        allowsMultiple: Bool = false,
        allowsOther: Bool = true,
        isSecret: Bool = false,
        isRequired: Bool = false
    ) {
        self.id = id
        self.header = header
        self.question = question
        self.options = options
        self.allowsMultiple = allowsMultiple
        self.allowsOther = allowsOther
        self.isSecret = isSecret
        self.isRequired = isRequired
    }
}

/// An interactive question prompt from an agent (Claude `AskUserQuestion`, Codex
/// `item/tool/requestUserInput`, Antigravity ACP `elicitation/create`).
public struct AgentUserInputRequest: Equatable, Sendable, Identifiable {
    public var id: String
    public var title: String?
    public var questions: [AgentUserInputQuestion]

    public init(id: String, title: String? = nil, questions: [AgentUserInputQuestion]) {
        self.id = id
        self.title = title
        self.questions = questions
    }
}

/// User response to an `AgentUserInputRequest`: submitted answers keyed by question `id`,
/// or cancelled.
public enum AgentUserInputResponse: Equatable, Sendable {
    case submitted([String: [String]])
    case cancelled
}

/// A non-interactive permission denial reported by the provider.
public struct AgentPermissionDenial: Equatable, Sendable {
    public var toolName: String
    public var toolUseID: String?
    public var summary: String

    public init(toolName: String, toolUseID: String? = nil, summary: String) {
        self.toolName = toolName
        self.toolUseID = toolUseID
        self.summary = summary
    }
}

/// Classified failure category for UI guidance (e.g. offering Sign In vs Retry).
public enum AgentFailureKind: String, Equatable, Sendable {
    case missingLogin
    /// The CLI isn't installed or isn't on PATH.
    case missingExecutable
    /// A saved session/thread ID could not be resumed because the provider no longer has it.
    case sessionNotFound
    case rateLimited
    case permissionDenied
    case processFailed
    case protocolError
    case other
}

/// Provider-neutral event stream consumed by chat views, badges, and change review.
public enum AgentEvent: Equatable, Sendable {
    case sessionStarted(sessionID: String, model: String?, permissionMode: String?)
    case turnStarted(turnID: String?)
    case assistantTextDelta(messageID: String?, text: String)
    case assistantMessage(messageID: String?, text: String)
    case toolStarted(AgentToolActivity)
    case toolUpdated(AgentToolActivity)
    case toolCompleted(AgentToolActivity)
    case fileEdited([AgentFileEdit])
    case approvalRequested(AgentApprovalRequest)
    case approvalResolved(id: String)
    case userInputRequested(AgentUserInputRequest)
    case userInputResolved(id: String)
    case permissionDenied(AgentPermissionDenial)
    case stderr(String)
    case warning(String)
    case turnCompleted(summary: String?, usage: AgentUsage?)
    case failed(kind: AgentFailureKind, message: String)
    case cancelled(message: String?)
    /// The models the CLI offers (Claude's `initialize` response), for the composer's model picker.
    case modelsReported([AgentModelOption])
    /// Latest 5-hour and weekly rate-limit usage reported by the provider.
    case rateLimitsReported(AgentRateLimitSnapshot)

    /// Returns a copy with paths inside `folders` (each with trailing `/`) shortened to relative paths.
    public func relativized(to folders: Set<String>) -> AgentEvent {
        func relative(_ path: String) -> String {
            folders.first(where: path.hasPrefix).map { String(path.dropFirst($0.count)) } ?? path
        }
        switch self {
        case let .fileEdited(edits):
            return .fileEdited(edits.map { edit in
                var edit = edit
                edit.path = relative(edit.path)
                return edit
            })
        case let .toolStarted(tool):
            var tool = tool
            tool.summary = relative(tool.summary)
            return .toolStarted(tool)
        case let .toolUpdated(tool):
            var tool = tool
            tool.summary = relative(tool.summary)
            return .toolUpdated(tool)
        case let .toolCompleted(tool):
            var tool = tool
            tool.summary = relative(tool.summary)
            return .toolCompleted(tool)
        case let .approvalRequested(request):
            var request = request
            request.summary = relative(request.summary)
            if let detail = request.detail { request.detail = relative(detail) }
            return .approvalRequested(request)
        case let .permissionDenied(denial):
            var denial = denial
            denial.summary = relative(denial.summary)
            return .permissionDenied(denial)
        default:
            return self
        }
    }

    /// Maps a `ProcessRunner` "Executable not found" failure to `.missingExecutable` with provider guidance.
    public func mappingMissingExecutable(provider: AgentProvider, executable: String) -> AgentEvent {
        if case let .failed(.processFailed, message) = self, message.hasPrefix("Executable not found") {
            return .failed(kind: .missingExecutable, message: provider.missingExecutableMessage(executable))
        }
        return self
    }
}

/// Sidebar smart-entry badge derived from run lifecycle and review status.
/// Running state is kept separate from whether edits have been reviewed.
public enum AgentBadgeState: String, Equatable, Sendable {
    case idle
    case running
    case needsYou
    case review
    case done
    case failed
}

/// Lightweight reducer proving that `AgentEvent` drives session ID, approval, edit tracking,
/// and sidebar badge state consistently across providers.
public struct AgentRunState: Equatable, Sendable {
    public var sessionID: String?
    public var model: String?
    public var permissionMode: String?
    public var isRunning: Bool
    public var hasCompletedTurn: Bool
    public var wasCancelled: Bool
    public var lastFailure: (kind: AgentFailureKind, message: String)?
    public var pendingApprovals: [AgentApprovalRequest]
    public var pendingUserInputs: [AgentUserInputRequest]
    public var permissionDenials: [AgentPermissionDenial]
    public var touchedFiles: [String]
    public var hasUnreviewedEdits: Bool
    public var lastUsage: AgentUsage?
    public var stderrLines: [String]
    public var warnings: [String]

    public static func == (lhs: AgentRunState, rhs: AgentRunState) -> Bool {
        lhs.sessionID == rhs.sessionID
            && lhs.model == rhs.model
            && lhs.permissionMode == rhs.permissionMode
            && lhs.isRunning == rhs.isRunning
            && lhs.hasCompletedTurn == rhs.hasCompletedTurn
            && lhs.wasCancelled == rhs.wasCancelled
            && lhs.lastFailure?.kind == rhs.lastFailure?.kind
            && lhs.lastFailure?.message == rhs.lastFailure?.message
            && lhs.pendingApprovals == rhs.pendingApprovals
            && lhs.pendingUserInputs == rhs.pendingUserInputs
            && lhs.permissionDenials == rhs.permissionDenials
            && lhs.touchedFiles == rhs.touchedFiles
            && lhs.hasUnreviewedEdits == rhs.hasUnreviewedEdits
            && lhs.lastUsage == rhs.lastUsage
            && lhs.stderrLines == rhs.stderrLines
            && lhs.warnings == rhs.warnings
    }

    public init(isRunning: Bool = false) {
        self.sessionID = nil
        self.model = nil
        self.permissionMode = nil
        self.isRunning = isRunning
        self.hasCompletedTurn = false
        self.wasCancelled = false
        self.lastFailure = nil
        self.pendingApprovals = []
        self.pendingUserInputs = []
        self.permissionDenials = []
        self.touchedFiles = []
        self.hasUnreviewedEdits = false
        self.lastUsage = nil
        self.stderrLines = []
        self.warnings = []
    }

    public var badge: AgentBadgeState {
        if !pendingApprovals.isEmpty || !pendingUserInputs.isEmpty {
            return .needsYou
        }
        if isRunning {
            return .running
        }
        if lastFailure != nil {
            return .failed
        }
        if hasUnreviewedEdits {
            return .review
        }
        if hasCompletedTurn || wasCancelled {
            return .done
        }
        return .idle
    }

    public mutating func apply(_ event: AgentEvent) {
        switch event {
        case let .sessionStarted(sessionID, model, permissionMode):
            self.sessionID = sessionID
            if let model { self.model = model }
            if let permissionMode { self.permissionMode = permissionMode }
            self.isRunning = true

        case .turnStarted:
            self.isRunning = true
            self.wasCancelled = false
            self.lastFailure = nil

        case .assistantTextDelta, .assistantMessage, .toolStarted, .toolUpdated, .toolCompleted:
            break

        case let .fileEdited(edits):
            for edit in edits where !touchedFiles.contains(edit.path) {
                touchedFiles.append(edit.path)
            }
            if !edits.isEmpty {
                hasUnreviewedEdits = true
            }

        case let .approvalRequested(request):
            if !pendingApprovals.contains(where: { $0.id == request.id }) {
                pendingApprovals.append(request)
            }

        case let .approvalResolved(id):
            pendingApprovals.removeAll { $0.id == id }

        case let .userInputRequested(request):
            if !pendingUserInputs.contains(where: { $0.id == request.id }) {
                pendingUserInputs.append(request)
            }

        case let .userInputResolved(id):
            pendingUserInputs.removeAll { $0.id == id }

        case let .permissionDenied(denial):
            permissionDenials.append(denial)

        case let .stderr(line):
            stderrLines.append(line)

        case let .warning(message):
            warnings.append(message)

        case let .turnCompleted(_, usage):
            self.isRunning = false
            self.hasCompletedTurn = true
            self.pendingApprovals.removeAll()
            self.pendingUserInputs.removeAll()
            if let usage { self.lastUsage = usage }

        case let .failed(kind, message):
            self.isRunning = false
            self.pendingApprovals.removeAll()
            self.pendingUserInputs.removeAll()
            self.lastFailure = (kind, message)

        case .cancelled:
            self.isRunning = false
            self.wasCancelled = true
            self.pendingApprovals.removeAll()
            self.pendingUserInputs.removeAll()

        case .modelsReported, .rateLimitsReported:
            break
        }
    }

    public mutating func apply(_ events: [AgentEvent]) {
        for event in events {
            apply(event)
        }
    }

    public mutating func markEditsReviewed() {
        hasUnreviewedEdits = false
    }
}
