import Foundation
import Testing
@testable import EditorCore
@testable import PreAgents

struct CommandRegistryTests {
    @Test func availabilityFollowsGitState() {
        let repo = GitCommandContext(status: GitStatus(porcelain: Data("? new.txt\0".utf8)),
                                     hasRemotes: true, canPush: true, remoteBusy: true)
        #expect(repo.allows(.stageAll))
        #expect(!repo.allows(.unstageAll))
        #expect(!repo.allows(.fetch))
        #expect(!repo.allows(.push))
    }

    @Test func guideTopicSearch() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".md")
        defer { try? FileManager.default.removeItem(at: url) }
        try "# Git and worktrees\n\n## Switch branches\n\nUse Open Main Checkout.".write(to: url, atomically: true, encoding: .utf8)
        let topic = try GuideTopic(url: url)
        let title = try #require(topic.score("worktrees"))
        let heading = try #require(topic.score("switch branches"))
        let body = try #require(topic.score("main checkout"))
        #expect(title > heading && heading > body)
        let explicit = try #require(topic.score("help worktrees"))
        #expect(explicit > title)
        #expect(topic.score("no such topic") == nil)
    }

    @Test func fuzzyPathRanking() throws {
        let straight = try #require(CommandRegistry.score("core", in: "src/Core.swift"))
        let scattered = try #require(CommandRegistry.score("core", in: "compose/render"))
        #expect(straight > scattered)
        #expect(CommandRegistry.score("reversed", in: "server") == nil)
    }

    @Test func creationRequiresANewPathInsideMain() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = try #require(CommandRegistry.newFile("notes.txt", under: root))
        try Data().write(to: file)
        #expect(CommandRegistry.newFile("notes.txt", under: root) == nil)
        #expect(CommandRegistry.newFile("../outside", under: root) == nil)
        #expect(CommandRegistry.newFile("missing/notes", under: root) == nil)
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("outside"),
                                                  withDestinationURL: root.deletingLastPathComponent())
        #expect(CommandRegistry.newFile("outside/notes", under: root) == nil)
    }

    @Test func targetedActions() throws {
        #expect(GitFileCommand.available(in: "Conflicts", canTrashUntracked: true) == [.markResolved])
        #expect(!GitFileCommand.available(in: "Staged", canTrashUntracked: true).contains(.discard))
        #expect(GitFileCommand.available(in: "Untracked", canTrashUntracked: false) == [.stage])
        #expect(GitFileCommand.available(in: "Untracked", canTrashUntracked: true) == [.stage, .discard])
        let action = GitFileCommand.stage.invocation("a.swift", group: "Unstaged")
        #expect(try JSONDecoder().decode(CommandInvocation.self, from: JSONEncoder().encode(action)) == action)
    }

    @Test func rebindAndDisable() {
        let registry = CommandRegistry(overrides: rebinding(["home": "shift+cmd+j", "save": ""]))
        #expect(registry.shortcuts[.home] == "cmd+shift+j")
        #expect(registry.shortcuts[.save] == nil)
        #expect(registry.problems.isEmpty)
    }

    @Test func conflictAndInvalidBindings() {
        // The person's binding beats the built-in one on the same key and scope (reported as
        // shadowed, not as a problem); malformed entries are problems.
        let registry = CommandRegistry(overrides: .array([
            .object(["command": .string("-home")]),
            .object(["key": .string("cmd+l"), "command": .string("home")]),
            .object(["key": .string("f"), "command": .string("save")]),
            .object(["command": .string("typo")]),
        ]))
        #expect(registry.shortcuts[.home] == "cmd+l")
        #expect(registry.shortcuts[.unifiedInput] == nil)
        #expect(registry.shadowed.map(\.loser.command) == [.unifiedInput])
        #expect(registry.shortcuts[.save] == "cmd+s")
        #expect(registry.problems.count == 2)
        // Two of the person's on one key and scope clash; neither applies.
        let clash = CommandRegistry(overrides: .array([
            .object(["key": .string("cmd+j"), "command": .string("home")]),
            .object(["key": .string("cmd+j"), "command": .string("save")]),
        ]))
        #expect(clash.binding(forKey: "cmd+j", in: .global) == nil)
        #expect(clash.problems.count == 1)
        #expect(clash.shortcuts[.save] == "cmd+s")
    }

    @Test func inputBoxIsCommandLAndTerminalKeepsCommandK() {
        let registry = CommandRegistry()
        #expect(registry.shortcuts[.unifiedInput] == "cmd+l")
        #expect(registry.shortcuts[.goToLine] == nil)
        #expect(registry.shortcuts[.clearTerminal] == "cmd+k")
        #expect(registry.shortcuts[.clearTerminalScrollback] == "cmd+opt+k")
        // Show Terminal: ⌘J in the menu, ⌃` as in VS Code and Zed, and ⌥⌘J as a popup.
        #expect(registry.bindings.filter { $0.command == .showTerminal }.map(\.key) == ["cmd+j", "ctrl+`", "cmd+opt+j"])
        #expect(registry.shortcut(for: .showTerminal, in: KeyContext(focus: .terminal)) == "cmd+j")
        #expect(registry.binding(forKey: "ctrl+`", in: KeyContext(focus: .editor))?.command == .showTerminal)
        #expect(registry.binding(forKey: "cmd+opt+j", in: .global)?.popup == true)
        #expect(registry.problems.isEmpty)
    }

    @Test func fileOperationCommandsAreRegisteredWithoutDefaultConflicts() {
        let registry = CommandRegistry()
        #expect(registry.problems.isEmpty)
        #expect(registry.shortcuts[.newFile] == "cmd+opt+n")
        #expect(registry.shortcuts[.newFolder] == "cmd+shift+n")
        #expect(EditorCommand.renameFile.arguments == ["path", "newName"])
        #expect(EditorCommand.moveToTrash.arguments == ["path"])
        #expect(EditorCommand.openContainingFolder.descriptor.title == "Open Folder")
        #expect(EditorCommand.openContainingFolder.arguments == ["path"])
        let custom = CommandRegistry(overrides: rebinding(["moveToTrash": "cmd+delete"]))
        #expect(custom.shortcuts[.moveToTrash] == "cmd+delete")
        #expect(custom.problems.isEmpty)
    }

    @Test func findCommandsAndUnifiedFindActions() throws {
        #expect(EditorCommand.find.descriptor.title == "Find in Page…")
        #expect(EditorCommand.find.arguments == ["query"])
        #expect(EditorCommand.findInFiles.descriptor.title == "Find in Files…")
        #expect(EditorCommand.findInFiles.arguments == ["query"])
        #expect(CommandRegistry.score("find in page", in: EditorCommand.find.descriptor.title) != nil)
        #expect(CommandRegistry.score("find in files", in: EditorCommand.findInFiles.descriptor.title) != nil)

        let pageText = "presentFindBar alpha alpha foo" as NSString
        let countInPage: (String) -> DocumentMatchCount? = { term in
            try? DocumentSearch.countMatches(pattern: term, in: pageText, maxMatches: 1_000)
        }

        // Empty query produces no parameterized actions.
        #expect(CommandRegistry.findActions(
            for: "   ", commandsOnly: false, canFindInPage: true, canFindInFiles: true, inPageMatchCount: countInPage
        ).isEmpty)

        // Automatic Find in Page appears with its live match count when the page matches.
        let matching = CommandRegistry.findActions(
            for: "alpha", commandsOnly: false, canFindInPage: true, canFindInFiles: true, inPageMatchCount: countInPage
        )
        #expect(matching == [
            UnifiedFindAction(command: .find, query: "alpha", isExplicit: false, matchCount: DocumentMatchCount(count: 2)),
            UnifiedFindAction(command: .findInFiles, query: "alpha", isExplicit: false),
        ])
        #expect(matching[0].title == "Find “alpha” in Page")
        #expect(matching[0].matchCount?.summary == "2 matches")
        #expect(matching[0].invocation == CommandInvocation("find", ["query": "alpha"]))
        #expect(matching[1].title == "Find “alpha” in Files")
        #expect(matching[1].invocation == CommandInvocation("findInFiles", ["query": "alpha"]))

        // When the active page has zero matches, Find in Page is omitted automatically while Find in Files remains.
        let noPageMatch = CommandRegistry.findActions(
            for: "absentSymbol", commandsOnly: false, canFindInPage: true, canFindInFiles: true, inPageMatchCount: countInPage
        )
        #expect(noPageMatch == [UnifiedFindAction(command: .findInFiles, query: "absentSymbol", isExplicit: false)])

        // Nil match count (e.g. invalid regex while typing) also omits Find in Page cleanly.
        let nilCount = CommandRegistry.findActions(
            for: "[unclosed", commandsOnly: false, canFindInPage: true, canFindInFiles: true, inPageMatchCount: { _ in nil }
        )
        #expect(nilCount == [UnifiedFindAction(command: .findInFiles, query: "[unclosed", isExplicit: false)])

        // Availability gating: no active editor leaves only Find in Files; Home leaves none.
        let filesOnly = CommandRegistry.findActions(
            for: "alpha", commandsOnly: false, canFindInPage: false, canFindInFiles: true, inPageMatchCount: countInPage
        )
        #expect(filesOnly == [UnifiedFindAction(command: .findInFiles, query: "alpha", isExplicit: false)])
        #expect(CommandRegistry.findActions(
            for: "alpha", commandsOnly: false, canFindInPage: false, canFindInFiles: false, inPageMatchCount: countInPage
        ).isEmpty)

        // Commands-only mode (`/`) suppresses general fallback actions unless explicitly prefixed.
        #expect(CommandRegistry.findActions(
            for: "alpha", commandsOnly: true, canFindInPage: true, canFindInFiles: true, inPageMatchCount: countInPage
        ).isEmpty)
        let explicitPage = CommandRegistry.findActions(
            for: "Find in Page   foo ", commandsOnly: true, canFindInPage: true, canFindInFiles: true, inPageMatchCount: countInPage
        )
        #expect(explicitPage == [
            UnifiedFindAction(command: .find, query: "foo", isExplicit: true, matchCount: DocumentMatchCount(count: 1)),
        ])
        #expect(explicitPage[0].matchCount?.summary == "1 match")

        // Explicit Find in Page with zero matches is also omitted (and does not fall back to literal page search).
        #expect(CommandRegistry.findActions(
            for: "find in page missing", commandsOnly: true, canFindInPage: true, canFindInFiles: true, inPageMatchCount: countInPage
        ).isEmpty)
        let explicitMissNonCommand = CommandRegistry.findActions(
            for: "find in page missing", commandsOnly: false, canFindInPage: true, canFindInFiles: true, inPageMatchCount: countInPage
        )
        #expect(explicitMissNonCommand == [
            UnifiedFindAction(command: .findInFiles, query: "find in page missing", isExplicit: false),
        ])

        let explicitFiles = CommandRegistry.findActions(
            for: "find in files bar baz", commandsOnly: true, canFindInPage: true, canFindInFiles: true, inPageMatchCount: countInPage
        )
        #expect(explicitFiles == [UnifiedFindAction(command: .findInFiles, query: "bar baz", isExplicit: true)])

        // Non-command explicit prefix keeps the other scope as a fallback without duplicating the explicit scope.
        let mixed = CommandRegistry.findActions(
            for: "find in page foo", commandsOnly: false, canFindInPage: true, canFindInFiles: true, inPageMatchCount: countInPage
        )
        #expect(mixed == [
            UnifiedFindAction(command: .find, query: "foo", isExplicit: true, matchCount: DocumentMatchCount(count: 1)),
            UnifiedFindAction(command: .findInFiles, query: "find in page foo", isExplicit: false),
        ])

        // Explicit prefix without a search term or when unavailable produces no explicit action.
        #expect(CommandRegistry.findActions(
            for: "find in page", commandsOnly: true, canFindInPage: true, canFindInFiles: true, inPageMatchCount: countInPage
        ).isEmpty)
        #expect(CommandRegistry.findActions(
            for: "find in page foo", commandsOnly: true, canFindInPage: false, canFindInFiles: true, inPageMatchCount: countInPage
        ).isEmpty)
    }

    @Test func scopesResolveMostSpecificFirst() {
        let registry = CommandRegistry(overrides: .array([
            .object(["key": .string("cmd+k"), "command": .string("home")]),
            .object(["key": .string("cmd+j"), "command": .string("toggleComment"), "when": .string("editor")]),
            .object(["key": .string("cmd+j"), "command": .string("findInFiles"), "when": .string("explorer")]),
        ]))
        // ⌘K: home everywhere, but Clear Screen in a terminal; no conflict across scopes.
        #expect(registry.problems.isEmpty)
        let terminal = KeyContext(focus: .terminal)
        #expect(registry.binding(forKey: "cmd+k", in: .global)?.command == .home)
        #expect(registry.binding(forKey: "cmd+k", in: terminal)?.command == .clearTerminal)
        // A list entry adds a binding: Home keeps ⇧⌘H (menu) and ⌥⇧⌘H (popup).
        #expect(registry.bindings.filter { $0.command == .home }.map(\.key) == ["cmd+shift+h", "cmd+opt+shift+h", "cmd+k"])
        #expect(registry.shortcut(for: .home, in: terminal) == "cmd+shift+h")
        #expect(registry.shortcut(for: .clearTerminal, in: .global) == nil)
        #expect(registry.shortcut(for: .clearTerminal, in: terminal) == "cmd+k")
        // Focus scope beats pane scope; an editor-only binding does nothing in a terminal.
        let editorInExplorer = KeyContext(focus: .editor, pane: .explorer)
        #expect(registry.shortcut(for: .toggleComment, in: editorInExplorer) == "cmd+j")
        #expect(registry.shortcut(for: .toggleComment, in: terminal) == "cmd+/")
        #expect(registry.binding(forKey: "cmd+j", in: editorInExplorer)?.command == .toggleComment)
        #expect(registry.binding(forKey: "cmd+j", in: KeyContext(focus: .sidebar, pane: .explorer))?.command == .findInFiles)
        #expect(registry.binding(forKey: "cmd+j", in: terminal)?.command == .showTerminal)
        #expect(registry.with(context: terminal).menuShortcut(.clearTerminal) == "cmd+k")
    }

    @Test func listFormBindsRemovesAndKeepsSeveralBindings() {
        let registry = CommandRegistry(overrides: .array([
            .object(["key": .string("cmd+opt+l"), "command": .string("unifiedInput")]),
            .object(["command": .string("-save")]),
            .object(["key": .string("cmd+opt+k"), "command": .string("-clearTerminalScrollback")]),
            .object(["key": .string("cmd+1"), "command": .string("home")]),
            .object(["key": .string("cmd+j"), "command": .string("home"), "when": .string("nowhere")]),
            .object(["command": .string("home")]),
        ]))
        // Both ⌘L (built in) and ⌥⌘L apply; the menu shows the first.
        #expect(registry.bindings.filter { $0.command == .unifiedInput }.map(\.key) == ["cmd+l", "cmd+opt+l"])
        #expect(registry.shortcut(for: .unifiedInput, in: .global) == "cmd+l")
        #expect(registry.binding(forKey: "cmd+opt+l", in: .global)?.command == .unifiedInput)
        #expect(registry.shortcuts[.save] == nil)
        #expect(registry.shortcuts[.clearTerminalScrollback] == nil)
        // Reserved key, unknown scope, missing key.
        #expect(registry.problems.count == 3)
        #expect(registry.shortcuts[.home] == "cmd+shift+h")
    }

    @Test func writingASettingRoundTrips() {
        let rebound = KeybindingEntry.setting(nil, command: .home, key: "cmd+shift+j")
        let written = KeybindingEntry.setting(rebound, command: .clearTerminal, key: "cmd+opt+c")
        let registry = CommandRegistry(overrides: written)
        #expect(registry.problems.isEmpty)
        #expect(registry.shortcuts[.home] == "cmd+shift+j")
        #expect(registry.shortcuts[.clearTerminal] == "cmd+opt+c")
        // Stays terminal-scoped: the default scope isn't written out.
        #expect(registry.binding(forKey: "cmd+opt+c", in: .global) == nil)
        let removed = KeybindingEntry.setting(written, command: .home, key: nil)
        #expect(CommandRegistry(overrides: removed).shortcuts[.home] == nil)
        let reset = KeybindingEntry.setting(removed, command: .home, key: nil, reset: true)
        #expect(CommandRegistry(overrides: reset).shortcuts[.home] == "cmd+shift+h")
        let empty = KeybindingEntry.setting(KeybindingEntry.setting(reset, command: .clearTerminal, key: nil, reset: true),
                                            command: .home, key: nil, reset: true)
        #expect(empty == nil)
        #expect(KeyChord.display("cmd+shift+f") == "⇧⌘F")
        #expect(KeyChord.display("ctrl+shift+`") == "⌃⇧`")
    }
}

