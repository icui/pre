import Foundation

/// Sidebar contents for prototyping before the real sources (files, Git, chats) exist.
public enum SidebarFixture: String, CaseIterable, Sendable {
    /// The mid-task state from DESIGN.md's sketch.
    case midTask
    /// Enough rows to overflow any window, to check scrolling under the input box.
    case overflow
    /// Home and one more persistent entry, for checking a row beside the selection.
    case minimal

    public var entries: [SmartEntry] {
        switch self {
        case .minimal:
            return [.home(pinned: true), .changes(count: 0)]
        case .midTask:
            return Self.midTaskEntries
        case .overflow:
            return Self.midTaskEntries + (1...40).map { index in
                SmartEntry(
                    id: "fixture.file.\(index)",
                    kind: .file,
                    title: "GeneratedFile\(index).swift",
                    detail: "Sources/Generated",
                    badge: index % 7 == 0 ? .modified : nil
                )
            } + [
                SmartEntry(id: "fixture.long", kind: .file,
                           title: "AVeryLongFileNameThatShouldTruncateInsteadOfWrapping.swift",
                           detail: "Sources/Some/Deeply/Nested/Folder/Structure", badge: .unsaved)
            ]
        }
    }

    private static let midTaskEntries: [SmartEntry] = [
        .mainFolder(URL(fileURLWithPath: "/Users/me/pre")),
        .referenceFolder(URL(fileURLWithPath: "/Users/me/swift-syntax")),
        .changes(count: 3),
        SmartEntry(id: "chat.fix-parser", kind: .chat, title: "Fix parser", badge: .needsYou, isPersistent: true, chatProvider: .claude),
        SmartEntry(id: "terminal.zsh", kind: .terminal, title: "zsh", detail: "~/pre", isPersistent: true),
        SmartEntry(id: "build.swift-build", kind: .build, title: "swift build", badge: .exited(code: 1), isPersistent: true),
        SmartEntry(id: "file.Lexer.swift", kind: .file, title: "Lexer.swift", detail: "Sources/Parser"),
        SmartEntry(id: "file.Tokens.swift", kind: .file, title: "Tokens.swift", detail: "Sources/Parser", badge: .modified),
        SmartEntry(id: "chat.add-tests", kind: .chat, title: "Add tests", detail: "Finished 1 h ago", chatProvider: .codex),
        SmartEntry(id: "commit.a1b2c3", kind: .commit, title: "Fix lexer"),
        SmartEntry(id: "closed.Parser.swift", kind: .recentlyClosed, title: "Parser.swift", detail: "Closed 5 min ago"),
    ]
}
