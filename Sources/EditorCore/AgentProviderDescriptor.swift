import Foundation

/// How a provider receives Pre's bundled and pinned skills (PLAN step 19c).
public enum AgentSkillDelivery: String, Equatable, Sendable {
    /// Exposes a host plugin directory via `--plugin-dir` on launch; pinned skill bodies are
    /// also included in the prompt because stream-json has no structured per-turn skill field.
    case claudePluginDir
    /// Registers host skill roots via `skills/extraRoots/set` after `initialize`, and attaches
    /// file-backed pinned skills as `SkillUserInput` items on `turn/start`.
    case codexExtraRoots
    /// The CLI has no host skill-directory flag; Pre adds pinned skill text to the prompt.
    case promptInjection
    /// On-device model: Pre injects pinned skills and picks relevant skills within context budget.
    case onDevicePrompt
    /// Prototype/fixture provider: no skill delivery.
    case none

    /// Whether `AgentPromptBuilder` should inline file-backed pinned skills into the prompt text.
    public var inlinesPinnedSkillsInPrompt: Bool {
        switch self {
        case .claudePluginDir, .promptInjection: true
        case .codexExtraRoots, .onDevicePrompt, .none: false
        }
    }
}

/// Data description of a chat/agent provider (PLAN › Foundation › Agent framework, step 19c).
/// Centralizes provider names, capabilities, settings keys, default executable, launch spec,
/// skill delivery, default effort levels, built-in models, and pre-Send descriptions so callers
/// don't duplicate per-provider `switch` lists.
public struct AgentProviderDescriptor: Equatable, Sendable {
    public var provider: ChatProvider
    public var agentProvider: AgentProvider?
    public var displayName: String
    public var shortName: String
    public var canEdit: Bool
    public var supportsSteering: Bool
    public var defaultExecutableName: String?
    public var wireProtocol: AgentLaunchSpec.WireProtocol?
    public var defaultLaunchArguments: [String]
    public var binarySettingKey: SettingKey<String>?
    public var binarySettingLabel: String?
    public var installName: String?
    public var modelSettingKey: SettingKey<String>?
    public var effortSettingKey: SettingKey<String>?
    public var idleTimeoutSettingKey: SettingKey<Int>?
    public var defaultIdleTimeoutMinutes: Int
    public var signInCommand: [String]
    public var authStatusCommand: [String]
    public var defaultEffortLevels: [String]
    public var builtInModels: [AgentModelOption]
    public var skillDelivery: AgentSkillDelivery
    public var openFolderPrompt: String?

    public init(
        provider: ChatProvider,
        agentProvider: AgentProvider? = nil,
        displayName: String,
        shortName: String,
        canEdit: Bool,
        supportsSteering: Bool = false,
        defaultExecutableName: String? = nil,
        wireProtocol: AgentLaunchSpec.WireProtocol? = nil,
        defaultLaunchArguments: [String] = [],
        binarySettingKey: SettingKey<String>? = nil,
        binarySettingLabel: String? = nil,
        installName: String? = nil,
        modelSettingKey: SettingKey<String>? = nil,
        effortSettingKey: SettingKey<String>? = nil,
        idleTimeoutSettingKey: SettingKey<Int>? = nil,
        defaultIdleTimeoutMinutes: Int = 0,
        signInCommand: [String] = [],
        authStatusCommand: [String] = [],
        defaultEffortLevels: [String] = [],
        builtInModels: [AgentModelOption] = [],
        skillDelivery: AgentSkillDelivery,
        openFolderPrompt: String? = nil
    ) {
        self.provider = provider
        self.agentProvider = agentProvider
        self.displayName = displayName
        self.shortName = shortName
        self.canEdit = canEdit
        self.supportsSteering = supportsSteering
        self.defaultExecutableName = defaultExecutableName
        self.wireProtocol = wireProtocol
        self.defaultLaunchArguments = defaultLaunchArguments
        self.binarySettingKey = binarySettingKey
        self.binarySettingLabel = binarySettingLabel
        self.installName = installName
        self.modelSettingKey = modelSettingKey
        self.effortSettingKey = effortSettingKey
        self.idleTimeoutSettingKey = idleTimeoutSettingKey
        self.defaultIdleTimeoutMinutes = defaultIdleTimeoutMinutes
        self.signInCommand = signInCommand
        self.authStatusCommand = authStatusCommand
        self.defaultEffortLevels = defaultEffortLevels
        self.builtInModels = builtInModels
        self.skillDelivery = skillDelivery
        self.openFolderPrompt = openFolderPrompt
    }

