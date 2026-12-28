import Foundation
import Testing
@testable import EditorCore
@testable import PreAgents

/// One place at a time: an entry shows in a pane or the popup, never both.
@Suite struct PopupPlaceTests {
    private func file(_ name: String) -> SmartEntry { SmartEntry(id: name, kind: .file, title: name) }

    @Test func openingThePopupTakesTheEntryOutOfItsPane() {
        var state = MainAreaState()
        let a = state.open(file("a"))
        let b = state.open(file("b"), at: .split(a, .right))
        state.openPopup(file("b"))
        #expect(state.popup?.entry == "b")
        #expect(state.layout.entry(in: a) == "a")
        #expect(state.layout.isBlank(b))
        #expect(state.activeEntry == "b")
    }

    @Test func closingThePopupLeavesTheSlotBlank() {
        var state = MainAreaState()
        let a = state.open(file("a"))
        let b = state.open(file("b"), at: .split(a, .right))
        state.openPopup(file("b"))
        state.closePopup()
        #expect(state.popup == nil)
        #expect(state.layout.entry(in: a) == "a")
        #expect(state.layout.isBlank(b))
        // Reopening fills the blank slot instead of replacing a.
        state.open(file("b"))
        #expect(state.layout.leaves.map(\.entry) == ["a", "b"])
    }

    @Test func cancellingReturnsOnlyAnEntryThatCameFromAPane() {
        var state = MainAreaState()
        let a = state.open(file("a"))
        let b = state.open(file("b"), at: .split(a, .right))
        state.focus(a)
        let before = state.layout
        state.openPopup(file("b"))
        state.cancelPopup()
        #expect(state.layout == before)
        #expect(state.layout.pane(containing: "b") == b)
        state.openPopup(file("x"))
        state.cancelPopup()
        #expect(state.popup == nil)
        #expect(state.layout.pane(containing: "x") == nil)
    }

    @Test func expandingAnEntryNotInAPaneOpensItInFixedLayout() {
        var state = MainAreaState()
        let a = state.open(file("a"))
        state.openPopup(SmartEntry(id: "chat", kind: .chat, title: "Chat"))
        let pane = state.expandPopup()
        #expect(state.layout.leaves.map(\.entry) == ["chat"])
        #expect(pane == a)
        #expect(state.layout.focusedPane == pane)
    }

    @Test func expandingAnEntryNotInAPaneOpensItLikeAClick() {
        var state = MainAreaState()
        let a = state.open(SmartEntry(id: "home", kind: .home, title: "Home"))
        state.openPopup(file("x"))
        let pane = state.expandPopup()
        #expect(state.popup == nil)
        // A file's default replaces the leading pane.
        #expect(pane == a)
        #expect(state.layout.root == .leaf(a, entry: "x"))
    }

    @Test func expandingRestoresTheExactLayout() {
        var state = MainAreaState()
        let a = state.open(file("a"))
        let b = state.open(file("b"), at: .split(a, .right))
        state.open(file("c"), at: .split(b, .bottom))
        let before = state.layout.root
        state.focus(a)
        state.openPopup(file("b"))
        #expect(state.expandPopup() == b)
        #expect(state.layout.root == before)
        #expect(state.layout.focusedPane == b)
        #expect(state.popup == nil)
        #expect(state.activeEntry == "b")
    }

    @Test func expandingAProvisionalPaneMakesItPermanent() {
        var state = MainAreaState()
        let a = state.open(file("a"))
        let b = state.open(file("b"), at: .split(a, .right))
        state.open(file("c"), at: .replace(b), provisional: true)
        #expect(state.layout.isProvisional(b))
        state.openPopup(file("c"))
        #expect(state.expandPopup() == b)
        #expect(!state.layout.isProvisional(b))
    }

    @Test func solePaneEmptiesAndComesBack() {
        var state = MainAreaState()
        let a = state.open(file("a"))
        state.openPopup(file("a"))
        #expect(state.layout.isBlank(a))
        #expect(state.expandPopup() == a)
        #expect(state.layout.root == .leaf(a, entry: "a"))
    }

    @Test func aLayoutChangedMeanwhileFillsBlankSlot() {
        var state = MainAreaState()
        let a = state.open(file("a"))
        let b = state.open(file("b"), at: .split(a, .right))
        state.openPopup(file("b"))
        _ = state.open(file("c"), at: .split(a, .bottom))
        let pane = state.expandPopup()
        #expect(pane == b)
        #expect(state.layout.leaves.map(\.entry) == ["a", "c", "b"])
        #expect(state.layout.focusedEntry == "b")
    }

    @Test func peekPopupKeepsOpenPaneAndExpandingFocusesIt() {
        var state = MainAreaState()
        let a = state.open(file("a"))
        let b = state.open(file("b"), at: .split(a, .right))
        state.focus(a)
        let before = state.layout

        state.openPopup(file("b"), keepsPane: true)
        #expect(state.popup?.entry == "b")
        #expect(state.popup?.keepsPane == true)
        #expect(state.layout == before)

        // Dismissing or cancelling leaves the open split untouched.
        state.closePopup()
        #expect(state.popup == nil)
        #expect(state.layout == before)

        state.openPopup(file("b"), keepsPane: true)
        state.cancelPopup()
        #expect(state.popup == nil)
        #expect(state.layout == before)

        // Expanding focuses the existing open pane instead of adding a duplicate pane.
        state.openPopup(file("b"), keepsPane: true)
        let expanded = state.expandPopup()
        #expect(expanded == b)
        #expect(state.popup == nil)
        #expect(state.layout.leaves.map(\.entry) == ["a", "b"])
        #expect(state.layout.focusedPane == b)
    }

