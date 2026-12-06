import Foundation

/// A button in the quick-create row of an empty pane slot, chosen under
/// Settings › General › Empty Pane or the empty pane's ⋯ menu.
public enum EmptyPaneShortcut: String, CaseIterable, Hashable, Sendable {
    case newFile
    case newChat
    case newClaudeChat
    case newCodexChat
    case newAntigravityChat
    case newTerminal
    case changes
    case worktrees
    case plan
    case home
    case find
    case history

    public static let defaults: [EmptyPaneShortcut] = [.newFile, .newChat, .newTerminal]
    public static let defaultColumns: Int = 4
    public static let columnRange: ClosedRange<Int> = 2...6

    public static func clampedColumns(_ value: Int) -> Int {
        min(max(value, columnRange.lowerBound), columnRange.upperBound)
    }

    /// Known shortcuts from the setting, in the canonical order, without duplicates.
    public static func resolved(_ names: [String]) -> [EmptyPaneShortcut] {
        let chosen = Set(names.compactMap(Self.init(rawValue:)))
        return allCases.filter(chosen.contains)
    }

    /// The setting value after turning `shortcut` on or off.
    public static func toggled(_ shortcut: EmptyPaneShortcut, in current: [EmptyPaneShortcut]) -> [String] {
        var chosen = Set(current)
        if !chosen.insert(shortcut).inserted { chosen.remove(shortcut) }
        return allCases.filter(chosen.contains).map(\.rawValue)
    }

    public var title: String {
        switch self {
        case .newFile: "New File"
        case .newChat: "New Chat"
        case .newClaudeChat: "New Claude Chat"
        case .newCodexChat: "New Codex Chat"
        case .newAntigravityChat: "New Antigravity Chat"
        case .newTerminal: "Terminal"
        case .changes: "Changes"
        case .worktrees: "Worktrees"
        case .plan: "Plan"
        case .home: "Home"
        case .find: "Find in Files"
        case .history: "History"
        }
    }

    /// Shorter label for the button itself.
    public var buttonTitle: String {
        switch self {
        case .newClaudeChat: "Claude"
        case .newCodexChat: "Codex"
        case .newAntigravityChat: "Antigravity"
        case .find: "Find"
        default: title
        }
    }

    /// The chat provider a provider-specific New Chat shortcut starts.
    public var chatProvider: ChatProvider? {
        switch self {
        case .newClaudeChat: .claude
        case .newCodexChat: .codex
        case .newAntigravityChat: .antigravity
        default: nil
        }
    }

    /// Whether the shortcut needs a main folder (or a Git repository for Changes/Worktrees).
    public var needsFolder: Bool {
        switch self {
        case .newFile, .home, .find: false
        default: true
        }
    }
}
