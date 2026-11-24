import Foundation

/// Stable descriptors shared by the menu bar, contextual actions and quick open.
public enum EditorCommand: String, CaseIterable, Sendable {
    case settings, openFolder, addReference, save, saveAll, closeWindow, expandPopup
    case newFile, newFolder, renameFile, duplicateFile, moveToTrash, revealInFinder
    case compare, previousCursorPosition, nextCursorPosition, home, unifiedInput, goToLine, find, findAndReplace, findInFiles, findNext, findPrevious, findSelection
    case close, undo, redo, toggleComment, indent, outdent, toggleWordWrap
    case togglePin, openRight, openLeft, openAbove, openBelow, closeEntry
    case stageAll, unstageAll, openEntry, peekEntry, fetch, pull, push, newBranch
    case newTerminal, clearTerminal, clearTerminalScrollback

    public var descriptor: (title: String, category: String, shortcut: String?) {
        switch self {
        case .settings: ("Settings…", "Pre", "cmd+,")
        case .openFolder: ("Open Folder…", "File", "cmd+o")
        case .addReference: ("Add Reference Folder…", "File", "cmd+opt+o")
        case .newFile: ("New File…", "File", "cmd+opt+n")
        case .newFolder: ("New Folder…", "File", "cmd+shift+n")
        case .renameFile: ("Rename…", "File", nil)
        case .duplicateFile: ("Duplicate", "File", nil)
        case .moveToTrash: ("Move to Trash", "File", nil)
        case .revealInFinder: ("Reveal in Finder", "File", nil)
        case .save: ("Save", "File", "cmd+s")
        case .saveAll: ("Save All", "File", "cmd+opt+s")
        case .closeWindow: ("Close Window", "File", "cmd+shift+w")
        case .expandPopup: ("Expand Popup to View", "File", "cmd+return")
        case .compare: ("Compare with Last Commit", "File", nil)
        case .previousCursorPosition: ("Previous Cursor Position", "Go", "cmd+ctrl+left")
        case .nextCursorPosition: ("Next Cursor Position", "Go", "cmd+ctrl+right")
        case .home: ("Home", "Go", "cmd+shift+h")
        case .unifiedInput: ("Search, Create, Run…", "Go", "cmd+l")
        case .goToLine: ("Go to Line…", "Go", nil)
        case .find: ("Find in Page…", "Edit", "cmd+f")
        case .findAndReplace: ("Find and Replace…", "Edit", "cmd+opt+f")
        case .findInFiles: ("Find in Files…", "Edit", "cmd+shift+f")
        case .findNext: ("Find Next", "Edit", "cmd+g")
        case .findPrevious: ("Find Previous", "Edit", "cmd+shift+g")
        case .findSelection: ("Use Selection for Find", "Edit", "cmd+e")
        case .close: ("Close View", "File", "cmd+w")
        case .undo: ("Undo", "Edit", "cmd+z")
        case .redo: ("Redo", "Edit", "cmd+shift+z")
        case .toggleComment: ("Toggle Comment", "Edit", "cmd+/")
        case .indent: ("Indent", "Edit", "cmd+]")
        case .outdent: ("Outdent", "Edit", "cmd+[")
        case .toggleWordWrap: ("Toggle Word Wrap", "View", "cmd+ctrl+w")
        case .togglePin: ("Toggle Sidebar Pin", "View", nil)
        case .openRight: ("Open to the Right", "Sidebar", nil)
        case .openLeft: ("Open to the Left", "Sidebar", nil)
        case .openAbove: ("Open Above", "Sidebar", nil)
        case .openBelow: ("Open Below", "Sidebar", nil)
        case .closeEntry: ("Close or Hide Entry", "Sidebar", nil)
        case .stageAll: ("Stage All Changes", "Git", nil)
        case .unstageAll: ("Unstage All Changes", "Git", nil)
        case .openEntry: ("Open", "Sidebar", nil)
        case .peekEntry: ("Open as Popup", "Sidebar", nil)
        case .fetch: ("Fetch", "Git", nil)
        case .pull: ("Pull", "Git", nil)
        case .push: ("Push", "Git", nil)
        case .newBranch: ("New Branch…", "Git", nil)
        case .newTerminal: ("New Terminal", "File", "ctrl+shift+`")
        case .clearTerminal: ("Clear Screen", "Edit", "cmd+k")
        case .clearTerminalScrollback: ("Clear Scrollback", "Edit", "cmd+opt+k")
        }
    }

    public var arguments: [String] {
        switch self {
        case .openEntry, .peekEntry, .openRight, .openLeft, .openAbove, .openBelow, .closeEntry, .togglePin: ["entryID"]
        case .newFile, .newFolder: ["folderPath", "name"]
        case .renameFile: ["path", "newName"]
        case .duplicateFile, .moveToTrash, .revealInFinder: ["path"]
        case .find, .findInFiles: ["query"]
        default: []
        }
    }
}