    @Test func anEntryNotInAPaneLeavesTheLayoutAlone() {
        var state = MainAreaState()
        let a = state.open(file("a"))
        state.openPopup(file("x"))
        #expect(state.layout.root == .leaf(a, entry: "a"))
        #expect(state.activeEntry == "x")
        state.closePopup()
        #expect(state.activeEntry == "a")
    }

    @Test func openingInAPaneEndsThePopup() {
        var state = MainAreaState()
        let a = state.open(file("a"))
        state.open(file("b"), at: .split(a, .right))
        state.openPopup(file("b"))
        state.open(file("b"))
        #expect(state.popup == nil)
        #expect(state.layout.leaves.map(\.entry) == ["a", "b"])
        #expect(state.layout.focusedEntry == "b")

        let b = state.layout.pane(containing: "b")!
        state.openPopup(file("a"))
        state.open(file("a"), at: .split(b, .bottom))
        #expect(state.popup == nil)
        #expect(state.layout.leaves.map(\.entry) == ["b", "a"])
    }

    @Test func aSecondPopupStacksAndExpandingDismissesTheRest() {
        var state = MainAreaState()
        let a = state.open(file("a"))
        state.open(file("b"), at: .split(a, .right))
        state.openPopup(file("b"))
        state.openPopup(file("a"))
        #expect(state.popups.map(\.entry) == ["b", "a"])
        #expect(state.popup?.entry == "a")
        #expect(state.layout.leaves.isEmpty)
        // Expanding the top popup opens it in the layout and dismisses the remaining stack.
        state.expandPopup()
        #expect(state.popups.isEmpty)
        #expect(state.layout.leaves.map(\.entry) == ["a"])
    }

    @Test func stackedPopupsPopOneAtATimeAndDeduplicateByPoppingBack() {
        var state = MainAreaState()
        state.openPopup(file("a"))
        state.openPopup(file("b"))
        state.openPopup(file("c"))
        #expect(state.popups.map(\.entry) == ["a", "b", "c"])
        #expect(state.activeEntry == "c")

        // Opening an entry already earlier in the stack pops back to it.
        state.openPopup(file("a"))
        #expect(state.popups.map(\.entry) == ["a"])
        #expect(state.activeEntry == "a")

        // Closing pops only the top popup.
        state.openPopup(file("b"))
        state.openPopup(file("c"))
        state.closePopup()
        #expect(state.popups.map(\.entry) == ["a", "b"])
        #expect(state.activeEntry == "b")

        // Jumping directly to an earlier popup pops everything above it.
        state.openPopup(file("c"))
        state.popPopups(to: "a")
        #expect(state.popups.map(\.entry) == ["a"])
    }

    @Test func closingAStackedPopupReturnsItsEntryToItsPane() {
        var state = MainAreaState()
        let a = state.open(file("a"))
        state.open(file("b"), at: .split(a, .right))
        let before = state.layout

        // One at a time.
        state.openPopup(file("find"))
        state.openPopup(file("a"))
        state.openPopup(file("b"))
        #expect(state.layout.leaves.isEmpty)
        state.closePopup()
        #expect(state.layout.leaves.map(\.entry) == ["b"])
        state.closePopup()
        #expect(state.popups.map(\.entry) == ["find"])
        #expect(state.layout == before)

        // Jumping back, and dismissing the whole stack.
        state.openPopup(file("a"))
        state.openPopup(file("b"))
        state.popPopups(to: "find")
        #expect(state.layout == before)
        state.openPopup(file("a"))
        state.closeAllPopups()
        #expect(state.layout == before)

        // Expanding the top one puts the others back too.
        state.openPopup(file("find"))
        state.openPopup(file("a"))
        state.openPopup(file("x"))
        state.openPopup(file("b"))
        state.expandPopup()
        #expect(state.popups.isEmpty)
        #expect(state.layout.root == before.root)
        #expect(state.layout.focusedEntry == "b")
    }

    @Test func aStackedPopupStaysOutIfTheLayoutChangedMeanwhile() {
        var state = MainAreaState()
        let a = state.open(file("a"))
        state.openPopup(file("find"))
        state.openPopup(file("a"))
        state.splitBlank(from: a, edge: .right)
        state.closePopup()
        #expect(state.layout.pane(containing: "a") == nil)
        #expect(state.popups.map(\.entry) == ["find"])
    }

    @Test func thePopupIsNotSaved() throws {
        var state = MainAreaState()
        let a = state.open(file("a"))
        state.open(file("b"), at: .split(a, .right))
        state.openPopup(file("b"))
        let decoded = try JSONDecoder().decode(MainAreaState.self, from: JSONEncoder().encode(state))
        #expect(decoded.popup == nil)
        #expect(decoded.layout == state.layout)
    }
}
