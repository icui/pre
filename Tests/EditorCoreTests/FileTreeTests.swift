import EditorCore
import Foundation
import Testing

struct FileTreeTests {
    @Test func foldersComeFirstInFinderOrder() throws {
        let root = try TemporaryFolder()
        let fm = FileManager.default
        for folder in ["Sources", "docs", "Tests"] {
            try fm.createDirectory(at: root.url.appending(path: folder), withIntermediateDirectories: true)
        }
        for file in ["b.swift", "a10.swift", "a2.swift", "README.md", ".gitignore"] {
            try Data().write(to: root.url.appending(path: file))
        }
        let names = try FileTree.children(of: root.url).map(\.name)
        #expect(names == ["docs", "Sources", "Tests", ".gitignore", "a2.swift", "a10.swift", "b.swift", "README.md"])
    }

    @Test func gitFinderAndPreMetadataAreHidden() throws {
        let root = try TemporaryFolder()
        try FileManager.default.createDirectory(at: root.url.appending(path: ".git"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: root.url.appending(path: ".pre"), withIntermediateDirectories: true)
        try Data().write(to: root.url.appending(path: ".DS_Store"))
        try Data().write(to: root.url.appending(path: "main.swift"))
        #expect(try FileTree.children(of: root.url).map(\.name) == ["main.swift"])
    }

    @Test func onlyOneLevelIsListedAndPackagesAreFiles() throws {
        let root = try TemporaryFolder()
        let fm = FileManager.default
        try fm.createDirectory(at: root.url.appending(path: "Sources/Deep"), withIntermediateDirectories: true)
        try fm.createDirectory(at: root.url.appending(path: "Tool.app/Contents"), withIntermediateDirectories: true)
        let nodes = try FileTree.children(of: root.url)
        #expect(nodes.map(\.name) == ["Sources", "Tool.app"])
        #expect(nodes.map(\.isDirectory) == [true, false])
        #expect(try FileTree.children(of: nodes[0].url).map(\.name) == ["Deep"])
    }
}

struct FileOutlineTests {
    private func tree() throws -> TemporaryFolder {
        let root = try TemporaryFolder()
        let fm = FileManager.default
        try fm.createDirectory(at: root.url.appending(path: "Sources/Parser"), withIntermediateDirectories: true)
        for file in ["Sources/Parser/Lexer.swift", "Sources/main.swift", "README.md"] {
            try Data().write(to: root.url.appending(path: file))
        }
        return root
    }

    private func describe(_ outline: FileOutline) -> [String] {
        outline.rows.map { String(repeating: "  ", count: $0.depth) + $0.node.name + ($0.isExpanded ? "/" : "") }
    }

    @Test func expandingShowsChildrenIndentedUnderTheirFolder() throws {
        let root = try tree()
        var outline = FileOutline(root: root.url)
        #expect(describe(outline) == ["Sources", "README.md"])
        let sources = root.url.appending(path: "Sources").standardizedFileURL
        outline.expand(sources)
        outline.expand(sources.appending(path: "Parser"))
        #expect(describe(outline) == ["Sources/", "  Parser/", "    Lexer.swift", "  main.swift", "README.md"])
    }

    @Test func collapsingHidesDescendantsButRemembersTheirState() throws {
        let root = try tree()
        var outline = FileOutline(root: root.url)
        let sources = root.url.appending(path: "Sources").standardizedFileURL
        outline.expand(sources)
        outline.expand(sources.appending(path: "Parser"))
        outline.toggle(sources)
        #expect(describe(outline) == ["Sources", "README.md"])
        outline.toggle(sources)
        #expect(describe(outline) == ["Sources/", "  Parser/", "    Lexer.swift", "  main.swift", "README.md"])
    }

    @Test func foldersAreListedOnlyWhenFirstExpanded() throws {
        let listed = Listed()
        var outline = FileOutline(root: URL(fileURLWithPath: "/r")) { folder in
            listed.append(folder.path)
            return folder.path == "/r" ? [FileNode(url: URL(fileURLWithPath: "/r/a"), name: "a", isDirectory: true)] : []
        }
        #expect(listed.paths == ["/r"])
        outline.expand(URL(fileURLWithPath: "/r/a"))
        outline.collapse(URL(fileURLWithPath: "/r/a"))
        outline.expand(URL(fileURLWithPath: "/r/a"))
        #expect(listed.paths == ["/r", "/r/a"])
    }

    @Test func arrowKeysExpandEnterCollapseAndClimb() throws {
        let root = try tree()
        var outline = FileOutline(root: root.url)
        let sources = FileNode.canonical(root.url.appending(path: "Sources"))
        let parser = FileNode.canonical(sources.appending(path: "Parser"))
        #expect(outline.moveRight(from: sources) == sources)
        #expect(outline.isExpanded(sources))
        #expect(outline.moveRight(from: sources) == parser)
        #expect(outline.moveLeft(from: parser) == sources)
        #expect(outline.moveLeft(from: sources) == sources)
        #expect(!outline.isExpanded(sources))
        // At the top level there is no parent row to climb to.
        #expect(outline.moveLeft(from: sources) == sources)
        let readme = FileNode.canonical(root.url.appending(path: "README.md"))
        #expect(outline.moveRight(from: readme) == readme)
    }

    @Test func anUnreadableFolderRecordsItsFailure() {
        struct Denied: Error {}
        let outline = FileOutline(root: URL(fileURLWithPath: "/r")) { _ in throw Denied() }
        #expect(outline.rows.isEmpty)
        #expect(outline.failures[URL(fileURLWithPath: "/r")] != nil)
    }
}

private final class Listed: @unchecked Sendable {
    private(set) var paths: [String] = []
    func append(_ path: String) { paths.append(path) }
}
