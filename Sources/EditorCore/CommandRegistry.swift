import Foundation

/// Stable descriptors shared by the menu bar, contextual actions and quick open.
public enum EditorCommand: String, CaseIterable, Sendable {
    case settings, userGuide, openItem, openFolder, addReference, newWorkspace, save, saveAll, closeWindow, expandPopup
    case newFile, newFolder, renameFile, duplicateFile, moveToTrash, openContainingFolder, revealInFinder
    case compare, previousCursorPosition, nextCursorPosition, previousPrompt, nextPrompt, home, showHistory, nextUnread, unifiedInput, goToLine, find, findAndReplace, findInFiles, findNext, findPrevious, findSelection
    case close, closeSplit, closeOtherPanes, reopenClosedPane, undo, redo, pasteAndMatchStyle, toggleComment, indent, outdent, toggleWordWrap, togglePreview
    case zoomIn, zoomOut, resetZoom
    case togglePin, openRight, openLeft, openAbove, openBelow, closeEntry
    case splitRight, splitLeft, splitAbove, splitBelow, resetSplitSizes
    case previousConflict, nextConflict
    case stageAll, unstageAll, openEntry, peekEntry, fetch, pull, push, newBranch, showWorktrees, newWorktree, openMainCheckout, showGitHub
    case newTerminal, newTerminalWithOptions, showTerminal, clearTerminal, clearTerminalScrollback, newChat, toggleVoiceMode, toggleVoiceMute
    case showProblems, configureTasks, editWorkspaceTasks, editGlobalTasks, createExampleTasks
    case showPlan, newPlan, draftPlanWithAgent, addPlanStep, deletePlanStep, movePlanStepUp, movePlanStepDown
    case markPlanStepTodo, markPlanStepStarted, markPlanStepBlocked, markPlanStepDone, markPlanStepDeferred
    case startPlanStepInChat, archiveDonePlanSteps, addPlanDoc, addPlanDecision, addPlanQuestion, addPlanLogEntry
    case revisePlanInChat, movePlanFolder, archivePlan, deletePlan

