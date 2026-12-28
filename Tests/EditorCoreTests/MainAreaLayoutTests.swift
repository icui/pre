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
        layout.open("e", at: .replace(pane))
        #expect(layout.destinations(in: pane, forward: true).isEmpty)
        #expect(layout.destinations(in: pane, forward: false) == ["b", "a"])
        #expect(layout.entry(in: other) == "d")
    }

    @Test func removingNestedFocusedSlotFocusesItsSibling() {
        var layout = MainAreaLayout()
        let first = layout.open("editor")
        let second = layout.open("changes", at: .split(first, .right))
        let third = layout.open("terminal", at: .split(second, .bottom))
        layout.removeSlot(third)
        #expect(layout.focusedPane == second)
    }

    @Test func emptyLayoutGetsOnePane() {
        var layout = MainAreaLayout()
        let id = layout.open("a")
        #expect(layout.leaves.count == 1)
        #expect(layout.focusedPane == id)
        #expect(layout.leadingPane == id)
    }

    @Test func openWithoutLocationReplacesLeastRecentlyUsedPane() {
        var layout = MainAreaLayout()
        let first = layout.open("a")
        let second = layout.open("b", at: .split(first, .right))
        #expect(layout.focusedPane == second)
        layout.open("f")
        #expect(layout.entry(in: first) == "f")
        #expect(layout.entry(in: second) == "b")
        #expect(layout.focusedPane == first)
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

    @Test func closeEmptiesThenRemovesSlot() {
        var layout = MainAreaLayout()
        let a = layout.open("a")
        let b = layout.open("b", at: .split(a, .right))
        let c = layout.open("c", at: .split(b, .bottom))
        layout.close(c)
        #expect(layout.isBlank(c))
        #expect(layout.slots.count == 3)
        layout.close(c)
        #expect(layout.slots.count == 2)
        #expect(layout.leaves.map(\.entry) == ["a", "b"])
        layout.removeSlot(b)
        #expect(layout.root == .leaf(a, entry: "a"))
        #expect(layout.focusedPane == a)
        layout.close(a)
        #expect(layout.isBlank(a))
        #expect(layout.slots.count == 1)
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

        let a = SmartEntry(id: "a", kind: .file, title: "A")
        let b = SmartEntry(id: "b", kind: .file, title: "B")
        let c = SmartEntry(id: "c", kind: .chat, title: "C")
        let d = SmartEntry(id: "d", kind: .terminal, title: "D")

        let p1 = area.open(a)
        let p2 = area.open(b, at: .split(p1, .right))
        // Focus p1 so p2 becomes least recently used.
        area.focus(p1)
        area.open(c)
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
        area.open(d)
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

        let a = SmartEntry(id: "a", kind: .file, title: "A")
        let settings = SmartEntry(id: "settings", kind: .settings, title: "Settings")
        let p1 = area.open(a)

        // Popups still float.
        area.openPopup(settings)
        #expect(area.popup?.entry == "settings")
        #expect(area.layout.slots.count == 1)
        area.closePopup()

        // Explicit blank split adds a blank slot and focuses it.
        let blank = area.splitBlank(from: p1, edge: .right)
        #expect(area.layout.slots.count == 2)
        #expect(area.layout.isBlank(blank))
        #expect(area.layout.focusedPane == blank)

        // Collapsing a blank slot explicitly removes it.
        area.close(blank, collapseSlot: true)
        #expect(area.layout.slots.count == 1)
        #expect(area.layout.entry(in: p1) == "a")
    }

    @Test func provisionalPaneIsReplacedFirstUntilCommitted() {
        var layout = MainAreaLayout()
        let first = layout.open("a", provisional: true)
        // Single-pane layout never marks a pane provisional.
        #expect(!layout.isProvisional(first))

        let second = layout.open("b", at: .split(first, .right))
        #expect(!layout.isProvisional(second))

        // Opening provisionally replaces the LRU pane (first) and marks it provisional.
        let opened1 = layout.open("c", provisional: true)
        #expect(opened1 == first)
        #expect(layout.focusedPane == first)
        #expect(layout.isProvisional(first))
        #expect(layout.entry(in: second) == "b")

        // Next provisional open reuses the provisional pane instead of clobbering `second`.
        let opened2 = layout.open("d", provisional: true)
        #expect(opened2 == first)
        #expect(layout.entry(in: first) == "d")
        #expect(layout.entry(in: second) == "b")
        #expect(layout.isProvisional(first))
        #expect(layout.destinations(in: first, forward: false) == ["c", "a"])

        // Interacting commits the provisional pane so the next open replaces `second` instead.
        layout.commitProvisional(first)
        #expect(!layout.isProvisional(first))

        let opened3 = layout.open("e", provisional: true)
        #expect(opened3 == second)
        #expect(layout.entry(in: first) == "d")
        #expect(layout.entry(in: second) == "e")
        #expect(layout.isProvisional(second))

        // Closing down to one occupied pane clears provisional state.
        layout.close(first)
        #expect(!layout.isProvisional(second))
    }

    @Test func focusingProvisionalPaneKeepsItProvisional() {
        var layout = MainAreaLayout()
        let first = layout.open("a")
        let second = layout.splitBlank(from: first, edge: .right)
        _ = layout.open("b", provisional: true)
        #expect(layout.isProvisional(second))

        layout.focus(first)
        #expect(layout.isProvisional(second))
        layout.focus(second)
        #expect(layout.isProvisional(second))
    }

    @Test func entryPlacementUsesBlankAndProvisionalSlotsBeforePopups() {
        let defaults = ResolvedSettings()
        let utilitiesInPanes = ResolvedSettings(global: SettingsLayer(
            kind: .global,
            values: [SettingKey.utilitiesOpenAsPopups.rawValue: .bool(false)]
        ))
        let file = SmartEntry(id: "file:/tmp/a.swift", kind: .file, title: "a.swift")
        let other = SmartEntry(id: "file:/tmp/b.swift", kind: .file, title: "b.swift")
        let third = SmartEntry(id: "file:/tmp/c.swift", kind: .file, title: "c.swift")
        let settings = SmartEntry.settings()

        var layout = MainAreaLayout()
        // Empty and single-pane layouts open non-utilities in a pane; utilities still popup when enabled.
        #expect(!EntryPlacement.opensAsPopup(file, in: layout, settings: defaults))
        #expect(EntryPlacement.opensAsPopup(settings, in: layout, settings: defaults))
        #expect(!EntryPlacement.opensAsPopup(settings, in: layout, settings: utilitiesInPanes))

        let p1 = layout.open(file.id)
        #expect(!EntryPlacement.opensAsPopup(other, in: layout, settings: defaults))
        #expect(EntryPlacement.linkPaneTarget(other, in: layout, sourcePane: p1, settings: defaults) == nil)

        // Multi-pane with a blank slot opens non-utilities and links in that blank slot.
        let p2 = layout.splitBlank(from: p1, edge: .right)
        #expect(!EntryPlacement.opensAsPopup(other, in: layout, settings: defaults))
        #expect(EntryPlacement.opensAsPopup(settings, in: layout, settings: defaults))
        #expect(EntryPlacement.linkPaneTarget(other, in: layout, sourcePane: p1, settings: defaults) == p2)

        // Filling the blank slot provisionally still accepts new entries and links from p1,
        // but a link from p2 itself does not replace p2.
        _ = layout.open(other.id, at: .replace(p2), provisional: true)
        #expect(layout.isProvisional(p2))
        #expect(!EntryPlacement.opensAsPopup(third, in: layout, settings: defaults))
        #expect(EntryPlacement.linkPaneTarget(third, in: layout, sourcePane: p1, settings: defaults) == p2)
        #expect(EntryPlacement.linkPaneTarget(third, in: layout, sourcePane: p2, settings: defaults) == nil)

        // Once every pane is permanent, new entries and links overflow to popups; existing panes still focus.
        layout.commitProvisional(p2)
        #expect(EntryPlacement.opensAsPopup(third, in: layout, settings: defaults))
        #expect(!EntryPlacement.opensAsPopup(file, in: layout, settings: defaults))
        #expect(EntryPlacement.linkPaneTarget(third, in: layout, sourcePane: p1, settings: defaults) == nil)

        // Minimizing a pane leaves a blank slot again, so the next open returns to that pane.
        layout.close(p2)
        #expect(!EntryPlacement.opensAsPopup(third, in: layout, settings: defaults))
        #expect(EntryPlacement.linkPaneTarget(third, in: layout, sourcePane: p1, settings: defaults) == p2)
    }

    @Test func provisionalStateIsTransientAcrossCodable() throws {
        var layout = MainAreaLayout()
        let first = layout.open("a")
        _ = layout.open("b", at: .split(first, .right))
        _ = layout.open("c", provisional: true)
        #expect(layout.isProvisional(first))

        let data = try JSONEncoder().encode(layout)
        let decoded = try JSONDecoder().decode(MainAreaLayout.self, from: data)
        #expect(!decoded.isProvisional(first))
        #expect(decoded.entry(in: first) == "c")
    }
}
