import Foundation
import Testing
@testable import EditorCore
@testable import PreAgents

@Suite struct SidebarCloseTests {
    private func file(_ name: String) -> SmartEntry { SmartEntry(id: "file:/\(name)", kind: .file, title: name) }
    private let folder = SmartEntry(id: "folder:/alpha", kind: .mainFolder, title: "Alpha", isPersistent: true)
    private let changes = SmartEntry.changes(count: 0)

    /// Tokens | Lexer, Lexer focused, both in the recent files (Lexer newest).
    private func tokensAndLexer() -> (MainAreaState, RecentFiles) {
        var area = MainAreaState()
        let tokens = area.open(file("Tokens.swift"))
        area.open(file("Lexer.swift"), at: .split(tokens, .right))
        var recents = RecentFiles()
        recents.record(file("Tokens.swift"))
        recents.record(file("Lexer.swift"))
        return (area, recents)
    }

    @Test func closingAFileClosesItsPaneAndDismissesItsRowImmediately() {
        var (area, recents) = tokensAndLexer()
        var close = SidebarClose()
        let focused = area.layout.focusedPane
        close.close(file("Lexer.swift"), area: &area, recents: &recents)
        #expect(area.layout.leaves.map(\.entry) == ["file:/Tokens.swift"])
        #expect(area.layout.focusedPane == focused)
        #expect(area.layout.slots.count == 2)
        #expect(area.focusedEntry == nil)
        #expect(recents.entries.map(\.title) == ["Tokens.swift"])
        #expect(close.hidden.isEmpty)
        let list = SidebarList(entries: [folder] + recents.entries, close: close)
        #expect(list.recent.map(\.title) == ["Tokens.swift"])
    }

    @Test func undoBringsTheLayoutBackExactly() {
        var (area, recents) = tokensAndLexer()
        let before = area
        let recentsBefore = recents
        var close = SidebarClose()
        close.close(file("Lexer.swift"), area: &area, recents: &recents)
        let undone = close.undo(area: &area, recents: &recents)
        #expect(undone?.entry.id == "file:/Lexer.swift")
        #expect(area == before)
        #expect(recents == recentsBefore)
        #expect(close.last == nil)
        #expect(close.undo(area: &area, recents: &recents) == nil)
    }

    @Test func undoAfterTheLayoutChangedReopensAtTheRememberedPlace() {
        var (area, recents) = tokensAndLexer()
        var close = SidebarClose()
        close.close(file("Lexer.swift"), area: &area, recents: &recents)
        area.open(file("Parser.swift"), at: .split(area.layout.leadingPane!, .bottom))
        close.undo(area: &area, recents: &recents)
        #expect(area.layout.pane(containing: "file:/Lexer.swift") != nil)
        #expect(area.layout.pane(containing: "file:/Parser.swift") != nil)
        #expect(area.focusedEntry == "file:/Lexer.swift")
    }

    @Test func onlyAFocusChangeStillRestoresExactly() {
        var (area, recents) = tokensAndLexer()
        let before = area
        var close = SidebarClose()
        close.close(file("Lexer.swift"), area: &area, recents: &recents)
        area.focus(area.layout.leadingPane!)
        close.undo(area: &area, recents: &recents)
        #expect(area == before)
    }

    @Test func closingAPersistentEntryHidesItAndUndoShowsIt() {
        var area = MainAreaState()
        let slot = area.open(folder)
        var recents = RecentFiles()
        var close = SidebarClose()
        close.close(folder, area: &area, recents: &recents)
        #expect(area.layout.slots.count == 1)
        #expect(area.layout.isBlank(slot))
        #expect(close.hidden == [folder.id])
        close.undo(area: &area, recents: &recents)
        #expect(close.hidden.isEmpty)
        #expect(area.layout.leaves.map(\.entry) == [folder.id])
    }

    @Test func aSidebarOnlyEntryStaysOutOfTheMainAreaOnUndo() {
        var (area, recents) = tokensAndLexer()
        recents.record(file("Parser.swift"))
        let before = area
        var close = SidebarClose()
        close.close(file("Parser.swift"), area: &area, recents: &recents)
        area.open(file("Grammar.swift"))
        close.undo(area: &area, recents: &recents)
        #expect(area.layout.pane(containing: "file:/Parser.swift") == nil)
        #expect(recents.entries.first?.title == "Parser.swift")
        _ = before
    }

    @Test func closingThePopupsEntryClosesThePopupAndUndoReopensIt() {
        var (area, recents) = tokensAndLexer()
        area.openPopup(file("Lexer.swift"))
        let before = area
        var close = SidebarClose()
        close.close(file("Lexer.swift"), area: &area, recents: &recents)
        #expect(area.popup == nil)
        close.undo(area: &area, recents: &recents)
        #expect(area == before)
        // Expanding the restored popup still goes back to where it came from.
        area.expandPopup()
        #expect(area.layout.leaves.map(\.entry) == ["file:/Tokens.swift", "file:/Lexer.swift"])
    }

