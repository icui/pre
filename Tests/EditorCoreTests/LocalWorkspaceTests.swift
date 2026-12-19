import EditorCore
import Foundation
import Testing

struct LocalWorkspaceTests {
    @Test func listingMatchesTheFileTreeAndNeedsNoExecution() throws {
        let root = try TemporaryFolder()
        let fm = FileManager.default
        try fm.createDirectory(at: root.url.appending(path: "Sources/App"), withIntermediateDirectories: true)
        try Data().write(to: root.url.appending(path: "README.md"))
        let workspace = try LocalWorkspace(root: root.url)
        #expect(try workspace.children(of: root.url, in: workspace.id) == FileTree.children(of: root.url))
        let sources = root.url.appending(path: "Sources")
        #expect(try workspace.children(of: sources, in: workspace.id) == FileTree.children(of: sources))
    }

    @Test func missingFolderFailsWithTheFileSystemError() throws {
        let root = try TemporaryFolder()
        let workspace = try LocalWorkspace(root: root.url)
        let missing = root.url.appending(path: "gone")
        let direct = #expect(throws: (any Error).self) { try FileTree.children(of: missing) }
        let viaWorkspace = #expect(throws: (any Error).self) { try workspace.children(of: missing, in: workspace.id) }
        #expect(direct?.localizedDescription == viaWorkspace?.localizedDescription)
    }

    @Test func forgedWorkspaceIdentityIsRejected() throws {
        let root = try TemporaryFolder()
        let workspace = try LocalWorkspace(root: root.url)
        let forged = Identity<Workspace>()
        #expect(throws: LocalWorkspaceError.wrongWorkspace) { try workspace.children(of: root.url, in: forged) }
        #expect(throws: LocalWorkspaceError.wrongWorkspace) { try workspace.access(to: root.url, in: forged) }
    }

    @Test func traversalOutOfTheRootIsRejected() throws {
        let parent = try TemporaryFolder()
        let fm = FileManager.default
        let rootURL = parent.url.appending(path: "root")
        let outside = parent.url.appending(path: "outside")
        try fm.createDirectory(at: rootURL, withIntermediateDirectories: true)
        try fm.createDirectory(at: outside, withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: rootURL.appending(path: "escape"), withDestinationURL: outside)
        let workspace = try LocalWorkspace(root: rootURL)

        for url in [outside, rootURL.appending(path: "../outside"), rootURL.appending(path: "escape"), URL(filePath: "/etc")] {
            #expect(throws: LocalWorkspaceError.self) { try workspace.children(of: url, in: workspace.id) }
        }
        #expect(throws: LocalWorkspaceError.self) { try workspace.access(to: outside, in: workspace.id) }
    }

    @Test func networkLocationsAreNotLocal() throws {
        let remote = try #require(URL(string: "ssh://host/home/me/project"))
        #expect(throws: LocalWorkspaceError.notLocal(remote.absoluteString)) { try LocalWorkspace(root: remote) }
        #expect(throws: LocalWorkspaceError.self) {
            try TextFile.write("x", format: .standard, to: remote)
        }
    }

    @Test func fileAccessComesFromPermissions() throws {
        let root = try TemporaryFolder()
        let file = root.url.appending(path: "locked.txt")
        try Data().write(to: file)
        let workspace = try LocalWorkspace(root: root.url)
        #expect(try workspace.access(to: file, in: workspace.id) == [.read, .write])
        try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: file.path)
        #expect(try workspace.access(to: file, in: workspace.id) == [.read])
    }
}
