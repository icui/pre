import Foundation
import Testing
@testable import EditorCore

@Suite struct SidebarPinsTests {
    private let mainFolder = SmartEntry.mainFolder(URL(filePath: "/workspace/app"))
    private let reference = SmartEntry.referenceFolder(URL(filePath: "/workspace/lib"))
    private let changes = SmartEntry.changes(count: 2)
    private let fileA = SmartEntry(id: "file:/workspace/app/A.swift", kind: .file, title: "A.swift")
    private let fileB = SmartEntry(id: "file:/workspace/app/B.swift", kind: .file, title: "B.swift")
    private let fileC = SmartEntry(id: "file:/workspace/app/C.swift", kind: .file, title: "C.swift")

    @Test func pinningDynamicEntriesMovesThemToPersistentInStablePinOrder() {
        var pins = SidebarPins()
        pins.pin(fileC.id, defaultPersistent: false)
        pins.pin(fileA.id, defaultPersistent: false)

        // Even when recent files reorder (A before B before C), pinned entries keep pin order (C then A).
        let raw = [mainFolder, changes, fileA, fileB, fileC]
        let list = SidebarList(entries: pins.apply(to: raw))
        #expect(list.persistent.map(\.id) == [mainFolder.id, changes.id, fileC.id, fileA.id])
        #expect(list.persistent.allSatisfy { $0.isPersistent })
        #expect(list.recent.map(\.id) == [fileB.id])
        #expect(list.recent.allSatisfy { !$0.isPersistent })

        // Reordering raw recents doesn't move pinned entries.
        let reordered = [mainFolder, changes, fileB, fileC, fileA]
        let list2 = SidebarList(entries: pins.apply(to: reordered))
        #expect(list2.persistent.map(\.id) == [mainFolder.id, changes.id, fileC.id, fileA.id])
        #expect(list2.recent.map(\.id) == [fileB.id])
    }

    @Test func unpinningUserPinnedEntryReturnsItToDynamicOrder() {
        var pins = SidebarPins()
        pins.toggle(fileB.id, defaultPersistent: false)
        #expect(pins.pinned == [fileB.id])

        pins.toggle(fileB.id, defaultPersistent: false)
        #expect(pins.isEmpty)

        let raw = [mainFolder, changes, fileA, fileB, fileC]
        let list = SidebarList(entries: pins.apply(to: raw))
        #expect(list.persistent.map(\.id) == [mainFolder.id, changes.id])
        #expect(list.recent.map(\.id) == [fileA.id, fileB.id, fileC.id])
    }

    @Test func unpinningDefaultPersistentEntryMovesItToDynamicAndRepinningRestoresSlot() {
        var pins = SidebarPins()
        pins.toggle(changes.id, defaultPersistent: true)
        pins.pin(fileA.id, defaultPersistent: false)

        let raw = [mainFolder, reference, changes, fileA, fileB]
        let unpinnedList = SidebarList(entries: pins.apply(to: raw))
        #expect(unpinnedList.persistent.map(\.id) == [mainFolder.id, reference.id, fileA.id])
        #expect(unpinnedList.recent.map(\.id) == [changes.id, fileB.id])
        #expect(unpinnedList.entry(id: changes.id)?.isPersistent == false)

        // Re-pinning Changes restores its built-in slot before user-pinned fileA.
        pins.toggle(changes.id, defaultPersistent: true)
        #expect(pins.unpinned.isEmpty)
        let repinnedList = SidebarList(entries: pins.apply(to: raw))
        #expect(repinnedList.persistent.map(\.id) == [mainFolder.id, reference.id, changes.id, fileA.id])
        #expect(repinnedList.recent.map(\.id) == [fileB.id])
    }

    @Test func homeIsLockedPersistentOnlyWithoutMainFolder() {
        let soloHome = SmartEntry.home(pinned: true)
        #expect(!SidebarPins.canToggle(soloHome, hasMainFolder: false))

        var pins = SidebarPins(unpinned: [SmartEntry.homeID])
        let noFolderApplied = pins.apply(to: [soloHome, changes])
        #expect(noFolderApplied.first(where: { $0.id == SmartEntry.homeID })?.isPersistent == true)
        #expect(noFolderApplied.first(where: { $0.id == changes.id })?.isPersistent == true)

        // With a main folder open, Home is toggleable like any other entry.
        let folderHome = SmartEntry.home(pinned: false)
        #expect(SidebarPins.canToggle(folderHome, hasMainFolder: true))
        pins = SidebarPins()
        pins.pin(SmartEntry.homeID, defaultPersistent: false)
        let withFolderApplied = pins.apply(to: [mainFolder, folderHome])
        #expect(withFolderApplied.first(where: { $0.id == SmartEntry.homeID })?.isPersistent == true)
    }