    @Test func unhidingForgetsItsClose() {
        var area = MainAreaState()
        var recents = RecentFiles()
        var close = SidebarClose()
        close.close(changes, area: &area, recents: &recents)
        close.unhide(changes.id)
        #expect(close.hidden.isEmpty)
        #expect(close.last == nil)
    }

    @Test func closingANonPersistentFixtureEntryHidesImmediatelyAndUndoes() {
        let fixtureFile = SmartEntry(id: "fixture:lexer", kind: .file, title: "Lexer.swift")
        let fixtureOther = SmartEntry(id: "fixture:tokens", kind: .file, title: "Tokens.swift")
        var area = MainAreaState()
        area.open(fixtureFile)
        var recents = RecentFiles()
        var close = SidebarClose()
        close.close(fixtureFile, area: &area, recents: &recents)
        let closed = SidebarList(entries: [folder, fixtureFile, fixtureOther], close: close)
        #expect(closed.recent.map(\.id) == [fixtureOther.id])
        close.undo(area: &area, recents: &recents)
        let undone = SidebarList(entries: [folder, fixtureFile, fixtureOther], close: close)
        #expect(undone.recent.map(\.id) == [fixtureFile.id, fixtureOther.id])
        #expect(area.focusedEntry == fixtureFile.id)
    }

    // MARK: The sidebar's rows

    @Test func hiddenEntriesAreLeftOut() {
        var area = MainAreaState()
        var recents = RecentFiles()
        var close = SidebarClose()
        close.close(changes, area: &area, recents: &recents)
        let list = SidebarList(entries: [folder, changes], close: close)
        #expect(list.visibleEntries.map(\.title) == ["Alpha"])
        #expect(list.persistent.count == 2)
    }

    // MARK: Persistence

    @Test func mainAreaStoreRoundTripsAndPrunesHiddenEntries() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "pre-hidden-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let mainID = SmartEntry.folderID(dir)
        let missingID = "folder:/tmp/pre-definitely-missing-\(UUID().uuidString)"
        let stored = MainAreaStore.File(state: MainAreaState(), recentFiles: [],
                                        hidden: [mainID, "changes", missingID])
        try MainAreaStore.save(stored, main: dir)

