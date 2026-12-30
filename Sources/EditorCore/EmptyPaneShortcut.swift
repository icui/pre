import Foundation

/// A shortcut tile in an empty pane. Customize Empty Pane, in the pane's ⋯ and context menus, shows,
/// hides and moves it.
public enum EmptyPaneShortcut: String, HeaderItem {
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

    public static let orderKey = SettingKey<[String]>.emptyPaneShortcutOrder
    public static let hiddenKey = SettingKey<[String]>.emptyPaneHiddenShortcuts
    public static let defaultOrder: [EmptyPaneShortcut] = allCases
    public static let defaultHidden: [EmptyPaneShortcut] = allCases.filter {
        ![.newFile, .newChat, .newTerminal].contains($0)
    }

    /// The shortcuts this app offers, in the default order. The iPad has no Worktrees view, and its
    /// Home is only for empty windows.
    #if os(iOS)
    public static let available: [EmptyPaneShortcut] = defaultOrder.filter { $0 != .worktrees && $0 != .home }
    #else
    public static let available: [EmptyPaneShortcut] = defaultOrder
    #endif

    public static let defaultColumns: Int = 4
    public static let columnRange: ClosedRange<Int> = 2...6

    public static func clampedColumns(_ value: Int) -> Int {
        min(max(value, columnRange.lowerBound), columnRange.upperBound)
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

    /// When a turned-on shortcut appears, if not always.
    public var condition: String? {
        switch self {
        case .changes, .worktrees: "In Git projects"
        default: nil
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

public extension ResolvedSettings {
    /// The empty pane shortcuts turned on, in the chosen order.
    var emptyPaneShortcuts: [EmptyPaneShortcut] {
        headerOrder(EmptyPaneShortcut.self).filter { EmptyPaneShortcut.available.contains($0) && shows($0) }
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

/// Builds the **Active** list for an empty pane: live chats, running or finished tasks,
/// open terminals, and unsaved files not currently visible in another pane or popup.
public enum EmptyPaneActiveEntries {
    public static func entries(
        chats: [ChatSession],
        terminals: [TerminalSession],
        taskRuns: [TaskRun],
        unsavedFiles: [SmartEntry],
        shownEntryIDs: Set<SmartEntry.ID>,
        backgroundTasks: (ChatSession) -> Int = { _ in 0 },
        limit: Int = 8
    ) -> [SmartEntry] {
        guard limit > 0 else { return [] }
        var seen = shownEntryIDs
        var candidates: [(priority: Int, order: Int, entry: SmartEntry)] = []
        var order = 0

        func add(_ entry: SmartEntry, priority: Int) {
            guard seen.insert(entry.id).inserted else { return }
            candidates.append((priority, order, entry))
            order += 1
        }

        for chat in chats where !chat.isFinished {
            var entry = chat.entry
            if entry.badge == nil, backgroundTasks(chat) > 0 {
                entry.badge = .backgroundWork
            }
            let priority: Int = switch entry.badge {
            case .needsYou: 0
            case .failed: 1
            case .review: 2
            case .running: 4
            case .backgroundWork: 6
            default:
                if chat.isRunning { 4 }
                else if chat.isUnread { 3 }
                else { 7 }
            }
            add(entry, priority: priority)
        }

        for run in taskRuns {
            let entry = run.entry
            let priority: Int = switch run.state {
            case .exited(let code) where code != 0: 1
            case .running: 5
            case .exited, .stopped: 9
            }
            add(entry, priority: priority)
        }

        for terminal in terminals {
            let entry = terminal.entry
            let priority: Int
            if terminal.starting?.failure != nil {
                priority = 1
            } else if terminal.starting != nil {
                priority = 5
            } else {
                switch terminal.state {
                case .exited(let code) where code != 0: priority = 1
                case .busy: priority = 5
                case .idle, .exited: priority = 8
                }
            }
            add(entry, priority: priority)
        }

        for file in unsavedFiles {
            var entry = file
            entry.badge = .unsaved
            add(entry, priority: 10)
        }

        candidates.sort { lhs, rhs in
            if lhs.priority != rhs.priority { return lhs.priority < rhs.priority }
            return lhs.order < rhs.order
        }
        return Array(candidates.prefix(limit).map(\.entry))
    }
}