    @Test func renameAndRemovePreserveOrderAndCleanState() {
        var pins = SidebarPins()
        pins.pin(fileA.id, defaultPersistent: false)
        pins.pin(fileB.id, defaultPersistent: false)
        pins.unpin(reference.id, defaultPersistent: true)

        let renamedA = "file:/workspace/app/Alpha.swift"
        let renamedRef = "folder:/workspace/lib2"
        pins.rename(entry: fileA.id, to: renamedA)
        pins.rename(entry: reference.id, to: renamedRef)
        #expect(pins.pinned == [renamedA, fileB.id])
        #expect(pins.unpinned == [renamedRef])

        // Renaming onto an already-pinned target deduplicates without crashing.
        pins.rename(entry: fileB.id, to: renamedA)
        #expect(pins.pinned == [renamedA])

        pins.remove(renamedA)
        pins.remove(renamedRef)
        #expect(pins.isEmpty)
    }

    @Test func pinnedAndUnpinnedEntriesRespectSwipeActionsAndSidebarClose() {
        var pins = SidebarPins()
        pins.pin(fileA.id, defaultPersistent: false)
        pins.unpin(changes.id, defaultPersistent: true)
        pins.unpin(reference.id, defaultPersistent: true)

        let applied = pins.apply(to: [mainFolder, reference, changes, fileA, fileB])
        let pinnedFile = applied.first { $0.id == fileA.id }!
        let unpinnedChanges = applied.first { $0.id == changes.id }!
        let unpinnedRef = applied.first { $0.id == reference.id }!

        // Pinned file acts persistent (Hide when clean, Save/Discard when dirty).
        #expect(SidebarSwipeActions.for(pinnedFile, isUnsaved: false) == .confirm("Hide"))
        #expect(SidebarSwipeActions.for(pinnedFile, isUnsaved: true) == .saveOrDiscard)
        // Unpinned Changes acts dynamic (closes immediately), while unpinned reference still asks Remove.
        #expect(SidebarSwipeActions.for(unpinnedChanges, isUnsaved: false) == nil)
        #expect(SidebarSwipeActions.for(unpinnedRef, isUnsaved: false) == .confirm("Remove"))

        // Closing a pinned file hides it (keeping recents intact) and ⌘Z restores it.
        var area = MainAreaState()
        var recents = RecentFiles()
        recents.record(fileA)
        var close = SidebarClose()
        close.close(pinnedFile, area: &area, recents: &recents)
        #expect(close.hidden == [fileA.id])
        #expect(recents.entries.map(\.id) == [fileA.id])

        let hiddenList = SidebarList(entries: applied, close: close)
        #expect(!hiddenList.visiblePersistent.contains { $0.id == fileA.id })
        close.undo(area: &area, recents: &recents)
        let restoredList = SidebarList(entries: applied, close: close)
        #expect(restoredList.visiblePersistent.contains { $0.id == fileA.id })
    }

    @Test func mainAreaStoreRoundTripsAndPrunesPins() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "pre-pins-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let file1 = dir.appending(path: "one.swift")
        let file2 = dir.appending(path: "two.swift")
        try Data().write(to: file1)
        try Data().write(to: file2)

        let id1 = SmartEntry.file(file1, relativeTo: dir).id
        let id2 = SmartEntry.file(file2, relativeTo: dir).id
        let missingFile = "file:/tmp/pre-missing-\(UUID().uuidString).swift"
        let missingFolder = "folder:/tmp/pre-missing-\(UUID().uuidString)"

        // Saves even when layout and recentFiles are empty; preserves pinned order.
        let stored = MainAreaStore.File(
            state: MainAreaState(),
            recentFiles: [],
            pinned: [id2, missingFile, id1],
            unpinned: [SmartEntry.changes(count: 0).id, missingFolder]
        )
        try MainAreaStore.save(stored, main: dir)

        let loaded = try #require(MainAreaStore.load(main: dir))
        #expect(loaded.pinned == [id2, id1])
        #expect(loaded.unpinned == [SmartEntry.changes(count: 0).id])
    }

    @Test func separatorTracksBoundaryRowMovingAcrossSections() {
        var sep = SidebarSeparatorPosition()
        sep.setEdges(upperID: changes.id, lowerID: fileA.id)
        sep.reportUpper(100, for: changes.id)
        sep.reportLower(120, for: fileA.id)
        #expect(sep.y == 110)

        // Pinning fileA promotes fileA to upper edge and fileB to lower edge.
        sep.setEdges(upperID: fileA.id, lowerID: fileB.id)
        // Departing clearLower(for: fileA) from Section 2 must be ignored.
        let cleared = sep.clearLower(for: fileA.id)
        let reportedUpper = sep.reportUpper(132, for: fileA.id)
        let reportedLower = sep.reportLower(152, for: fileB.id)
        #expect(!cleared)
        #expect(reportedUpper)
        #expect(reportedLower)
        #expect(sep.y == 142)
    }
}
