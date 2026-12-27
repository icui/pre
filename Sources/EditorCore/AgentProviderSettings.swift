import Foundation

/// The apps' side of a provider: its settings keys and icon. Pre Server needs neither.
public extension AgentProviderDescriptor {
    /// Default monochrome icon glyph for this provider in Pre's built-in icon pack.
    var iconGlyph: IconGlyph {
        switch provider {
        case .fixture: .badged(base: "bubble.left", badge: .sfSymbol("flask.fill"))
        case .claude: .badged(base: "bubble.left", badge: .vector(.claude))
        case .codex: .badged(base: "bubble.left", badge: .vector(.codex))
        case .antigravity: .badged(base: "bubble.left", badge: .vector(.antigravity))
        }
    }

    var binarySettingKey: SettingKey<String>? {
        switch agentProvider {
        case .claude: .agentClaudeBinary
        case .codex: .agentCodexBinary
        case .antigravity: .agentAntigravityBinary
        case nil: nil
        }
    }

    var modelSettingKey: SettingKey<String>? {
        switch agentProvider {
        case .claude: .agentClaudeModel
        case .codex: .agentCodexModel
        case .antigravity: .agentAntigravityModel
        case nil: nil
        }
    }

    var effortSettingKey: SettingKey<String>? {
        switch agentProvider {
        case .claude: .agentClaudeEffort
        case .codex: .agentCodexEffort
        case .antigravity: .agentAntigravityEffort
        case nil: nil
        }
    }

    var idleTimeoutSettingKey: SettingKey<Int>? {
        switch agentProvider {
        case .claude: .agentClaudeIdleTimeoutMinutes
        case .codex: .agentCodexIdleTimeoutMinutes
        case .antigravity: .agentAntigravityIdleTimeoutMinutes
        case nil: nil
        }
    }
}

/// What new chats and turns take from Settings › Agents.
public extension ResolvedSettings {
    var chatProvider: ChatProvider {
        let preferred = ChatProvider(rawValue: string(for: .agentDefaultProvider))
        guard let preferred, preferred.agentProvider != nil else { return .claude }
        return preferred
    }

    var chatPermission: AgentPermissionLevel {
        AgentPermissionLevel(rawValue: string(for: .agentPermissionLevel)) ?? .ask
    }

    var codexSandbox: CodexSandboxMode {
        CodexSandboxMode(rawValue: string(for: .agentCodexSandbox)) ?? .workspaceWrite
    }

    /// How long an idle minimized chat stays active (nil when Off).
    var chatAutoArchiveTimeout: TimeInterval? {
        (ChatAutoArchiveDelay(rawValue: string(for: .agentAutoArchiveMinimizedChats)) ?? .off).timeInterval
    }

    /// The command a host looks up on its own PATH. A path names a file on this device, so the default is used.
    func hostExecutable(_ descriptor: AgentProviderDescriptor) -> String {
        let binary = descriptor.binarySettingKey.map { string(for: $0).trimmingCharacters(in: .whitespaces) } ?? ""
        return binary.isEmpty || binary.contains("/") ? descriptor.defaultExecutableName ?? descriptor.provider.rawValue : binary
    }
}

public extension ChatProvider {
    /// Default monochrome icon glyph for this chat provider.
    var iconGlyph: IconGlyph { descriptor.iconGlyph }
}
