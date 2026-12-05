import Foundation
import Testing
@testable import EditorCore

@Suite struct MainAreaLayoutTests {
    @Test func historyJumpsAndBranchesWithinOnePane() {
        var layout = MainAreaLayout()
        let pane = layout.open("a")
        layout.open("b")
        layout.open("c")
        let other = layout.open("d", at: .split(pane, .right))
        #expect(layout.destinations(in: other, forward: false).isEmpty)
        #expect(layout.navigate(in: pane, offset: -2) == "a")
        #expect(layout.destinations(in: pane, forward: true) == ["b", "c"])
        #expect(layout.navigate(in: pane, offset: 1) == "b")
        layout.open("e")
        #expect(layout.destinations(in: pane, forward: true).isEmpty)
        #expect(layout.destinations(in: pane, forward: false) == ["b", "a"])
        #expect(layout.entry(in: other) == "d")
    }

    @Test func closingNestedFocusedPaneFocusesItsSibling() {
        var layout = MainAreaLayout()
        let first = layout.open("editor")
        let second = layout.open("changes", at: .split(first, .right))
        let third = layout.open("terminal", at: .split(second, .bottom))
        layout.close(third)
        #expect(layout.focusedPane == second)
    }

    @Test func openOnSideSplitsOnceAndReusesExistingSidePane() {
        var layout = MainAreaLayout()
        let editor = layout.open("file:/p/A.swift")
        let chat = layout.openOnSide("chat:1", edge: .right)
        #expect(chat != editor)
        #expect(layout.entry(in: editor) == "file:/p/A.swift")
        layout.focus(editor)
        // Reuses the right pane instead of creating a third column.
        let second = layout.openOnSide("chat:2", edge: .right)
        #expect(second == chat)
        #expect(layout.leaves.count == 2)
    }

    @Test func openOnSidePrefersFocusedPaneInsideSideSubtree() {
        var layout = MainAreaLayout()
        let left = layout.open("a")
        let rightTop = layout.open("b", at: .split(left, .right))
        let rightBottom = layout.open("c", at: .split(rightTop, .bottom))
        layout.focus(rightTop)
        let replaced = layout.openOnSide("d", edge: .right)
        #expect(replaced == rightTop)
        #expect(layout.entry(in: rightBottom) == "c")
    }

    @Test func openOnSideInTwoByTwoGridPrefersFocusedRow() {
        var layout = MainAreaLayout()
        let topLeft = layout.open("tl")
        let bottomLeft = layout.open("bl", at: .split(topLeft, .bottom))
        let topRight = layout.open("tr", at: .split(topLeft, .right))
        let bottomRight = layout.open("br", at: .split(bottomLeft, .right))
        layout.focus(bottomRight)
        let replaced = layout.openOnSide("chat:1", edge: .right)
        #expect(replaced == bottomRight)
        #expect(layout.entry(in: topRight) == "tr")
        #expect(layout.entry(in: bottomRight) == "chat:1")
    }

    @Test func emptyLayoutGetsOnePane() {
        var layout = MainAreaLayout()
        let id = layout.openOnSide("a", edge: .right)
        #expect(layout.leaves.count == 1)
        #expect(layout.focusedPane == id)
        #expect(layout.leadingPane == id)
    }

    @Test func openWithoutLocationReplacesFocusedPane() {
        var layout = MainAreaLayout()
        let first = layout.open("a")
        let second = layout.open("b", at: .split(first, .right))
        #expect(layout.focusedPane == second)
        layout.open("f")
        #expect(layout.entry(in: first) == "a")
        #expect(layout.entry(in: second) == "f")
        #expect(layout.focusedPane == second)
    }

    @Test func replaceKeepsPaneCount() {
        var layout = MainAreaLayout()
        let id = layout.open("a")
        layout.open("b", at: .replace(id))
        #expect(layout.leaves.map(\.entry) == ["b"])
    }

    @Test(arguments: [
        (MainAreaLayout.Edge.left, MainAreaLayout.Axis.horizontal, true),
        (.right, .horizontal, false),
        (.top, .vertical, true),
        (.bottom, .vertical, false),
    ])
    func splitOnEachEdge(edge: MainAreaLayout.Edge, axis: MainAreaLayout.Axis, newFirst: Bool) {
        var layout = MainAreaLayout()
        let id = layout.open("a")
        layout.open("b", at: .split(id, edge))
        #expect(layout.root != nil)
        guard case let .split(gotAxis, _, _)? = layout.root else { Issue.record("not split"); return }
        #expect(gotAxis == axis)
        #expect(layout.leaves.map(\.entry) == (newFirst ? ["b", "a"] : ["a", "b"]))
        #expect(layout.focusedEntry == "b")
    }

    @Test func closeCollapsesSplit() {
        var layout = MainAreaLayout()
        let a = layout.open("a")
        let b = layout.open("b", at: .split(a, .right))
        let c = layout.open("c", at: .split(b, .bottom))
        layout.close(c)
        #expect(layout.leaves.map(\.entry) == ["a", "b"])
        layout.close(b)
        #expect(layout.root == .leaf(a, entry: "a"))
        #expect(layout.focusedPane == a)
        layout.close(a)
        #expect(layout.isEmpty)
        #expect(layout.focusedPane == nil)
    }

    @Test func reopeningFocusesExistingPane() {
        var layout = MainAreaLayout()
        let a = layout.open("a")
        let b = layout.open("b", at: .split(a, .right))
        #expect(layout.focusedPane == b)
        let again = layout.open("a", at: .split(b, .bottom))
        #expect(again == a)
        #expect(layout.focusedPane == a)
        #expect(layout.leaves.count == 2)
    }