        let loaded = try #require(MainAreaStore.load(main: dir))
        #expect(loaded.hidden == ["changes", mainID])
    }

    // MARK: Supporting edits

    @Test func recentsInsertKeepsThePosition() {
        var recents = RecentFiles()
        for name in ["c", "b", "a"] { recents.record(file(name)) }
        recents.remove("file:/b")
        recents.insert(file("b"), at: 1)
        #expect(recents.entries.map(\.title) == ["a", "b", "c"])
    }

    @Test func referenceInsertKeepsThePosition() {
        var folders = WindowFolders(main: URL(filePath: "/m"), references: [URL(filePath: "/a"), URL(filePath: "/c")])
        folders.insertReference(URL(filePath: "/b"), at: 1)
        #expect(folders.references.map(\.lastPathComponent) == ["a", "b", "c"])
        folders.insertReference(URL(filePath: "/m"), at: 0)
        #expect(folders.references.count == 3)
    }

    // MARK: Separator geometry

    @Test func closingFirstDynamicEntryIgnoresDepartingRowAnimationAndDisappear() {
        var sep = SidebarSeparatorPosition()
        sep.setEdges(upperID: "build", lowerID: "file:/Lexer.swift")
        sep.reportUpper(234.0, for: "build")
        sep.reportLower(256.5, for: "file:/Lexer.swift")
        #expect(sep.y == 245.25)
        #expect(sep.gap == 22.5)

        // Closing Lexer.swift promotes Tokens.swift to first dynamic entry.
        sep.setEdges(upperID: "build", lowerID: "file:/Tokens.swift")
        sep.reportLower(256.5, for: "file:/Tokens.swift")

        // During NSTableView's removal animation, departing Lexer.swift slides up past `upper`
        // and then fires onDisappear; both stale callbacks must be ignored.
        let moved = sep.reportLower(224.5, for: "file:/Lexer.swift")
        let cleared = sep.clearLower(for: "file:/Lexer.swift")
        #expect(!moved)
        #expect(!cleared)
        #expect(sep.lower == 256.5)
        #expect(sep.gap == 22.5)
        #expect(sep.y == 245.25)
    }

    @Test func hidingLastPersistentEntryIgnoresDepartingRowAndFollowsNewBoundary() {
        var sep = SidebarSeparatorPosition()
        sep.setEdges(upperID: "build", lowerID: "file:/Lexer.swift")
        sep.reportUpper(234.0, for: "build")
        sep.reportLower(256.5, for: "file:/Lexer.swift")

        // Hiding `build` promotes `zsh` to last persistent entry and shifts Lexer.swift up.
        sep.setEdges(upperID: "zsh", lowerID: "file:/Lexer.swift")
        sep.reportUpper(202.0, for: "zsh")
        sep.reportLower(224.5, for: "file:/Lexer.swift")

        // Departing `build` callbacks are ignored.
        let moved = sep.reportUpper(170.0, for: "build")
        let cleared = sep.clearUpper(for: "build")
        #expect(!moved)
        #expect(!cleared)
        #expect(sep.upper == 202.0)
        #expect(sep.lower == 224.5)
        #expect(sep.y == 213.25)
    }

    @Test func scrollingEdgeOffScreenFollowsRemainingRowAtRememberedGap() {
        var sep = SidebarSeparatorPosition()
        sep.setEdges(upperID: "build", lowerID: "file:/Lexer.swift")
        sep.reportUpper(234.0, for: "build")
        sep.reportLower(256.5, for: "file:/Lexer.swift")

        // Current upper edge scrolls off the top.
        let cleared = sep.clearUpper(for: "build")
        #expect(cleared)
        #expect(sep.upper == nil)
        #expect(sep.y == 245.25)

        // Lower edge scrolls up; separator follows it at gap / 2 above it.
        sep.reportLower(80.0, for: "file:/Lexer.swift")
        #expect(sep.y == 68.75)

        // Both edges scrolled out -> hidden.
        sep.clearLower(for: "file:/Lexer.swift")
        #expect(sep.y == nil)
    }

    @Test func unreportedNewEdgeDropsStaleCoordinate() {
        var sep = SidebarSeparatorPosition()
        sep.setEdges(upperID: "build", lowerID: "file:/Lexer.swift")
        sep.reportUpper(234.0, for: "build")
        sep.reportLower(256.5, for: "file:/Lexer.swift")

        // New upper edge is off-screen so it never reports.
        sep.setEdges(upperID: "zsh", lowerID: "file:/Lexer.swift")
        let dropped = sep.dropStaleUpperIfUnreported()
        #expect(dropped)
        #expect(sep.upper == nil)
        #expect(sep.y == 245.25)
    }

    @Test func leftSwipeAsksBeforeHidingPersistentEntriesAndDiscardingEdits() {
        let reference = SmartEntry.referenceFolder(URL(fileURLWithPath: "/tmp/ref"))
        #expect(SidebarSwipeActions.for(file("A.swift"), isUnsaved: false) == nil)
        #expect(SidebarSwipeActions.for(file("A.swift"), isUnsaved: true) == .saveOrDiscard)
        #expect(SidebarSwipeActions.for(folder, isUnsaved: false) == .confirm("Hide"))
        #expect(SidebarSwipeActions.for(changes, isUnsaved: false) == .confirm("Hide"))
        #expect(SidebarSwipeActions.for(reference, isUnsaved: false) == .confirm("Remove"))
    }

    @Test func entriesTheUserPinnedCanOnlyBeUnpinned() {
        let a = file("A.swift")
        let pins = SidebarPins(pinned: [a.id, "chat:1", "build:1", folder.id])
        let chat = SmartEntry(id: "chat:1", kind: .chat, title: "Fix", isPersistent: true)
        let build = SmartEntry(id: "build:1", kind: .build, title: "make", isPersistent: true)
        #expect(pins.keeps(a, isLive: false, hasMainFolder: true))
        #expect(pins.keeps(chat, isLive: false, hasMainFolder: true))
        #expect(!pins.keeps(chat, isLive: true, hasMainFolder: true))
        #expect(!pins.keeps(build, isLive: false, hasMainFolder: true))
        #expect(!pins.keeps(folder, isLive: false, hasMainFolder: true))
        #expect(!pins.keeps(changes, isLive: false, hasMainFolder: true))
        #expect(SidebarSwipeActions.for(a, isUnsaved: false, isKept: true) == .confirm("Unpin"))
        #expect(SidebarSwipeActions.for(a, isUnsaved: true, isKept: true) == .saveOrDiscard)
    }

    @Test func leftSwipeOnTerminalsAndChatsAsksOnlyWhileRunningAndLaunchersAskHide() {
        let shell = SmartEntry(id: "terminal:1", kind: .terminal, title: "zsh", isPersistent: true)
        let chat = SmartEntry(id: "chat:1", kind: .chat, title: "Fix", isPersistent: true)
        #expect(SidebarSwipeActions.for(shell, isUnsaved: false) == nil)
        #expect(SidebarSwipeActions.for(shell, isUnsaved: false, isBusy: true) == .confirm("Terminate"))
        #expect(SidebarSwipeActions.for(chat, isUnsaved: false) == nil)
        #expect(SidebarSwipeActions.for(chat, isUnsaved: false, isBusy: true) == .confirm("Stop"))
        #expect(SidebarSwipeActions.for(.terminalLauncher, isUnsaved: false) == .confirm("Hide"))
        #expect(SidebarSwipeActions.for(.chatLauncher, isUnsaved: false) == .confirm("Hide"))
    }
}