@Suite struct KeybindingEditingTests {
    @Test func addRemoveAndResetOneBindingAtATime() {
        // Add ⌘J for Toggle Comment in the editor only, keeping ⌘/.
        var value = KeybindingEntry.adding("cmd+j", command: .toggleComment, scope: .editor, to: nil)
        var registry = CommandRegistry(overrides: value)
        #expect(registry.bindings.filter { $0.command == .toggleComment }.map(\.key) == ["cmd+/", "cmd+j"])
        #expect(registry.binding(forKey: "cmd+j", in: KeyContext(focus: .editor))?.command == .toggleComment)
        #expect(KeybindingEntry.customizes(.toggleComment, in: value))
        // Remove the built-in ⌘/: a removal entry for that key only.
        let slash = registry.bindings.first { $0.command == .toggleComment && $0.key == "cmd+/" }!
        value = KeybindingEntry.removing(slash, from: value)
        registry = CommandRegistry(overrides: value)
        #expect(registry.bindings.filter { $0.command == .toggleComment }.map(\.key) == ["cmd+j"])
        // Adding ⌘/ back drops the removal rather than adding a user binding.
        value = KeybindingEntry.adding("cmd+/", command: .toggleComment, to: value)
        registry = CommandRegistry(overrides: value)
        #expect(registry.bindings.first { $0.key == "cmd+/" }?.source == .builtIn)
        // Remove the person's ⌘J; nothing left to reset.
        let j = registry.bindings.first { $0.command == .toggleComment && $0.key == "cmd+j" }!
        value = KeybindingEntry.removing(j, from: value)
        #expect(value == nil)
        #expect(!KeybindingEntry.customizes(.toggleComment, in: value))
    }