/// Parameterized Find in Page / Find in Files action derived from unified-input text.
public struct UnifiedFindAction: Equatable, Sendable {
    public let command: EditorCommand
    public let query: String
    public let title: String
    public let isExplicit: Bool
    public let matchCount: DocumentMatchCount?

    public init(
        command: EditorCommand,
        query: String,
        isExplicit: Bool,
        matchCount: DocumentMatchCount? = nil
    ) {
        self.command = command
        self.query = query
        self.isExplicit = isExplicit
        self.matchCount = matchCount
        switch command {
        case .find:
            self.title = "Find “\(query)” in Page"
        case .findInFiles:
            self.title = "Find “\(query)” in Files"
        default:
            self.title = "\(command.descriptor.title) \(query)"
        }
    }

    public var invocation: CommandInvocation {
        CommandInvocation(command.rawValue, ["query": query])
    }
}

public struct CommandRegistry: Sendable {
    public let shortcuts: [EditorCommand: String]
    public let problems: [String]

    public init(overrides: SettingValue? = nil) {
        var bindings = Dictionary(uniqueKeysWithValues: EditorCommand.allCases.compactMap { command in
            command.descriptor.shortcut.map { (command, $0) }
        })
        var issues: [String] = []
        let specialKeys: Set<String> = ["return", "left", "right", "up", "down", "delete"]
        if case .object(let values) = overrides {
            for key in values.keys.sorted() {
                guard let command = EditorCommand(rawValue: key) else {
                    issues.append("Unknown command ‘\(key)’.")
                    continue
                }
                guard case .string(let raw) = values[key] else {
                    issues.append("Expected a shortcut string for ‘\(key)’.")
                    continue
                }
                if raw.isEmpty { bindings[command] = nil; continue }
                let parts = raw.lowercased().split(separator: "+", omittingEmptySubsequences: false).map(String.init)
                let modifiers = Set(parts.dropLast())
                let order = ["cmd", "ctrl", "opt", "shift"]
                guard let last = parts.last, last.count == 1 || specialKeys.contains(last),
                      modifiers.contains("cmd") || modifiers.contains("ctrl"),
                      modifiers.isSubset(of: order), modifiers.count == parts.count - 1 else {
                    issues.append("Invalid shortcut ‘\(raw)’ for ‘\(key)’.")
                    continue
                }
                let shortcut = (order.filter(modifiers.contains) + [last]).joined(separator: "+")
                let native = ["cmd+c", "cmd+x", "cmd+v", "cmd+a", "cmd+q", "cmd+h", "cmd+m", "cmd+n"]
                if native.contains(shortcut) || (("1"..."9").contains(last) && last.count == 1 && modifiers == ["cmd"]) {
                    issues.append("Shortcut \(shortcut) for ‘\(key)’ conflicts with a standard menu shortcut.")
                    continue
                }
                bindings[command] = shortcut
            }
        }
        for (shortcut, group) in Dictionary(grouping: bindings, by: \.value) where group.count > 1 {
            issues.append("Shortcut \(shortcut) conflicts: " + group.map { $0.key.rawValue }.sorted().joined(separator: ", "))
            for item in group { bindings[item.key] = nil }
        }
        shortcuts = bindings
        problems = issues.sorted()
    }

    /// Creation is limited to a new file inside an existing main-folder directory.
    public static func newFile(_ path: String, under root: URL) -> URL? {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        guard !path.isEmpty, parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else { return nil }
        let url = root.appendingPathComponent(path)
        let parent = url.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL
        let base = root.resolvingSymlinksInPath().standardizedFileURL
        var directory: ObjCBool = false
        guard parent.pathComponents.starts(with: base.pathComponents),
              FileManager.default.fileExists(atPath: parent.path, isDirectory: &directory), directory.boolValue,
              !FileManager.default.fileExists(atPath: url.path) else { return nil }
        return url
    }

    /// Builds deterministic Find in Page / Find in Files actions for unified-input text.
    /// Explicit prefixes (`"find in page <term>"`, `"find in files <term>"`, with or without `/`)
    /// produce a top-ranked action for `<term>`. Non-command text also offers fallback search
    /// actions when available. When `inPageMatchCount` is supplied, Find in Page actions are
    /// omitted unless the active page has at least one match, and carry the live match count.
    public static func findActions(
        for query: String,
        commandsOnly: Bool,
        canFindInPage: Bool,
        canFindInFiles: Bool,
        inPageMatchCount: ((String) -> DocumentMatchCount?)? = nil
    ) -> [UnifiedFindAction] {
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return [] }
        let lower = trimmed.lowercased()
        var actions: [UnifiedFindAction] = []

