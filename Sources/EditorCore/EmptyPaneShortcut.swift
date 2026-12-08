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

/// Workspace-scoped folder paths pinned as shortcut tiles in an empty pane (`mainArea.emptyPanePinnedFolders`).
/// Folders inside the main folder are stored as relative paths (`.` for the main folder itself);
/// folders outside it are stored as canonical absolute paths.
public enum EmptyPanePinnedFolders {
    public static func storedPath(for url: URL, mainFolder: URL) -> String {
        let canonical = FileNode.canonical(url)
        let main = FileNode.canonical(mainFolder)
        if canonical == main { return "." }
        if DiskChanges.url(canonical, isAtOrUnder: main) {
            let prefix = main.path.hasSuffix("/") ? main.path : main.path + "/"
            if canonical.path.hasPrefix(prefix) {
                return String(canonical.path.dropFirst(prefix.count))
            }
        }
        return canonical.path
    }

    public static func resolve(_ stored: [String], mainFolder: URL) -> [URL] {
        let main = FileNode.canonical(mainFolder)
        var seen: Set<URL> = []
        var result: [URL] = []
        for raw in stored {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let url: URL
            if trimmed == "." {
                url = main
            } else if trimmed.hasPrefix("/") {
                url = FileNode.canonical(URL(fileURLWithPath: trimmed))
            } else {
                url = FileNode.canonical(main.appendingPathComponent(trimmed))
            }
            if seen.insert(url).inserted {
                result.append(url)
            }
        }
        return result
    }

    public static func isPinned(_ url: URL, in stored: [String], mainFolder: URL) -> Bool {
        let canonical = FileNode.canonical(url)
        return resolve(stored, mainFolder: mainFolder).contains(canonical)
    }

    public static func toggled(_ url: URL, in stored: [String], mainFolder: URL) -> [String] {
        let canonical = FileNode.canonical(url)
        var resolved = resolve(stored, mainFolder: mainFolder)
        if let index = resolved.firstIndex(of: canonical) {
            resolved.remove(at: index)
        } else {
            resolved.append(canonical)
        }
        return resolved.map { storedPath(for: $0, mainFolder: mainFolder) }
    }
}
