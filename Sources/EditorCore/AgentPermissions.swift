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

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .readOnly: "Read-only"
        case .ask: "Ask"
        case .acceptEdits: "Accept Edits"
        case .auto: "Auto"
        }
    }

    public var shortName: String { displayName }

    public var symbolName: String {
        switch self {
        case .readOnly: "eye"
        case .ask: "hand.raised"
        case .acceptEdits: "pencil"
        case .auto: "bolt"
        }
    }

    public var summary: String {
        switch self {
        case .readOnly: "Reads files and answers; never edits files or runs commands."
        case .ask: "Reads freely; asks before editing files or running commands."
        case .acceptEdits: "Applies file edits automatically; asks before running commands."
        case .auto: "Lets the provider decide which actions can run automatically."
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
        if self == .acceptEdits, provider == .codex {
            return "Applies file edits and runs commands inside the sandbox without asking; asks only to go outside it."
        }
        return summary
    }

    public var isReadOnly: Bool { self == .readOnly }

    /// Why this permission level can't run on `provider`, or nil when it can.
    public func unavailableReason(on provider: ChatProvider) -> String? {
        guard !isReadOnly, !provider.canEdit else { return nil }
        return "\(provider.displayName) can't edit files or run commands."
    }
}

/// Translates Pre's unified `AgentPermissionLevel` into each provider's native flags,
/// approval policies, and sandboxes.
public enum AgentPermissionManager {
    /// Tools a read-only Claude turn disables on top of plan mode, so even an approved prompt
    /// can't edit or leave plan mode (Claude Code 2.1.329 tool names).
    public static let claudeReadOnlyDisallowedTools = ["Edit", "Write", "NotebookEdit", "Bash", "ExitPlanMode"]

    /// Parses `agent.permissionLevel` (defaulting to `.ask`) and clamps to `.readOnly` for
    /// providers that cannot edit files or run commands.
    public static func defaultPermission(from setting: String, for provider: ChatProvider) -> AgentPermissionLevel {
        let level = AgentPermissionLevel(rawValue: setting) ?? .ask
        return level.unavailableReason(on: provider) == nil ? level : .readOnly
    }

    /// Resolves `agent.defaultProvider`, falling back to `.fixture` when `.onDevice` is unavailable.
    public static func defaultProvider(preferred: String, onDeviceAvailable: Bool) -> ChatProvider {
        var provider = ChatProvider(rawValue: preferred) ?? .onDevice
        if provider == .onDevice, !onDeviceAvailable { provider = .fixture }
        return provider
    }

    /// Resolves the provider for plan chats (Start in Chat, Draft with Agent, Revise in Chat).
    /// Excludes `.onDevice` because AFM has no MCP plan tools or enough context for planning.
    public static func defaultPlanProvider(preferred: String) -> ChatProvider {
        if let provider = ChatProvider(rawValue: preferred), provider != .onDevice {
            return provider
        }
        return .claude
    }

    /// Claude Code `--permission-mode` for `level`.
    public static func claudeMode(for level: AgentPermissionLevel) -> ClaudePermissionMode {
        switch level {
        case .readOnly: .plan
        case .ask: .manual
        case .acceptEdits: .acceptEdits
        case .auto: .auto
        }
    }

    /// Claude Code `--disallowedTools` for `level`.
    public static func claudeDisallowedTools(for level: AgentPermissionLevel) -> [String] {
        level.isReadOnly ? claudeReadOnlyDisallowedTools : []
    }

    /// Codex sandbox mode for `level`, bounded by the configured `agent.codex.sandbox` ceiling.
    public static func codexSandbox(for level: AgentPermissionLevel, configured: CodexSandboxMode) -> CodexSandboxMode {
        level.isReadOnly ? .readOnly : configured
    }

    /// Codex `approvalPolicy` for `level`.
    public static func codexApprovalPolicy(for level: AgentPermissionLevel) -> CodexApprovalPolicy {
        switch level {
        case .readOnly, .ask: .untrusted
        case .acceptEdits: .onRequest
        case .auto: .never
        }
    }

    /// Antigravity ACP `mode` config value for `level`.
    public static func antigravityMode(for level: AgentPermissionLevel) -> String {
        switch level {
        case .readOnly: "plan"
        case .ask: "default"
        case .acceptEdits: "accept-edits"
        case .auto: "auto"
        }
    }
}