    /// Builds an `AgentLaunchSpec` for CLI providers from this descriptor's wire protocol and defaults.
    public func launchSpec(executable: String, configProfile: String? = nil, skillFolders: [URL] = []) -> AgentLaunchSpec? {
        guard let agentProvider, let wireProtocol else { return nil }
        var args = defaultLaunchArguments
        if agentProvider == .codex, let configProfile, !configProfile.isEmpty {
            args += ["-c", "profile=" + AgentLaunchSpec.tomlString(configProfile)]
        }
        return AgentLaunchSpec(provider: agentProvider, executable: executable, arguments: args,
                               wireProtocol: wireProtocol, skillFolders: skillFolders)
    }

    /// User-facing guidance when the configured executable isn't found on launch.
    public func missingExecutableMessage(_ executable: String) -> String {
        let label = binarySettingLabel ?? "\(displayName) Binary"
        let tool = installName ?? displayName
        return "\(displayName) isn’t installed, or “\(executable)” isn’t on your PATH. Install \(tool), "
            + "or set Settings › Agents › \(label)."
    }

    /// What this provider sees and may do, in ordinary language, shown before the first message.
    public func permissionsSummary(
        permission: AgentPermissionLevel = .ask,
        claudeInteractiveApprovals: Bool = true,
        codexSandbox: CodexSandboxMode = .workspaceWrite
    ) -> String {
        switch provider {
        case .onDevice:
            return "Answers come from Apple's on-device model. It sees only your message, the context shown below and, for questions about Pre, a passage from the User Guide. It can't edit files or run commands."
        case .fixture:
            return "Replays a recorded transcript so you can try the chat view without a model. Ask it to fix or change something to see the review badge."
        case .codex:
            let effectiveSandbox = AgentPermissionManager.codexSandbox(for: permission, configured: codexSandbox)
            let behavior: String = switch permission {
            case .readOnly:
                "Permission Read-only: it reads files and answers, and any edit or command is declined automatically."
            case .ask:
                "Permission Ask: it reads files; edits and commands ask for your approval in the chat."
            case .acceptEdits:
                "Permission Accept Edits: edits inside the sandbox apply automatically; commands ask when needed."
            case .auto:
                "Permission Auto: edits and commands run without asking inside the sandbox."
            }
            return "Codex runs in this window's main folder with the \(effectiveSandbox.rawValue) sandbox. \(behavior)"
        case .antigravity:
            let behavior: String = switch permission {
            case .readOnly:
                "Permission Read-only (Plan mode): it reads files and plans, and any edit or command it asks for is declined automatically."
            case .ask:
                "Permission Ask (default mode): when it asks before an edit or command, the chat shows Allow and Deny, and the reply waits for your answer."
            case .acceptEdits:
                "Permission Accept Edits: file edits apply automatically; commands ask for your approval in the chat."
            case .auto:
                "Permission Auto: edits and commands run automatically as Antigravity's rules allow."
            }
            return "Antigravity runs in this window's main folder. \(behavior)"
        case .claude:
            let mode = AgentPermissionManager.claudeMode(for: permission)
            return "Claude Code runs in this window's main folder with your Claude settings and can also read the reference folders. "
                + Self.claudeModeDescription(mode)
                + (permission.isReadOnly
                    ? " Edit and command tools are disabled."
                    : (claudeInteractiveApprovals
                        ? " When it asks, the chat shows Allow and Deny, and the reply waits for your answer."
                        : " Interactive approvals are off in Settings, so anything that would ask you is declined and listed in the chat."))
        }
    }

    public static func claudeModeDescription(_ mode: ClaudePermissionMode) -> String {
        switch mode {
        case .manual: "Permission Ask: it reads files, and edits and commands need approval."
        case .acceptEdits: "Permission Accept Edits: file edits apply immediately; commands need approval."
        case .plan: "Permission Read-only (Plan mode): it reads and plans without editing files or running commands."
        case .dontAsk: "Permission Don't Ask: only actions your Claude settings already allow run."
        case .auto: "Permission Auto: Claude decides which actions are safe to run without asking."
        }
    }

    // MARK: Built-in descriptors

    public static let onDevice = AgentProviderDescriptor(
        provider: .onDevice,
        displayName: "On-Device Model",
        shortName: "On-device",
        canEdit: false,
        builtInModels: [
            AgentModelOption(value: AgentModelOption.defaultValue, displayName: "On-Device",
                             description: "Apple's on-device model; answers only")
        ],
        skillDelivery: .onDevicePrompt
    )

