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
        #expect(layout.focusedView == second)
    }

    private func entry(_ name: String, _ kind: SmartEntry.Kind) -> SmartEntry {
        SmartEntry(id: name, kind: kind, title: name)
    }

    @Test func chatOpensBesideAFocusedFileAndReplacesOtherViews() {
        var layout = MainAreaLayout()
        let editor = layout.open("file:/p/A.swift")
        let chat = layout.openAtDefault(SmartEntry(id: "chat:1", kind: .chat, title: "c"))
        #expect(chat != editor)
        #expect(layout.entry(in: editor) == "file:/p/A.swift")
        layout.open("persistent.changes", at: .replace(chat))
        let second = layout.openAtDefault(SmartEntry(id: "chat:2", kind: .chat, title: "c"))
        #expect(second == chat)
    }

    @Test func emptyLayoutGetsOneView() {
        var layout = MainAreaLayout()
        let id = layout.openAtDefault(entry("a", .file))
        #expect(layout.leaves.count == 1)
        #expect(layout.focusedView == id)
        #expect(layout.leadingView == id)
    }

    @Test func fileReplacesLeadingViewWithOneView() {
        var layout = MainAreaLayout()
        layout.openAtDefault(entry("folder", .mainFolder))
        layout.openAtDefault(entry("f", .file))
        #expect(layout.leaves.map(\.entry) == ["f"])
    }

    @Test func fileGoesToLeadingAndFolderToFocusedWithTwoViews() {
        var layout = MainAreaLayout()
        let first = layout.open("a")
        let second = layout.open("b", at: .split(first, .right))
        #expect(layout.focusedView == second)
        layout.openAtDefault(entry("f", .file))
        #expect(layout.entry(in: first) == "f")
        #expect(layout.entry(in: second) == "b")
        #expect(layout.focusedView == first)
        layout.focus(second)
        layout.openAtDefault(entry("g", .folder))
        #expect(layout.entry(in: second) == "g")
        #expect(layout.entry(in: first) == "f")
    }

    @Test func replaceKeepsViewCount() {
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
        #expect(layout.focusedView == a)
        layout.close(a)
        #expect(layout.isEmpty)
        #expect(layout.focusedView == nil)
    }

    @Test func reopeningFocusesExistingView() {
        var layout = MainAreaLayout()
        let a = layout.open("a")
        let b = layout.open("b", at: .split(a, .right))
        #expect(layout.focusedView == b)
        let again = layout.open("a", at: .split(b, .bottom))
        #expect(again == a)
        #expect(layout.focusedView == a)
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
}