        func pageAction(for term: String, isExplicit: Bool) -> UnifiedFindAction? {
            guard canFindInPage else { return nil }
            if let inPageMatchCount {
                guard let count = inPageMatchCount(term), count.count > 0 else { return nil }
                return UnifiedFindAction(command: .find, query: term, isExplicit: isExplicit, matchCount: count)
            }
            return UnifiedFindAction(command: .find, query: term, isExplicit: isExplicit)
        }

        let prefixes: [(prefix: String, command: EditorCommand)] = [
            ("find in page ", .find),
            ("find in files ", .findInFiles),
        ]
        var handledExplicitFindInPage = false
        for item in prefixes {
            if lower.hasPrefix(item.prefix) {
                let term = String(trimmed.dropFirst(item.prefix.count))
                    .trimmingCharacters(in: .whitespaces)
                if !term.isEmpty {
                    switch item.command {
                    case .find:
                        handledExplicitFindInPage = true
                        if let action = pageAction(for: term, isExplicit: true) {
                            actions.append(action)
                        }
                    case .findInFiles:
                        if canFindInFiles {
                            actions.append(UnifiedFindAction(command: .findInFiles, query: term, isExplicit: true))
                        }
                    default:
                        break
                    }
                }
                break
            }
        }

        if !commandsOnly {
            if !handledExplicitFindInPage, !actions.contains(where: { $0.command == .find }),
               let action = pageAction(for: trimmed, isExplicit: false) {
                actions.append(action)
            }
            if canFindInFiles, !actions.contains(where: { $0.command == .findInFiles }) {
                actions.append(UnifiedFindAction(command: .findInFiles, query: trimmed, isExplicit: false))
            }
        }
        return actions
    }

    /// Ordered subsequence match. Reward exact names, consecutive letters and path boundaries.
    public static func score(_ query: String, in title: String) -> Int? {
        let needle = Array(query.lowercased())
        guard !needle.isEmpty else { return 0 }
        let haystack = title.lowercased()
        if haystack == query.lowercased() { return 10000 }
        if let span = haystack.range(of: query.lowercased()) {
            let boundary = span.lowerBound == haystack.startIndex || "/ ._-".contains(haystack[haystack.index(before: span.lowerBound)])
            return 1000 + (boundary ? 100 : 0) - min(100, haystack.count)
        }
        var index = 0, score = 0, previous = -2, boundary = true
        for (offset, character) in haystack.enumerated() {
            if character == needle[index] {
                score += 20 + (previous + 1 == offset ? 12 : 0) + (boundary ? 18 : 0)
                if index == 0 { score -= min(offset, 20) }
                previous = offset
                index += 1
                if index == needle.count { return score - min(haystack.count, 100) }
            }
            boundary = "/ ._-".contains(character)
        }
        return nil
    }
}

/// A window supplies the current Git snapshot. Execution checks it again when a user chooses a result.
public struct GitCommandContext {
    public let status: GitStatus
    public let hasRemotes: Bool
    public let canPush: Bool
    public let remoteBusy: Bool

    public init(status: GitStatus, hasRemotes: Bool, canPush: Bool, remoteBusy: Bool) {
        self.status = status
        self.hasRemotes = hasRemotes
        self.canPush = canPush
        self.remoteBusy = remoteBusy
    }

    public func allows(_ command: EditorCommand) -> Bool {
        switch command {
        case .stageAll: status.changes.contains { !$0.conflicted && $0.worktree != "." }
        case .unstageAll: status.changes.contains { !$0.conflicted && $0.index != "." }
        case .fetch: hasRemotes && !remoteBusy
        case .pull: !status.upstream.isEmpty && !remoteBusy
        case .push: canPush && !remoteBusy
        case .newBranch: true
        default: false
        }
    }
}

/// A catalog entry can be identified across UI surfaces without retaining an AppKit
/// object. Arguments describe a concrete choice in the current window.
public struct CommandInvocation: Hashable, Codable, Sendable {
    public let commandID: String
    public let arguments: [String: String]

    public init(_ commandID: String, _ arguments: [String: String] = [:]) {
        self.commandID = commandID
        self.arguments = arguments
    }
}

public enum GitFileCommand: String, Sendable {
    case stage, unstage, markResolved, discard

    public var title: String {
        switch self {
        case .stage: "Stage"
        case .unstage: "Unstage"
        case .markResolved: "Mark Resolved"
        case .discard: "Discard Changes to"
        }
    }

    public static func available(in group: String) -> [Self] {
        switch group {
        case "Staged": [.unstage]
        case "Conflicts": [.markResolved]
        case "Unstaged", "Untracked": [.stage, .discard]
        default: []
        }
    }

    public func invocation(_ path: String, group: String) -> CommandInvocation {
        CommandInvocation("git." + rawValue, ["path": path, "group": group])
    }
}