    public static let fixture = AgentProviderDescriptor(
        provider: .fixture,
        displayName: "Fixture Transcript",
        shortName: "Fixture",
        canEdit: true,
        builtInModels: [
            AgentModelOption(value: AgentModelOption.defaultValue, displayName: "Fixture",
                             description: "Replays a recorded transcript")
        ],
        skillDelivery: .none
    )

    public static let claude = AgentProviderDescriptor(
        provider: .claude,
        agentProvider: .claude,
        displayName: "Claude Code",
        shortName: "Claude",
        canEdit: true,
        supportsSteering: false,
        defaultExecutableName: "claude",
        wireProtocol: .claudeStreamJSON,
        defaultLaunchArguments: [],
        binarySettingKey: .agentClaudeBinary,
        binarySettingLabel: "Claude Binary",
        installName: "Claude Code",
        modelSettingKey: .agentClaudeModel,
        effortSettingKey: .agentClaudeEffort,
        idleTimeoutSettingKey: .agentClaudeIdleTimeoutMinutes,
        defaultIdleTimeoutMinutes: 15,
        signInCommand: ["claude", "auth", "login"],
        authStatusCommand: ["claude", "auth", "status"],
        defaultEffortLevels: AgentModelOption.claudeEffortLevels,
        builtInModels: AgentModelOption.claudeAliases,
        skillDelivery: .claudePluginDir,
        openFolderPrompt: "Open a folder to chat with Claude Code. It works in the window’s main folder."
    )

    public static let codex = AgentProviderDescriptor(
        provider: .codex,
        agentProvider: .codex,
        displayName: "Codex",
        shortName: "Codex",
        canEdit: true,
        supportsSteering: true,
        defaultExecutableName: "codex",
        wireProtocol: .codexAppServer,
        defaultLaunchArguments: ["app-server"],
        binarySettingKey: .agentCodexBinary,
        binarySettingLabel: "Codex Binary",
        installName: "Codex",
        modelSettingKey: .agentCodexModel,
        effortSettingKey: .agentCodexEffort,
        idleTimeoutSettingKey: .agentCodexIdleTimeoutMinutes,
        defaultIdleTimeoutMinutes: 0,
        signInCommand: ["codex", "login"],
        authStatusCommand: ["codex", "login", "status"],
        defaultEffortLevels: AgentModelOption.standardEffortLevels,
        builtInModels: [
            AgentModelOption(value: AgentModelOption.defaultValue, displayName: "Codex Default",
                             effortLevels: AgentModelOption.standardEffortLevels)
        ],
        skillDelivery: .codexExtraRoots,
        openFolderPrompt: "Open a folder to chat with Codex."
    )

    public static let antigravity = AgentProviderDescriptor(
        provider: .antigravity,
        agentProvider: .antigravity,
        displayName: "Antigravity",
        shortName: "Antigravity",
        canEdit: true,
        supportsSteering: true,
        defaultExecutableName: "agy",
        wireProtocol: .acp,
        defaultLaunchArguments: ["acp"],
        binarySettingKey: .agentAntigravityBinary,
        binarySettingLabel: "Antigravity Binary",
        installName: "the Antigravity CLI",
        modelSettingKey: .agentAntigravityModel,
        effortSettingKey: .agentAntigravityEffort,
        idleTimeoutSettingKey: .agentAntigravityIdleTimeoutMinutes,
        defaultIdleTimeoutMinutes: 0,
        signInCommand: ["agy", "acp", "--login"],
        authStatusCommand: [],
        defaultEffortLevels: AgentModelOption.standardEffortLevels,
        builtInModels: [
            AgentModelOption(value: AgentModelOption.defaultValue, displayName: "Antigravity Default",
                             description: "The model chosen in Antigravity's own settings",
                             effortLevels: AgentModelOption.standardEffortLevels)
        ],
        skillDelivery: .promptInjection,
        openFolderPrompt: "Open a folder to chat with Antigravity."
    )

    public static let all: [AgentProviderDescriptor] = [onDevice, fixture, claude, codex, antigravity]

    public static func descriptor(for provider: ChatProvider) -> AgentProviderDescriptor {
        switch provider {
        case .onDevice: onDevice
        case .fixture: fixture
        case .claude: claude
        case .codex: codex
        case .antigravity: antigravity
        }
    }

    public static func descriptor(for provider: AgentProvider) -> AgentProviderDescriptor {
        switch provider {
        case .claude: claude
        case .codex: codex
        case .antigravity: antigravity
        }
    }
}
