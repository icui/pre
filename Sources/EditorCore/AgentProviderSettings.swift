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

public extension ChatProvider {
    /// Default monochrome icon glyph for this chat provider.
    var iconGlyph: IconGlyph { descriptor.iconGlyph }
}