    @Test func codableRoundTrip() throws {
        var layout = MainAreaLayout()
        let a = layout.open("a")
        layout.open("b", at: .split(a, .top))
        let data = try JSONEncoder().encode(layout)
        #expect(try JSONDecoder().decode(MainAreaLayout.self, from: data) == layout)
    }

    @Test func recentFilesOrderAndDedup() {
        var recent = RecentFiles(limit: 3)
        let a = SmartEntry.file(URL(filePath: "/x/a.swift"), relativeTo: nil)
        let b = SmartEntry.file(URL(filePath: "/x/b.swift"), relativeTo: nil)
        recent.record(a); recent.record(b); recent.record(a)
        #expect(recent.entries.map(\.title) == ["a.swift", "b.swift"])
        recent.record(SmartEntry.file(URL(filePath: "/x/c"), relativeTo: nil))
        recent.record(SmartEntry.file(URL(filePath: "/x/d"), relativeTo: nil))
        #expect(recent.entries.map(\.title) == ["d", "c", "a.swift"])
        recent.remove(a.id)
        #expect(recent.entries.count == 2)
    }

    @Test func recentFilesPreservesOpenAndPinnedEntriesPastLimit() {
        var recent = RecentFiles(limit: 3)
        let leftSplit = SmartEntry.file(URL(filePath: "/x/left.swift"), relativeTo: nil)
        let pinned = SmartEntry.file(URL(filePath: "/x/pinned.swift"), relativeTo: nil)
        let protected: Set<SmartEntry.ID> = [leftSplit.id, pinned.id]
        recent.record(leftSplit, preserving: protected)
        recent.record(pinned, preserving: protected)
        for i in 1...5 {
            recent.record(SmartEntry.file(URL(filePath: "/x/r\(i).swift"), relativeTo: nil), preserving: protected)
        }
        // Protected entries survive past the 3-item cap, while closed/unpinned entries stay capped at 3.
        #expect(recent.entries.map(\.title) == ["r5.swift", "r4.swift", "r3.swift", "pinned.swift", "left.swift"])
    }

    @Test func fileEntry() {
        let e = SmartEntry.file(URL(filePath: "/p/Alpha/Sources/Parser/Lexer.swift"), relativeTo: URL(filePath: "/p/Alpha"))
        #expect(e.id == "file:/p/Alpha/Sources/Parser/Lexer.swift")
        #expect(e.kind == .file)
        #expect(e.title == "Lexer.swift")
        #expect(e.detail == "Sources/Parser")
        #expect(!e.isPersistent)
        #expect(e.url != nil)
        let top = SmartEntry.file(URL(filePath: "/p/Alpha/a.txt"), relativeTo: URL(filePath: "/p/Alpha"))
        #expect(top.detail == nil)
    }

    @Test func fixedLayoutReplacesLRUAndLeavesBlankSlotsOnClose() {
        var area = MainAreaState()
        area.fixedLayout = true

        let a = SmartEntry(id: "a", kind: .file, title: "A")
        let b = SmartEntry(id: "b", kind: .file, title: "B")
        let c = SmartEntry(id: "c", kind: .chat, title: "C")
        let d = SmartEntry(id: "d", kind: .terminal, title: "D")

        let p1 = area.open(a)
        let p2 = area.open(b, at: .split(p1, .right))
        // Focus p1 so p2 becomes least recently used.
        area.focus(p1)
        // Non-popup placements (even rightPane/bottomPane) use fixed layout and replace LRU (p2).
        area.open(c, placement: .rightPane)
        #expect(area.layout.slots.count == 2)
        #expect(area.layout.entry(in: p1) == "a")
        #expect(area.layout.entry(in: p2) == "c")
        #expect(area.layout.destinations(in: p2, forward: false) == ["b"])

        // Closing an occupied pane leaves a blank slot in place.
        area.close(p1)
        #expect(area.layout.slots.count == 2)
        #expect(area.layout.isBlank(p1))
        #expect(area.layout.entry(in: p2) == "c")

        // Next non-popup open fills the blank slot rather than evicting p2.
        area.open(d, placement: .bottomPane)
        #expect(area.layout.slots.count == 2)
        #expect(area.layout.entry(in: p1) == "d")
        #expect(area.layout.entry(in: p2) == "c")

        // Closing a second time on a blank slot removes the slot.
        area.close(p1)
        #expect(area.layout.isBlank(p1))
        area.close(p1)
        #expect(area.layout.slots.count == 1)
        #expect(area.layout.entry(in: p2) == "c")
    }

    @Test func fixedLayoutKeepsPopupsAndExplicitBlankSplits() {
        var area = MainAreaState()
        area.fixedLayout = true

        let a = SmartEntry(id: "a", kind: .file, title: "A")
        let settings = SmartEntry(id: "settings", kind: .settings, title: "Settings")
        let p1 = area.open(a)

        // Popups still float in Fixed Layout mode.
        area.open(settings, placement: .popup)
        #expect(area.popup?.entry == "settings")
        #expect(area.layout.slots.count == 1)
        area.closePopup()

        // Explicit blank split adds a blank slot and focuses it.
        let blank = area.splitBlank(from: p1, edge: .right)
        #expect(area.layout.slots.count == 2)
        #expect(area.layout.isBlank(blank))
        #expect(area.layout.focusedPane == blank)

        // Turning Fixed Layout off collapses remaining blank slots.
        area.fixedLayout = false
        area.collapseBlankSlots()
        #expect(area.layout.slots.count == 1)
        #expect(area.layout.entry(in: p1) == "a")
    }
}
