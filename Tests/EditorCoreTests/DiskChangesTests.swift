import Foundation
import Testing
@testable import EditorCore

@Suite struct DiskChangesTests {
    let root = URL(filePath: "/w")

    @Test func renamePairsByFileIDWhicheverOrder() {
        let a = URL(filePath: "/w/a.txt"), b = URL(filePath: "/w/b.txt")
        let events = [DiskEvent(url: b, fileID: 7, isRenamed: true), DiskEvent(url: a, fileID: 7, isRenamed: true)]
        let changes = DiskChanges(events) { $0 == b }
        #expect(changes.renames == [.init(from: a, to: b)])
        #expect(changes.folders == [root])
        #expect(changes.changed == [a, b])
    }

    @Test func unpairedRenameIsACreateOrDelete() {
        let a = URL(filePath: "/w/a.txt")
        let changes = DiskChanges([DiskEvent(url: a, fileID: 7, isRenamed: true)]) { _ in false }
        #expect(changes.renames.isEmpty)
        #expect(changes.changed == [a])
    }

    @Test func renamedFolderMovesItsContents() {
        var changes = DiskChanges()
        changes.renames = [.init(from: URL(filePath: "/w/src"), to: URL(filePath: "/w/lib"))]
        #expect(changes.destination(of: URL(filePath: "/w/src/a/b.swift")) == URL(filePath: "/w/lib/a/b.swift"))
        #expect(changes.destination(of: URL(filePath: "/w/src")) == URL(filePath: "/w/lib"))
        #expect(changes.destination(of: URL(filePath: "/w/srcx/a")) == nil)
    }

    @Test func outlineRefreshRelistsLoadedFoldersAndForgetsGoneOnes() {
        final class Disk: @unchecked Sendable { var tree: [String: [FileNode]] = [:] }
        let disk = Disk()
        func node(_ path: String, dir: Bool = false) -> FileNode {
            FileNode(url: URL(filePath: path), name: URL(filePath: path).lastPathComponent, isDirectory: dir)
        }
        disk.tree = ["/w": [node("/w/src", dir: true), node("/w/a.txt")], "/w/src": [node("/w/src/x.swift")]]
        var outline = FileOutline(root: root) { url in
            guard let nodes = disk.tree[url.path] else { throw CocoaError(.fileReadNoSuchFile) }
            return nodes
        }
        outline.expand(URL(filePath: "/w/src"))
        #expect(outline.rows.map(\.node.name) == ["src", "x.swift", "a.txt"])

        // A file created at the root, and src renamed to lib.
        disk.tree = ["/w": [node("/w/lib", dir: true), node("/w/a.txt"), node("/w/b.txt")],
                     "/w/lib": [node("/w/lib/x.swift")]]
        var changes = DiskChanges()
        changes.folders = [root]
        changes.renames = [.init(from: URL(filePath: "/w/src"), to: URL(filePath: "/w/lib"))]
        outline.refresh(changes)
        #expect(outline.rows.map(\.node.name) == ["lib", "x.swift", "a.txt", "b.txt"])
        #expect(outline.children[URL(filePath: "/w/src")] == nil)

        // lib deleted.
        disk.tree = ["/w": [node("/w/a.txt")]]
        changes = DiskChanges()
        changes.folders = [root]
        outline.refresh(changes)
        #expect(outline.rows.map(\.node.name) == ["a.txt"])
        #expect(!outline.isExpanded(URL(filePath: "/w/lib")))
    }

    @Test func renamedEntryKeepsItsPaneMemoryAndRecentSlot() {
        var state = MainAreaState()
        let a = SmartEntry.file(URL(filePath: "/w/a.txt"), relativeTo: root)
        let b = SmartEntry.file(URL(filePath: "/w/b.txt"), relativeTo: root)
        let slot = state.open(.terminalLauncher)
        let pane = state.open(a, at: .replace(slot))
        _ = state.open(b, at: .split(pane, .right))
        state.rename(entry: a.id, to: "file:/w/c.txt")
        #expect(state.layout.pane(containing: "file:/w/c.txt") == pane)
        #expect(state.memory.record(for: a.id) == nil)
        #expect(state.memory.record(for: "file:/w/c.txt")?.pane == pane)
        if case let .split(anchor, edge)? = state.memory.record(for: b.id)?.fallback {
            #expect(anchor == "file:/w/c.txt")
            #expect(edge == .right)
        }

        var recents = RecentFiles()
        recents.record(a)
        recents.record(b)
        let c = SmartEntry.file(URL(filePath: "/w/c.txt"), relativeTo: root)
        recents.replace(a.id, with: c)
        #expect(recents.entries.map(\.id) == [b.id, c.id])
    }

    @Test func watcherReportsCreateRenameAndDelete() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "pre watch \(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let folder = FileNode.canonical(dir)
        let collected = Collected()
        let watcher = await MainActor.run {
            FolderWatcher(folders: [dir], latency: 0.05) { collected.events += $0 }
        }
        #expect(watcher != nil)
        try await Task.sleep(for: .milliseconds(300))
        let a = folder.appending(path: "a.txt"), b = folder.appending(path: "b.txt")
        try Data("x".utf8).write(to: a)
        try await waitFor { await MainActor.run { collected.events.contains { $0.url == a } } }
        try FileManager.default.moveItem(at: a, to: b)
        try await waitFor {
            await MainActor.run {
                DiskChanges(collected.events) { FileManager.default.fileExists(atPath: $0.path) }
                    .renames.contains(.init(from: a, to: b))
            }
        }
        await MainActor.run { collected.events = [] }
        try FileManager.default.removeItem(at: b)
        try await waitFor { await MainActor.run { collected.events.contains { $0.url == b } } }
        watcher?.stop()
    }

    @MainActor final class Collected { var events: [DiskEvent] = [] }

    private func waitFor(_ condition: () async -> Bool) async throws {
        for _ in 0..<60 {
            if await condition() { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        Issue.record("Timed out waiting for file-system events")
    }
}