    @Test func removingScopedBuiltInKeepsCustomBindingInAnotherScope() {
        // Bind ⌘N to New Chat in the sidebar, then remove New Chat's built-in ⌘N for Chat.
        var value = KeybindingEntry.adding("cmd+n", command: .newChat, scope: .sidebar, to: nil)
        var registry = CommandRegistry(overrides: value)
        let chatCmdN = registry.bindings.first { $0.command == .newChat && $0.key == "cmd+n" && $0.scope == .chat }!
        value = KeybindingEntry.removing(chatCmdN, from: value)
        registry = CommandRegistry(overrides: value)
        #expect(registry.binding(forKey: "cmd+n", in: KeyContext(focus: .sidebar))?.command == .newChat)
        #expect(registry.binding(forKey: "cmd+n", in: KeyContext(focus: .chat)) == nil)
        // Adding ⌘N back in Chat drops the removal and restores the built-in binding.
        value = KeybindingEntry.adding("cmd+n", command: .newChat, scope: .chat, to: value)
        registry = CommandRegistry(overrides: value)
        #expect(registry.binding(forKey: "cmd+n", in: KeyContext(focus: .chat))?.source == .builtIn)
        #expect(registry.binding(forKey: "cmd+n", in: KeyContext(focus: .sidebar))?.command == .newChat)
    }

