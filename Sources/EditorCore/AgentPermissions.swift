import Foundation

/// How much autonomy an agent has in a chat. Pre enforces it through each provider's own
/// permission flags and protocol settings, not by asking the model.
public enum AgentPermissionLevel: String, Codable, Hashable, Sendable, CaseIterable, Identifiable {
    /// Reads files and answers; never edits files or runs commands.
    case readOnly
    /// Reads files freely; asks before editing files or running commands.
    case ask
    /// Applies file edits automatically; asks before running commands.
    case acceptEdits
    /// Lets the provider decide which actions can run automatically.
    case auto
    /// Edits files and runs commands without asking, outside the workspace too.
    case fullAccess

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .readOnly: "Read-only"
        case .ask: "Ask"
        case .acceptEdits: "Accept Edits"
        case .auto: "Auto"
        case .fullAccess: "Full Access"
        }
    }

    public var shortName: String { displayName }

    public var symbolName: String {
        switch self {
        case .readOnly: "eye"
        case .ask: "hand.raised"
        case .acceptEdits: "pencil"
        case .auto: "bolt"
        case .fullAccess: "exclamationmark.shield"
        }
    }

    public var summary: String {
        switch self {
        case .readOnly: "Reads files and answers; never edits files or runs commands."
        case .ask: "Reads freely; asks before editing files or running commands."
        case .acceptEdits: "Applies file edits automatically; asks before running commands."
        case .auto: "Lets the provider decide which actions can run automatically."
        case .fullAccess: "Edits files and runs commands without asking, with no sandbox."
        }
    }

    /// `summary` as it applies on `provider`. Codex has no level that accepts edits but asks
    /// before commands: Accept Edits maps to `on-request`, which runs sandboxed commands freely.
    public func summary(on provider: ChatProvider, codexSandbox: CodexSandboxMode = .workspaceWrite) -> String {
        if self == .auto {
            switch provider {
            case .codex:
                switch codexSandbox {
                case .dangerFullAccess: return "Full Access allows edits outside the workspace and commands without approval."
                case .workspaceWrite: return "Runs commands and can edit workspace files without approval."
                case .readOnly: return "Runs commands without approval under the read-only sandbox."
                }
            case .claude: return "Claude decides which actions are safe to run without asking."
            case .antigravity: return "Approves edits and safe commands automatically. Asks before irreversible actions."
            default: return summary
            }
        }
        if self == .fullAccess {
            switch provider {
            case .codex: return "Runs commands and edits anywhere without approval, with no sandbox."
            case .claude: return "Runs every action without asking, except what your Claude settings deny."
            case .antigravity: return "Auto mode, and Pre allows every action Antigravity asks about."
            default: return summary
            }
        }
        if self == .acceptEdits, provider == .codex {
            return "Applies file edits and runs commands inside the sandbox without asking; asks only to go outside it."
        }
        return summary
    }

    public var isReadOnly: Bool { self == .readOnly }
}

/// Translates Pre's unified `AgentPermissionLevel` into each provider's native flags,
/// approval policies, and sandboxes.
public enum AgentPermissionManager {
    /// Tools a read-only Claude turn disables on top of plan mode, so even an approved prompt
    /// can't edit or leave plan mode (Claude Code 2.1.329 tool names).
    public static let claudeReadOnlyDisallowedTools = ["Edit", "Write", "NotebookEdit", "Bash", "ExitPlanMode"]

    /// Claude Code `--permission-mode` for `level`.
    public static func claudeMode(for level: AgentPermissionLevel) -> ClaudePermissionMode {
        switch level {
        case .readOnly: .plan
        case .ask: .manual
        case .acceptEdits: .acceptEdits
        case .auto: .auto
        case .fullAccess: .bypassPermissions
        }
    }

    /// Claude Code `--disallowedTools` for `level`.
    public static func claudeDisallowedTools(for level: AgentPermissionLevel) -> [String] {
        level.isReadOnly ? claudeReadOnlyDisallowedTools : []
    }

    /// Codex sandbox mode for `level`, bounded by the configured `agent.codex.sandbox` ceiling.
    public static func codexSandbox(for level: AgentPermissionLevel, configured: CodexSandboxMode) -> CodexSandboxMode {
        switch level {
        case .readOnly: .readOnly
        case .fullAccess: .dangerFullAccess
        default: configured
        }
    }

    /// Codex `approvalPolicy` for `level`.
    public static func codexApprovalPolicy(for level: AgentPermissionLevel) -> CodexApprovalPolicy {
        switch level {
        case .readOnly, .ask: .untrusted
        case .acceptEdits: .onRequest
        case .auto, .fullAccess: .never
        }
    }

    /// Antigravity ACP `mode` config value for `level`. agy 1.5.18 has no full-access mode, so
    /// Full Access runs in `auto` and Pre allows every permission request itself.
    public static func antigravityMode(for level: AgentPermissionLevel) -> String {
        switch level {
        case .readOnly: "plan"
        case .ask: "default"
        case .acceptEdits: "accept-edits"
        case .auto, .fullAccess: "auto"
        }
    }
}
