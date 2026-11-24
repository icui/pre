import Foundation
import Testing
@testable import EditorCore

struct CommandRegistryTests {
    @Test func availabilityFollowsGitState() {
        let repo = GitCommandContext(status: GitStatus(porcelain: Data("? new.txt\0".utf8)),
                                     hasRemotes: true, canPush: true, remoteBusy: true)
        #expect(repo.allows(.stageAll))
        #expect(!repo.allows(.unstageAll))
        #expect(!repo.allows(.fetch))
        #expect(!repo.allows(.push))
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
        #expect(GitFileCommand.available(in: "Conflicts") == [.markResolved])
        #expect(!GitFileCommand.available(in: "Staged").contains(.discard))
        let action = GitFileCommand.stage.invocation("a.swift", group: "Unstaged")
        #expect(try JSONDecoder().decode(CommandInvocation.self, from: JSONEncoder().encode(action)) == action)
    }

    @Test func rebindAndDisable() {
        let registry = CommandRegistry(overrides: .object(["home": .string("shift+cmd+j"), "save": .string("")]))
        #expect(registry.shortcuts[.home] == "cmd+shift+j")
        #expect(registry.shortcuts[.save] == nil)
        #expect(registry.problems.isEmpty)
    }

    @Test func conflictAndInvalidBindings() {
        let registry = CommandRegistry(overrides: .object(["home": .string("cmd+k"), "save": .string("f"), "typo": .null]))
        #expect(registry.shortcuts[.home] == nil)
        #expect(registry.shortcuts[.unifiedInput] == nil)
        #expect(registry.shortcuts[.save] == "cmd+s")
        #expect(registry.problems.count == 3)
    }

    @Test func fileOperationCommandsAreRegisteredWithoutDefaultConflicts() {
        let registry = CommandRegistry()
        #expect(registry.problems.isEmpty)
        #expect(registry.shortcuts[.newFile] == "cmd+opt+n")
        #expect(registry.shortcuts[.newFolder] == "cmd+shift+n")
        #expect(EditorCommand.renameFile.arguments == ["path", "newName"])
        #expect(EditorCommand.moveToTrash.arguments == ["path"])
        let custom = CommandRegistry(overrides: .object(["moveToTrash": .string("cmd+delete")]))
        #expect(custom.shortcuts[.moveToTrash] == "cmd+delete")
        #expect(custom.problems.isEmpty)
    }
}