    public var descriptor: (title: String, category: String, shortcut: String?) {
        switch self {
        case .userGuide: ("Pre Help", "Help", "cmd+shift+/")
        case .settings: ("Settings…", "Pre", "cmd+,")
        case .openItem: ("Open…", "File", "cmd+o")
        case .openFolder: ("Open Workspace Folder…", "Workspace", "cmd+shift+o")
        case .addReference: ("Add Reference Folder…", "Workspace", "cmd+opt+o")
        case .newWorkspace: ("New Workspace…", "Workspace", nil)
        case .newFile: ("New File", "File", "cmd+opt+n")
        case .newFolder: ("New Folder…", "File", "cmd+shift+n")
        case .renameFile: ("Rename…", "File", nil)
        case .duplicateFile: ("Duplicate", "File", nil)
        case .moveToTrash: ("Move to Trash", "File", nil)
        case .openContainingFolder: ("Open Folder", "File", nil)
        case .revealInFinder: ("Reveal in Finder", "File", nil)
        case .save: ("Save", "File", "cmd+s")
        case .saveAll: ("Save All", "File", "cmd+opt+s")
        case .closeWindow: ("Close Window", "File", "cmd+shift+w")
        case .expandPopup: ("Expand Popup to Pane", "View", "cmd+return")
        case .compare: ("Compare with Last Commit", "Git", nil)
        case .previousCursorPosition: ("Previous Cursor Position", "Go", "cmd+ctrl+left")
        case .nextCursorPosition: ("Next Cursor Position", "Go", "cmd+ctrl+right")
        case .previousConflict: ("Previous Conflict", "Go", "cmd+ctrl+up")
        case .nextConflict: ("Next Conflict", "Go", "cmd+ctrl+down")
        case .previousPrompt: ("Previous Prompt", "Go", "cmd+opt+up")
        case .nextPrompt: ("Next Prompt", "Go", "cmd+opt+down")
        case .home: ("Home", "Go", "cmd+shift+h")
        case .showHistory: ("History", "Go", "cmd+y")
        case .nextUnread: ("Next Unread", "Go", "cmd+opt+u")
        case .unifiedInput: ("Command Bar", "Go", "cmd+l")
        case .goToLine: ("Go to Line…", "Go", nil)
        case .find: ("Find in Page…", "Edit", "cmd+f")
        case .findAndReplace: ("Find and Replace…", "Edit", "cmd+opt+f")
        case .findInFiles: ("Find in Files…", "Edit", "cmd+shift+f")
        case .findNext: ("Find Next", "Edit", "cmd+g")
        case .findPrevious: ("Find Previous", "Edit", "cmd+shift+g")
        case .findSelection: ("Use Selection for Find", "Edit", "cmd+e")
        case .close: ("Close Pane", "File", "cmd+w")
        case .closeSplit: ("Close Split", "View", "cmd+shift+opt+w")
        case .reopenClosedPane: ("Reopen Last Closed Pane", "File", "cmd+shift+t")
        case .closeOtherPanes: ("Close Other Panes", "File", "cmd+opt+w")
        case .undo: ("Undo", "Edit", "cmd+z")
        case .redo: ("Redo", "Edit", "cmd+shift+z")
        case .pasteAndMatchStyle: ("Paste and Match Style", "Edit", "cmd+shift+opt+v")
        case .toggleComment: ("Toggle Comment", "Edit", "cmd+/")
        case .indent: ("Indent", "Edit", "cmd+]")
        case .outdent: ("Outdent", "Edit", "cmd+[")
        case .toggleWordWrap: ("Toggle Word Wrap", "View", "cmd+ctrl+w")
        case .togglePreview: ("Toggle Preview", "View", "cmd+shift+p")
        case .zoomIn: ("Zoom In", "View", "cmd+=")
        case .zoomOut: ("Zoom Out", "View", "cmd+-")
        case .resetZoom: ("Reset Zoom", "View", "cmd+0")
        case .togglePin: ("Toggle Sidebar Pin", "View", nil)
        case .splitRight: ("Split Right", "View", "cmd+d")
        case .splitLeft: ("Split Left", "View", "cmd+shift+opt+left")
        case .splitAbove: ("Split Above", "View", "cmd+shift+opt+up")
        case .splitBelow: ("Split Below", "View", "cmd+shift+d")
        case .resetSplitSizes: ("Reset Split Sizes", "View", nil)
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
        case .showWorktrees: ("Worktrees", "Git", nil)
        case .newWorktree: ("New Worktree…", "Git", nil)
        case .openMainCheckout: ("Open Main Checkout", "Git", nil)
        case .showGitHub: ("GitHub", "Git", nil)
        case .newTerminal: ("New Terminal", "Workspace", "ctrl+shift+`")
        case .newTerminalWithOptions: ("New Terminal with Options…", "Workspace", nil)
        case .newChat: ("New Chat", "Workspace", "cmd+k")
        case .toggleVoiceMode: ("Toggle Voice Mode", "Workspace", "cmd+opt+v")
        case .toggleVoiceMute: ("Mute Voice Microphone", "Workspace", "cmd+opt+m")
        case .showTerminal: ("Show Terminal", "Workspace", "cmd+j")
        case .clearTerminal: ("Clear Screen", "Edit", "cmd+k")
        case .clearTerminalScrollback: ("Clear Scrollback", "Edit", "cmd+opt+k")
        case .showProblems: ("Show Problems", "Workspace", "cmd+shift+m")
        case .configureTasks: ("Configure Tasks…", "Tasks", nil)
        case .editWorkspaceTasks: ("Edit Workspace Tasks…", "Tasks", nil)
        case .editGlobalTasks: ("Edit Global Tasks…", "Tasks", nil)
        case .createExampleTasks: ("Create Example Tasks File…", "Tasks", nil)
        case .showPlan: ("Show Plan", "Plan", nil)
        case .newPlan: ("New Plan", "Plan", nil)
        case .draftPlanWithAgent: ("Draft Plan with Agent", "Plan", nil)
        case .addPlanStep: ("Add Step", "Plan", nil)
        case .deletePlanStep: ("Delete Selected Step", "Plan", nil)
        case .movePlanStepUp: ("Move Step Up", "Plan", nil)
        case .movePlanStepDown: ("Move Step Down", "Plan", nil)
        case .markPlanStepTodo: ("Mark Step To Do", "Plan", nil)
        case .markPlanStepStarted: ("Mark Step Started", "Plan", nil)
        case .markPlanStepBlocked: ("Mark Step Blocked", "Plan", nil)
        case .markPlanStepDone: ("Mark Step Done", "Plan", nil)
        case .markPlanStepDeferred: ("Mark Step Deferred", "Plan", nil)
        case .startPlanStepInChat: ("Start Step in Chat", "Plan", nil)
        case .archiveDonePlanSteps: ("Archive Done Steps", "Plan", nil)
        case .addPlanDoc: ("Link Doc…", "Plan", nil)
        case .addPlanDecision: ("Add Decision", "Plan", nil)
        case .addPlanQuestion: ("Add Open Question", "Plan", nil)
        case .addPlanLogEntry: ("Add Log Entry", "Plan", nil)
        case .revisePlanInChat: ("Revise Plan in Chat", "Plan", nil)
        case .movePlanFolder: ("Move Plan…", "Plan", nil)
        case .archivePlan: ("Archive Plan", "Plan", nil)
        case .deletePlan: ("Delete Plan…", "Plan", nil)
        }
    }

