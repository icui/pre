import Testing
@testable import EditorCore

@Suite struct CardPresentationTests {
    private let file = SmartEntry(id: "file:/a", kind: .file, title: "a")
    private let other = SmartEntry(id: "file:/b", kind: .file, title: "b")

    @Test func staleCompletionAfterReopenDoesNothing() throws {
        var area = MainAreaState(), cards = CardPresentation()
        area.openPopup(file)
        _ = cards.reconcile(with: area)
        let first = try #require(cards.topPopup)
        area.closePopup()
        let closed = cards.reconcile(with: area)
        #expect(closed.left == [first])
        let closing = cards.beginMove(of: file.id, leaving: first)
        #expect(cards.leaving == [first])

        area.open(file)
        let change = cards.reconcile(with: area)
        #expect(change.arrived.map(\.entry) == [file.id])
        #expect(cards.leaving.isEmpty)
        let finished = cards.finishMove(closing)
        #expect(!finished)
        #expect(cards.cards.map(\.entry) == [file.id])
    }

    @Test func replacedMoveOnlyFinishesOnce() {
        var cards = CardPresentation()
        let first = cards.beginMove(of: file.id), second = cards.beginMove(of: file.id)
        let results = [cards.finishMove(first), cards.finishMove(second), cards.finishMove(second)]
        #expect(results == [false, true, false])
    }

    @Test func reopenedOrFloatedCardIsADifferentTarget() throws {
        var area = MainAreaState(), cards = CardPresentation()
        area.open(file)
        _ = cards.reconcile(with: area)
        let pane = try #require(cards.uncovered.first)
        area.openPopup(file)
        let floated = cards.reconcile(with: area)
        #expect(floated.moved.map(\.entry) == [file.id])
        #expect(cards.card(pane.id) == nil)
        let popup = try #require(cards.topPopup)
        area.closePopup()
        _ = cards.reconcile(with: area)
        area.openPopup(file)
        _ = cards.reconcile(with: area)
        #expect(cards.card(popup.id) == nil)
    }

    @Test func cancelledGestureLeavesCardsAlone() throws {
        var area = MainAreaState(), cards = CardPresentation()
        let pane = area.open(file)
        _ = cards.reconcile(with: area)
        let before = cards
        area.setSplitFraction(0.4, for: .init(first: 1, second: 2))
        area.focus(pane)
        let change = cards.reconcile(with: area)
        #expect(change.isEmpty)
        #expect(cards == before)
    }

    @Test func workspaceSwitchWhileSettling() throws {
        var area = MainAreaState(), cards = CardPresentation()
        area.open(file)
        _ = cards.reconcile(with: area)
        let card = try #require(cards.cards.first)
        area.close(try #require(area.layout.focusedPane))
        _ = cards.reconcile(with: area)
        let closing = cards.beginMove(of: file.id, leaving: card)

        var next = MainAreaState()
        next.open(other)
        cards.cancelMoves()
        _ = cards.reconcile(with: next)
        #expect(cards.cards.map(\.entry) == [other.id])
        #expect(cards.leaving.isEmpty)
        let finished = cards.finishMove(closing)
        #expect(!finished)
    }

    @Test func stackAndRename() throws {
        var area = MainAreaState(), cards = CardPresentation()
        area.open(file)
        area.openPopup(other)
        _ = cards.reconcile(with: area)
        #expect(cards.uncovered.map(\.entry) == [other.id])
        let popup = try #require(cards.topPopup)
        cards.rename(other.id, to: "file:/c")
        area.rename(entry: other.id, to: "file:/c")
        let change = cards.reconcile(with: area)
        #expect(change.isEmpty)
        #expect(cards.topPopup?.id == popup.id)
    }
}
