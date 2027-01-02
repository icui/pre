import EditorCore
import Foundation
import PreWorkspaceUI
import Testing

/// File operations such as Move to Trash act on the selection, so it must never be hidden.
@MainActor struct FileExplorerModelTests {
    private let root = URL(filePath: "/r")
    private func explorer(_ mode: FileExplorerModel.Mode) -> FileExplorerModel {
        FileExplorerModel(root: root, mode: mode) { _ in [] }
    }

    @Test func revealIgnoresItemsTheExplorerNeverLists() {
        let explorer = explorer(.columns)
        explorer.reveal(root.appending(path: ".pre"))
        explorer.reveal(root.appending(path: ".pre/settings.json"))
        #expect(explorer.selection.isEmpty)
        explorer.reveal(root.appending(path: "a/b.txt"))
        #expect(explorer.selectedURLs.map(\.path) == ["/r/a/b.txt"])
    }

    @Test func switchingToTreeExpandsFoldersAboveTheSelection() {
        let explorer = explorer(.columns)
        explorer.selectSingle(root.appending(path: "a/b/c.txt"))
        explorer.mode = .tree
        #expect(explorer.outline.isExpanded(root.appending(path: "a")))
        #expect(explorer.outline.isExpanded(root.appending(path: "a/b")))
    }

    @Test func switchingToColumnsKeepsOnlyOneFoldersSelection() {
        let explorer = explorer(.tree)
        explorer.select([root.appending(path: "x.txt"), root.appending(path: "a/y.txt"), root.appending(path: "a/z.txt")])
        explorer.mode = .columns
        #expect(Set(explorer.selection.map(\.path)) == ["/r/a/y.txt", "/r/a/z.txt"])
    }
}
