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
    #expect(FileViewMode.defaultChanges(for: conflict) == .unstaged)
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

@Test func fileViewModeAfterRowClickResetsFocusedAndClosedFiles() {
    // Closed files always open in the default file view, even if a stale mode was stored.
    #expect(FileViewMode.modeAfterRowClick(current: nil, isOpenInView: false, isFocusedView: false, isSplitting: false) == .file)
    #expect(FileViewMode.modeAfterRowClick(current: .unstaged, isOpenInView: false, isFocusedView: false, isSplitting: false) == .file)
    #expect(FileViewMode.modeAfterRowClick(current: .staged, isOpenInView: false, isFocusedView: false, isSplitting: true) == .file)

    // Clicking an open, unfocused view focuses it while preserving its current mode.
    #expect(FileViewMode.modeAfterRowClick(current: nil, isOpenInView: true, isFocusedView: false, isSplitting: false) == .file)
    #expect(FileViewMode.modeAfterRowClick(current: .unstaged, isOpenInView: true, isFocusedView: false, isSplitting: false) == .unstaged)
    #expect(FileViewMode.modeAfterRowClick(current: .staged, isOpenInView: true, isFocusedView: false, isSplitting: false) == .staged)
    #expect(FileViewMode.modeAfterRowClick(current: .comparison, isOpenInView: true, isFocusedView: false, isSplitting: false) == .comparison)

    // Clicking an already-focused view without splitting resets it to the default file view.
    #expect(FileViewMode.modeAfterRowClick(current: .file, isOpenInView: true, isFocusedView: true, isSplitting: false) == .file)
    #expect(FileViewMode.modeAfterRowClick(current: .unstaged, isOpenInView: true, isFocusedView: true, isSplitting: false) == .file)
    #expect(FileViewMode.modeAfterRowClick(current: .staged, isOpenInView: true, isFocusedView: true, isSplitting: false) == .file)
    #expect(FileViewMode.modeAfterRowClick(current: .comparison, isOpenInView: true, isFocusedView: true, isSplitting: false) == .file)

    // Splitting an open view preserves its current mode.
    #expect(FileViewMode.modeAfterRowClick(current: .unstaged, isOpenInView: true, isFocusedView: true, isSplitting: true) == .unstaged)
    #expect(FileViewMode.modeAfterRowClick(current: .staged, isOpenInView: true, isFocusedView: false, isSplitting: true) == .staged)
}
