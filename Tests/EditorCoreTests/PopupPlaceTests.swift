import Foundation
import Testing
@testable import EditorCore

/// One place at a time: an entry shows in a pane or the popup, never both.
@Suite struct PopupPlaceTests {
    private func file(_ name: String) -> SmartEntry { SmartEntry(id: name, kind: .file, title: name) }

    @Test func openingThePopupTakesTheEntryOutOfItsPane() {
        var state = MainAreaState()
        let a = state.open(file("a"))
        state.open(file("b"), at: .split(a, .right))
        state.openPopup(file("b"))
        #expect(state.popup?.entry == "b")
        #expect(state.layout.root == .leaf(a, entry: "a"))
        #expect(state.layout.focusedPane == a)
        #expect(state.activeEntry == "b")
    }

    @Test func closingThePopupLeavesTheEntryOut() {
        var state = MainAreaState()
        let a = state.open(file("a"))
        let b = state.open(file("b"), at: .split(a, .right))
        state.openPopup(file("b"))
        state.closePopup()
        #expect(state.popup == nil)
        #expect(state.layout.root == .leaf(a, entry: "a"))
        #expect(state.activeEntry == "a")
        // Reopening replaces the focused pane instead of re-splitting.
        state.open(file("b"))
        #expect(state.layout.leaves.map(\.entry) == ["b"])
        _ = b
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

    @Test func expandingAnEntryNotInAPaneUsesItsPlacement() {
        var state = MainAreaState()
        let a = state.open(file("a"))
        state.openPopup(SmartEntry(id: "chat", kind: .chat, title: "Chat"))
        let pane = state.expandPopup(placement: .rightPane)
        #expect(state.layout.leaves.map(\.entry) == ["a", "chat"])
        #expect(pane != a)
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

    @Test func solePaneEmptiesAndComesBack() {
        var state = MainAreaState()
        let a = state.open(file("a"))
        state.openPopup(file("a"))
        #expect(state.layout.isEmpty)
        #expect(state.expandPopup() == a)
        #expect(state.layout.root == .leaf(a, entry: "a"))
    }

    @Test func aLayoutChangedMeanwhileOpensInFocusedPane() {
        var state = MainAreaState()
        let a = state.open(file("a"))
        state.open(file("b"), at: .split(a, .right))
        state.openPopup(file("b"))
        let c = state.open(file("c"), at: .split(a, .bottom))
        let pane = state.expandPopup()
        #expect(pane == c)
        #expect(state.layout.leaves.map(\.entry) == ["a", "b"])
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
        #expect(state.layout.leaves.map(\.entry) == ["b"])
        #expect(state.layout.focusedEntry == "b")

        let b = state.layout.pane(containing: "b")!
        state.openPopup(file("a"))
        state.open(file("a"), at: .split(b, .bottom))
        #expect(state.popup == nil)
        #expect(state.layout.leaves.map(\.entry) == ["b", "a"])
    }

    @Test func aSecondPopupClosesTheFirst() {
        var state = MainAreaState()
        let a = state.open(file("a"))
        state.open(file("b"), at: .split(a, .right))
        state.openPopup(file("b"))
        state.openPopup(file("a"))
        #expect(state.popup?.entry == "a")
        #expect(state.layout.isEmpty)
        // Expanding goes back to the layout it left, which had only b's sibling gone.
        state.expandPopup()
        #expect(state.layout.leaves.map(\.entry) == ["a"])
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