    /// Built-in bindings after the one in `descriptor` (which menus show), in the same scope.
    public var additionalShortcuts: [String] {
        switch self {
        case .showTerminal: ["ctrl+`"] // VS Code's and Zed's terminal toggle; ⌘J is their panel toggle.
        case .splitRight: ["cmd+shift+opt+right"]
        case .splitBelow: ["cmd+shift+opt+down"]
        case .zoomIn: ["cmd+shift+="] // ⌘+ on a US keyboard.
        default: []
        }
    }

    /// Where the built-in shortcut applies. Commands that act on the focused editor stay global,
    /// because they work while the editor is the focused pane even if the sidebar has the keys.
    public var defaultScope: KeyScope {
        switch self {
        case .clearTerminal, .clearTerminalScrollback: .terminal
        default: .global
        }
    }

    /// True for commands that open or focus a pane and can optionally present it as a popup.
    public var supportsPopupBinding: Bool {
        switch self {
        case .settings, .userGuide, .home, .showHistory, .nextUnread,
             .findInFiles, .newFile, .showWorktrees, .newWorktree, .showGitHub,
             .newTerminal, .showTerminal, .newChat, .showProblems, .configureTasks, .showPlan:
            true
        default:
            false
        }
    }

    /// True for utility commands whose default placement follows `Open Utilities as Popups`.
    public var isUtilityCommand: Bool {
        switch self {
        case .settings, .userGuide, .findInFiles: true
        default: false
        }
    }

    /// All built-in bindings: the primary and additional shortcuts in `defaultScope`, plus
    /// pane-focused `⌘N` bindings and `⌥` popup alternates for pane-opening shortcuts.
    public var builtInBindings: [KeyBinding] {
        var list = ([descriptor.shortcut].compactMap { $0 } + additionalShortcuts).map {
            KeyBinding(key: $0, command: self, scope: defaultScope, source: .builtIn)
        }
        switch self {
        case .newChat:
            list.append(KeyBinding(key: "cmd+n", command: self, scope: .chat, source: .builtIn))
            list.append(KeyBinding(key: "cmd+opt+k", command: self, scope: .global, source: .builtIn, popup: true))
        case .newTerminal:
            list.append(KeyBinding(key: "cmd+n", command: self, scope: .terminal, source: .builtIn))
        case .newFile:
            list.append(KeyBinding(key: "cmd+n", command: self, scope: .editor, source: .builtIn))
        case .showTerminal:
            list.append(KeyBinding(key: "cmd+opt+j", command: self, scope: .global, source: .builtIn, popup: true))
        case .showHistory:
            list.append(KeyBinding(key: "cmd+opt+y", command: self, scope: .global, source: .builtIn, popup: true))
        case .showProblems:
            list.append(KeyBinding(key: "cmd+opt+shift+m", command: self, scope: .global, source: .builtIn, popup: true))
        case .home:
            list.append(KeyBinding(key: "cmd+opt+shift+h", command: self, scope: .global, source: .builtIn, popup: true))
        default: break
        }
        return list
    }