    @Test func popupBindingsAndOptionDefaults() {
        let defaults = CommandRegistry()
        #expect(defaults.problems.isEmpty)
        // Consistent ⌥ popup alternates for pane-opening commands.
        #expect(defaults.binding(forKey: "cmd+opt+j", in: .global) == KeyBinding(key: "cmd+opt+j", command: .showTerminal, scope: .global, source: .builtIn, popup: true))
        #expect(defaults.binding(forKey: "cmd+opt+y", in: .global)?.popup == true)
        #expect(defaults.binding(forKey: "cmd+opt+shift+m", in: .global)?.popup == true)
        #expect(defaults.binding(forKey: "cmd+opt+shift+h", in: .global)?.popup == true)
        #expect(defaults.binding(forKey: "cmd+opt+k", in: .global)?.command == .newChat)
        #expect(defaults.binding(forKey: "cmd+opt+k", in: .global)?.popup == true)
        // Terminal keeps ⌥⌘K for Clear Scrollback in its more specific scope.
        #expect(defaults.binding(forKey: "cmd+opt+k", in: KeyContext(focus: .terminal))?.command == .clearTerminalScrollback)
        // ⌥⌘1–⌥⌘9 are reserved for Go menu popup alternates.
        if case .success = KeyChord.normalize("cmd+opt+1") { Issue.record("cmd+opt+1 should be reserved") }

        // User popup and explicit pane bindings round-trip via SettingValue.
        var value = KeybindingEntry.adding("cmd+opt+p", command: .showPlan, popup: true, to: nil)
        value = KeybindingEntry.adding("cmd+ctrl+,", command: .settings, popup: false, to: value)
        let custom = CommandRegistry(overrides: value)
        #expect(custom.problems.isEmpty)
        let planBinding = custom.binding(forKey: "cmd+opt+p", in: .global)
        #expect(planBinding?.command == .showPlan)
        #expect(planBinding?.popup == true)
        let settingsPaneBinding = custom.binding(forKey: "cmd+ctrl+,", in: .global)
        #expect(settingsPaneBinding?.command == .settings)
        #expect(settingsPaneBinding?.popup == false)
        // Menu keeps default ⌘, for Settings rather than the explicit pane override.
        #expect(custom.shortcut(for: .settings, in: .global) == "cmd+,")

        // Reject popup on a command that doesn't open a pane.
        let invalid = CommandRegistry(overrides: .array([
            .object(["key": .string("cmd+opt+s"), "command": .string("save"), "popup": .bool(true)])
        ]))
        #expect(invalid.problems.count == 1)
    }
}

/// The `commands.keybindings` list that replaces each command's shortcuts with the given key
/// (an empty key only removes them).
func rebinding(_ keys: [String: String]) -> SettingValue {
    .array(keys.keys.sorted().flatMap { command -> [SettingValue] in
        let removal = SettingValue.object(["command": .string("-" + command)])
        guard let key = keys[command], !key.isEmpty else { return [removal] }
        return [removal, .object(["key": .string(key), "command": .string(command)])]
    })
}
