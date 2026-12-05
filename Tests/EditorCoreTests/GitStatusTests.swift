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

@Test func defaultChangesModePicksOnePredictableSide() {
    let unstaged = GitChange(path: "a", original: nil, index: ".", worktree: "M", conflicted: false)
    let untracked = GitChange(path: "b", original: nil, index: ".", worktree: "?", conflicted: false)
    let conflict = GitChange(path: "c", original: nil, index: "U", worktree: "U", conflicted: true)
    let both = GitChange(path: "d", original: nil, index: "M", worktree: "M", conflicted: false)
    let staged = GitChange(path: "e", original: nil, index: "M", worktree: ".", conflicted: false)
    let renamed = GitChange(path: "f", original: "old", index: "R", worktree: ".", conflicted: false)
    let clean = GitChange(path: "g", original: nil, index: ".", worktree: ".", conflicted: false)
    #expect(FileViewMode.defaultChanges(for: nil) == nil)
    #expect(FileViewMode.defaultChanges(for: clean) == nil)
    #expect(FileViewMode.defaultChanges(for: unstaged) == .unstaged)
    #expect(FileViewMode.defaultChanges(for: untracked) == .unstaged)
    #expect(FileViewMode.defaultChanges(for: conflict) == .conflicts)
    #expect(FileViewMode.file.available(for: conflict) == [.file, .conflicts, .unstaged])
    #expect(FileViewMode.defaultChanges(for: both) == .unstaged)
    #expect(FileViewMode.defaultChanges(for: staged) == .staged)
    #expect(FileViewMode.defaultChanges(for: renamed) == .staged)
}

@Test func fileViewModeSidebarLabelOmitsDefaultFileMode() {
    #expect(FileViewMode.file.sidebarLabel == nil)
    #expect(FileViewMode.unstaged.sidebarLabel == "Unstaged")
    #expect(FileViewMode.staged.sidebarLabel == "Staged")
    #expect(FileViewMode.comparison.sidebarLabel == "Compare")
}

@Test func badgeShortcutTargetBecomesNilWhenAlreadyInGitView() {
    let both = GitChange(path: "both", original: nil, index: "M", worktree: "M", conflicted: false)
    let staged = GitChange(path: "staged", original: nil, index: "M", worktree: ".", conflicted: false)

    #expect(FileViewMode.badgeShortcutTarget(for: both, currentMode: nil) == .unstaged)
    #expect(FileViewMode.badgeShortcutTarget(for: both, currentMode: .file) == .unstaged)
    #expect(FileViewMode.badgeShortcutTarget(for: staged, currentMode: .file) == .staged)
    #expect(FileViewMode.badgeShortcutTarget(for: nil, currentMode: .file) == nil)

    // Already in any Git view: badge is non-interactive.
    #expect(FileViewMode.badgeShortcutTarget(for: both, currentMode: .unstaged) == nil)
    #expect(FileViewMode.badgeShortcutTarget(for: both, currentMode: .staged) == nil)
    #expect(FileViewMode.badgeShortcutTarget(for: both, currentMode: .comparison) == nil)
    #expect(FileViewMode.badgeShortcutTarget(for: staged, currentMode: .staged) == nil)
}

@Test func fileViewModeAfterRowClickResetsFocusedAndPreservesMinimizedOrUnfocusedFiles() {
    // Closed/replaced files have no stored mode and open in `.file`.
    #expect(FileViewMode.modeAfterRowClick(current: nil, isFocusedPane: false, isSplitting: false) == .file)
    #expect(FileViewMode.modeAfterRowClick(current: nil, isFocusedPane: false, isSplitting: true) == .file)

    // Clicking a minimized or unfocused split pane preserves its current mode.
    #expect(FileViewMode.modeAfterRowClick(current: .unstaged, isFocusedPane: false, isSplitting: false) == .unstaged)
    #expect(FileViewMode.modeAfterRowClick(current: .staged, isFocusedPane: false, isSplitting: false) == .staged)
    #expect(FileViewMode.modeAfterRowClick(current: .comparison, isFocusedPane: false, isSplitting: false) == .comparison)

    // Clicking an already-focused pane without splitting resets it to `.file`.
    #expect(FileViewMode.modeAfterRowClick(current: .file, isFocusedPane: true, isSplitting: false) == .file)
    #expect(FileViewMode.modeAfterRowClick(current: .unstaged, isFocusedPane: true, isSplitting: false) == .file)
    #expect(FileViewMode.modeAfterRowClick(current: .staged, isFocusedPane: true, isSplitting: false) == .file)
    #expect(FileViewMode.modeAfterRowClick(current: .comparison, isFocusedPane: true, isSplitting: false) == .file)

    // Splitting preserves the current mode.
    #expect(FileViewMode.modeAfterRowClick(current: .unstaged, isFocusedPane: true, isSplitting: true) == .unstaged)
    #expect(FileViewMode.modeAfterRowClick(current: .staged, isFocusedPane: false, isSplitting: true) == .staged)
}

@Test func gitLineStatParsesNumstatZIncludingRenamesAndBinaries() {
    let payload = [
        "12\t3\tSources/Foo.swift",
        "1\t0\t", "old/name.swift", "new/name.swift",
        "-\t-\tAssets/logo.png",
        "-\t-\t", "old.bin", "new.bin",
        "0\t5\tdeleted.txt",
        "",
    ].joined(separator: "\0")
    let stats = GitLineStat.parse(numstatZ: Data(payload.utf8))
    #expect(stats == [
        "Sources/Foo.swift": GitLineStat(added: 12, removed: 3),
        "new/name.swift": GitLineStat(added: 1, removed: 0),
        "deleted.txt": GitLineStat(added: 0, removed: 5),
    ])
}

@Test func gitLineStatCountsUntrackedTextAndSkipsBinary() {
    #expect(GitLineStat.forUntracked(Data()) == GitLineStat(added: 0, removed: 0))
    #expect(GitLineStat.forUntracked(Data("one\ntwo\n".utf8)) == GitLineStat(added: 2, removed: 0))
    #expect(GitLineStat.forUntracked(Data("one\ntwo".utf8)) == GitLineStat(added: 2, removed: 0))
    #expect(GitLineStat.forUntracked(Data("single".utf8)) == GitLineStat(added: 1, removed: 0))
    #expect(GitLineStat.forUntracked(Data([0x41, 0x00, 0x42])) == nil)
    #expect(GitLineStat.total(of: [GitLineStat(added: 2, removed: 1), GitLineStat(added: 0, removed: 3)]) == GitLineStat(added: 2, removed: 4))
    #expect(!GitLineStat.total(of: []).isNonZero)
}
