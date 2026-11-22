import Testing
@testable import EditorCore

@Suite struct SidebarListTests {
    @Test func persistentEntriesComeFirstInStableOrder() {
        let shuffled = SidebarFixture.midTask.entries.reversed()
        let list = SidebarList(entries: Array(shuffled))
        let rows = list.visibleEntries
        let firstRecent = rows.firstIndex { !$0.isPersistent }!
        #expect(rows[..<firstRecent].allSatisfy { $0.isPersistent })
        #expect(rows[firstRecent...].allSatisfy { !$0.isPersistent })
    }

    @Test func hidingPersistentKeepsItsSlot() {
        var list = SidebarList(entries: SidebarFixture.midTask.entries)
        let before = list.visiblePersistent.map(\.id)
        list.hide(SmartEntry.changes(count: 0).id)
        #expect(!list.visibleEntries.contains { $0.id == SmartEntry.changes(count: 0).id })
        #expect(list.entry(id: SmartEntry.changes(count: 0).id) != nil)
        list.unhide(SmartEntry.changes(count: 0).id)
        #expect(list.visiblePersistent.map(\.id) == before)
    }

    @Test func hidingRecentDismissesIt() {
        var list = SidebarList(entries: SidebarFixture.midTask.entries)
        list.hide("file.Lexer.swift")
        #expect(list.entry(id: "file.Lexer.swift") == nil)
    }

    @Test func setRecentNeverMovesPersistentRows() {
        var list = SidebarList(entries: SidebarFixture.midTask.entries)
        let persistent = list.persistent
        list.setRecent([SmartEntry.home(pinned: true), SmartEntry(id: "x", kind: .file, title: "x")])
        #expect(list.persistent == persistent)
        #expect(list.recent.map(\.id) == ["x"])
    }

    @Test func overflowFixtureHasUniqueIDs() {
        let ids = SidebarFixture.overflow.entries.map(\.id)
        #expect(Set(ids).count == ids.count)
        #expect(ids.count > 40)
    }
}