    public var arguments: [String] {
        switch self {
        case .openEntry, .peekEntry, .openRight, .openLeft, .openAbove, .openBelow, .closeEntry, .togglePin: ["entryID"]
        case .newFile, .newFolder: ["folderPath", "name"]
        case .renameFile: ["path", "newName"]
        case .duplicateFile, .moveToTrash, .openContainingFolder, .revealInFinder: ["path"]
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
    /// Every binding in effect (built-in defaults after removals, plus the person's), in order.
    public let bindings: [KeyBinding]
    /// Malformed entries and same-scope clashes between the person's bindings.
    public let problems: [String]
    /// Clashes that prevented a binding from applying, keyed by that binding, for Settings.
    public let conflicts: [KeyBinding: String]
    /// Built-in bindings the person's bindings replaced (same key and scope), for Settings.
    public let shadowed: [(winner: KeyBinding, loser: KeyBinding)]
    /// Where keyboard focus is; `menuShortcut` resolves for it. Set by the window.
    public var context: KeyContext = .global

    /// Each command's first binding wherever it applies, as listed in Settings.
    public var shortcuts: [EditorCommand: String] {
        var result: [EditorCommand: String] = [:]
        for binding in bindings where result[binding.command] == nil { result[binding.command] = binding.key }
        return result
    }

    /// `overrides` is the `commands.keybindings` setting: a list of `{key, command, when}`
    /// entries (`"-command"` removes). `commands` are the ones the app offers; the others bind
    /// nothing, so they don't take keys from the ones it has.
    public init(overrides: SettingValue? = nil, commands: [EditorCommand] = EditorCommand.allCases) {
        let offered = Set(commands)
        var builtIn = commands.flatMap(\.builtInBindings)
        var user: [KeyBinding] = []
        var issues: [String] = []

        func remove(_ command: EditorCommand, key: String?, scope: KeyScope?) {
            builtIn.removeAll { $0.command == command && (key == nil || $0.key == key) && (scope == nil || $0.scope == scope) }
            user.removeAll { $0.command == command && (key == nil || $0.key == key) && (scope == nil || $0.scope == scope) }
        }

        for entry in KeybindingEntry.entries(from: overrides, problems: &issues) {
            guard let command = EditorCommand(rawValue: entry.command) else {
                issues.append("Unknown command ‘\(entry.command)’.")
                continue
            }
            guard offered.contains(command) else { continue }
            var key: String?
            if let raw = entry.key, !raw.isEmpty {
                switch KeyChord.normalize(raw) {
                case .success(let normalized): key = normalized
                case .failure(let error):
                    issues.append("\(error.message) for ‘\(entry.command)’.")
                    continue
                }
            }
            var parsedScope: KeyScope?
            if let when = entry.when {
                guard let parsed = KeyScope(rawValue: when) else {
                    issues.append("Unknown scope ‘\(when)’ for ‘\(entry.command)’. Use one of: \(KeyScope.allCases.map(\.rawValue).joined(separator: ", ")).")
                    continue
                }
                parsedScope = parsed
            }
            if entry.removes {
                remove(command, key: key, scope: parsedScope)
                continue
            }
            if entry.popup != nil && !command.supportsPopupBinding {
                issues.append("‘\(entry.command)’ does not open a pane and cannot use \"popup\".")
                continue
            }
            let scope = parsedScope ?? command.defaultScope
            guard let key else { continue }
            user.removeAll { $0.command == command && $0.key == key && $0.scope == scope }
            user.append(KeyBinding(key: key, command: command, scope: scope, source: .user, popup: entry.popup))
        }

        // Same key, same scope: the person's binding replaces a built-in one; two of the
        // person's (or two built-in) clash and neither applies.
        var shadowed: [(KeyBinding, KeyBinding)] = []
        var conflicts: [KeyBinding: String] = [:]
        var result: [KeyBinding] = []
        let all = builtIn + user
        for group in Dictionary(grouping: all, by: { "\($0.scope.rawValue) \($0.key)" }).values {
            let users = group.filter { $0.source == .user }
            let defaults = group.filter { $0.source == .builtIn }
            if users.count > 1 || (users.isEmpty && defaults.count > 1) {
                let names = group.map(\.command.rawValue).sorted().joined(separator: ", ")
                let message = "Shortcut \(group[0].key) conflicts in \(group[0].scope.title): \(names)"
                issues.append(message)
                for binding in group { conflicts[binding] = message }
                continue
            }
            if let winner = users.first {
                for loser in defaults { shadowed.append((winner, loser)) }
                result.append(winner)
            } else {
                result.append(contentsOf: defaults)
            }
        }
        // Keep a stable order: built-ins in command order, then the person's in file order.
        let order = Dictionary(uniqueKeysWithValues: all.enumerated().map { ($1, $0) })
        bindings = result.sorted { order[$0]! < order[$1]! }
        self.shadowed = shadowed.sorted { $0.1.command.rawValue < $1.1.command.rawValue }
        self.conflicts = conflicts
        problems = issues.sorted()
    }

    /// The binding a key runs in `context`: the most specific scope wins, then the person's.
    public func binding(forKey key: String, in context: KeyContext) -> KeyBinding? {
        bindings
            .filter { $0.key == key }
            .compactMap { binding in context.rank(binding.scope).map { (rank: $0, binding: binding) } }
            .min { $0.rank < $1.rank }?.binding
    }

    /// The shortcut a menu item shows and answers to in `context`: the command's first binding
    /// that applies there and isn't taken by a more specific one (preferring default-placement
    /// bindings so menus keep their primary shortcut). Nil when none applies.
    public func shortcut(for command: EditorCommand, in context: KeyContext) -> String? {
        let matching = bindings
            .filter { $0.command == command && context.rank($0.scope) != nil }
            .filter { binding(forKey: $0.key, in: context) == $0 }
        let preferred = matching.filter { $0.popup == nil }
        let pool = preferred.isEmpty ? matching : preferred
        return pool.min { context.rank($0.scope)! < context.rank($1.scope)! }?.key
    }

    public func menuShortcut(_ command: EditorCommand) -> String? { shortcut(for: command, in: context) }

    /// The binding a menu item shows in `context`, unless it asks for a pane or popup: choosing
    /// the item by hand uses the default placement.
    public func menuBinding(_ command: EditorCommand) -> KeyBinding? {
        menuShortcut(command).flatMap { binding(forKey: $0, in: context) }.flatMap { $0.popup == nil ? $0 : nil }
    }

    /// The bindings in effect in `context` that no menu item answers to: a command's second and
    /// later shortcuts, and those that ask for a pane or popup.
    public var bindingsOutsideMenus: [KeyBinding] {
        bindings.filter { binding(forKey: $0.key, in: context) == $0 && menuBinding($0.command) != $0 }
    }

    /// A copy resolving menu shortcuts for `context`.
    public func with(context: KeyContext) -> CommandRegistry {
        var copy = self
        copy.context = context
        return copy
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
    public let isLinkedWorktree: Bool

    public init(status: GitStatus, hasRemotes: Bool, canPush: Bool, remoteBusy: Bool, isLinkedWorktree: Bool = false) {
        self.status = status
        self.hasRemotes = hasRemotes
        self.canPush = canPush
        self.remoteBusy = remoteBusy
        self.isLinkedWorktree = isLinkedWorktree
    }

    public func allows(_ command: EditorCommand) -> Bool {
        switch command {
        case .stageAll: status.changes.contains { !$0.conflicted && $0.worktree != "." }
        case .unstageAll: status.changes.contains { !$0.conflicted && $0.index != "." }
        case .fetch: hasRemotes && !remoteBusy
        case .pull: !status.upstream.isEmpty && !remoteBusy
        case .push: canPush && !remoteBusy
        case .newBranch: true
        case .showWorktrees: true
        case .newWorktree: true
        case .openMainCheckout: isLinkedWorktree
        case .showGitHub: true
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

    public static func available(in group: String, canTrashUntracked: Bool) -> [Self] {
        switch group {
        case "Staged": [.unstage]
        case "Conflicts": [.markResolved]
        case "Unstaged": [.stage, .discard]
        case "Untracked": canTrashUntracked ? [.stage, .discard] : [.stage]
        default: []
        }
    }

    public func invocation(_ path: String, group: String) -> CommandInvocation {
        CommandInvocation("git." + rawValue, ["path": path, "group": group])
    }
}
