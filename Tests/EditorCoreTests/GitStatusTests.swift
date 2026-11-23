import Foundation
import Testing
@testable import EditorCore

@Test func gitStatusPreservesBothSidesAndLiteralPaths() {
    let records = ["# branch.head (detached)", "# branch.ab +2 -1",
                   "1 MM N... 100644 100644 100644 a b  spaced",
                   "2 R. N... 100644 100644 100644 a b R100 new\nname", "-old",
                   "u UU N... 100644 100644 100644 100644 a b c conflict", "? -untracked"]
    let status = GitStatus(porcelain: Data(records.joined(separator: "\0").utf8))
    #expect(status.branch == "(detached)")
    #expect(status.tracking == "+2 -1")
    #expect(status.changes.map(\.path) == [" spaced", "new\nname", "conflict", "-untracked"])
    #expect(status.changes[0].index == "M" && status.changes[0].worktree == "M")
    #expect(status.changes[1].original == "-old")
    #expect(status.changes[2].conflicted)
    #expect(status.changes[3].worktree == "?")
}

@Test func fileModesKeepTheSelectedSideAfterItsLastHunkMoves() {
    let unstaged = GitChange(path: "file", original: nil, index: ".", worktree: "M", conflicted: false)
    let staged = GitChange(path: "file", original: nil, index: "M", worktree: ".", conflicted: false)
    #expect(FileViewMode.file.available(for: unstaged) == [.file, .unstaged])
    #expect(FileViewMode.file.available(for: staged) == [.file, .staged])
    #expect(FileViewMode.unstaged.available(for: staged) == [.file, .unstaged, .staged])
    #expect(FileViewMode.staged.available(for: nil) == [.file, .staged])
    #expect(FileViewMode.file.available(for: nil) == [.file])
}
