import Foundation
import Testing
@testable import EditorCore

@Suite struct SwipeTrackerTests {
    @Test func popupOwnsItsTitleAndEveryPointOutsideItsFrame() {
        let popup = CGRect(x: 80, y: 80, width: 300, height: 200)
        let panes = [
            "left": CGRect(x: 60, y: 40, width: 300, height: 500),
            "right": CGRect(x: 370, y: 40, width: 300, height: 500),
        ]
        func target(_ x: CGFloat, _ y: CGFloat, showingPopup: Bool = true, row: String? = nil) -> CardSwipeTarget? {
            CardSwipeTarget.at(CGPoint(x: x, y: y), popup: showingPopup ? popup : nil,
                               panes: panes, row: row ?? (x < 60 ? "left" : nil), headerHeight: 44)
        }
        #expect(target(30, 150) == .popup)
        #expect(target(400, 250) == .popup)
        #expect(target(110, 90) == .popup)
        #expect(target(110, 124) == nil)
        #expect(target(110, 150) == nil)
        #expect(target(100, 60, showingPopup: false) == .paneTitle("left"))
        #expect(target(400, 60, showingPopup: false) == .paneTitle("right"))
        #expect(target(100, 84, showingPopup: false) == nil)
        #expect(target(100, 150, showingPopup: false) == nil)
        #expect(target(30, 150, showingPopup: false) == .sidebar("left", hasPane: true))
        #expect(target(30, 150, showingPopup: false, row: "sidebarOnly") == .sidebar("sidebarOnly", hasPane: false))
        #expect(CardSwipeTarget.at(CGPoint(x: 30, y: 400), popup: nil, panes: panes, row: nil, headerHeight: 44) == nil)
        // Starting on a Git status badge carries its peek mode for both open and closed rows.
        #expect(CardSwipeTarget.at(CGPoint(x: 55, y: 150), popup: nil, panes: panes, row: "left",
                                   headerHeight: 44, gitBadge: (entry: "left", mode: .unstaged))
                == .sidebar("left", hasPane: true, peekMode: .unstaged))
        #expect(CardSwipeTarget.at(CGPoint(x: 55, y: 200), popup: nil, panes: panes, row: nil,
                                   headerHeight: 44, gitBadge: (entry: "sidebarOnly", mode: .staged))
                == .sidebar("sidebarOnly", hasPane: false, peekMode: .staged))
        // An open popup still takes priority over sidebar Git badges.
        #expect(CardSwipeTarget.at(CGPoint(x: 55, y: 150), popup: popup, panes: panes, row: "left",
                                   headerHeight: 44, gitBadge: (entry: "left", mode: .unstaged)) == .popup)
    }

    @Test func mostlyVerticalMovementIsLeftToTheList() {
        var tracker = SwipeTracker()
        tracker.move(dx: 2, dy: 3)
        #expect(tracker.axis == .undecided)
        tracker.move(dx: 1, dy: 4)
        #expect(tracker.axis == .vertical)
        tracker.move(dx: 200, dy: 0)
        #expect(tracker.axis == .vertical)
        #expect(tracker.displayOffset == 0)
        #expect(tracker.end() == .cancel)
    }

    @Test func diagonalNeedsAClearHorizontalBias() {
        var tracker = SwipeTracker()
        tracker.move(dx: 5, dy: 4)
        #expect(tracker.axis == .vertical)
    }

    @Test func rightSwipePastThresholdOpensPopup() {
        var tracker = SwipeTracker()
        for _ in 0..<10 { tracker.move(dx: 8, dy: 0.5) }
        #expect(tracker.axis == .horizontal)
        #expect(tracker.commitProgress == 1)
        #expect(tracker.end() == .openPopup)
    }

    @Test func shortSwipeSpringsBack() {
        var tracker = SwipeTracker()
        for _ in 0..<10 { tracker.move(dx: 3, dy: 0) }
        for _ in 0..<4 { tracker.move(dx: 0, dy: 0) }
        #expect(tracker.end() == .cancel)
        #expect(tracker.displayOffset == 30)
    }

    @Test func reversingMidwayCancels() {
        var tracker = SwipeTracker()
        tracker.move(dx: 80, dy: 0)
        tracker.move(dx: -60, dy: 0)
        #expect(tracker.end() == .cancel)
    }

    @Test func leftSwipePastThresholdCloses() {
        var tracker = SwipeTracker()
        for _ in 0..<10 { tracker.move(dx: -7, dy: 0) }
        #expect(tracker.end() == .close)
        #expect(tracker.displayOffset == -70)
    }

    @Test func leftRevealOffsetTracksToRevealWidthThenResists() {
        var tracker = SwipeTracker()
        let width = 122.0
        tracker.move(dx: -50, dy: 0)
        #expect(tracker.leftRevealOffset(revealWidth: width) == -50)
        tracker.move(dx: -72, dy: 0)
        #expect(tracker.leftRevealOffset(revealWidth: width) == -122)
        tracker.move(dx: -100, dy: 0)
        #expect(tracker.leftRevealOffset(revealWidth: width) == -(122 + 100 * 0.3))
        var right = SwipeTracker()
        right.move(dx: 40, dy: 0)
        #expect(right.leftRevealOffset(revealWidth: width) == 0)
    }

    @Test func revealedActionOffsetSlidesBackRightAndDismissesOnRightSwipe() {
        let width = 122.0
        var dismiss = SwipeTracker()
        for _ in 0..<6 { dismiss.move(dx: 8, dy: 0) }
        #expect(dismiss.revealedActionOffset(revealWidth: width) == -(width - 48))
        #expect(dismiss.shouldDismissRevealedActions(revealWidth: width))

        var clampZero = SwipeTracker()
        clampZero.move(dx: 200, dy: 0)
        #expect(clampZero.revealedActionOffset(revealWidth: width) == 0)

        var pullFurtherLeft = SwipeTracker()
        pullFurtherLeft.move(dx: -50, dy: 0)
        #expect(pullFurtherLeft.revealedActionOffset(revealWidth: width) == -(width + 50 * 0.3))
        #expect(!pullFurtherLeft.shouldDismissRevealedActions(revealWidth: width))

        var retreatLeft = SwipeTracker()
        retreatLeft.move(dx: 40, dy: 0)
        for _ in 0..<3 { retreatLeft.move(dx: -5, dy: 0) }
        #expect(!retreatLeft.shouldDismissRevealedActions(revealWidth: width))
    }

    @Test func cardSwipeTargetRoutesRevealedCloseOnRowOrBlankSidebar() {
        let panes = ["a": CGRect(x: 200, y: 40, width: 400, height: 500)]
        #expect(CardSwipeTarget.at(CGPoint(x: 80, y: 100), popup: nil, panes: panes,
                                   row: "dirty", headerHeight: 44, inSidebar: true,
                                   revealedClose: "dirty") == .revealedClose("dirty"))
        #expect(CardSwipeTarget.at(CGPoint(x: 80, y: 300), popup: nil, panes: panes,
                                   row: nil, headerHeight: 44, inSidebar: true,
                                   revealedClose: "dirty") == .revealedClose("dirty"))
        #expect(CardSwipeTarget.at(CGPoint(x: 80, y: 60), popup: nil, panes: panes,
                                   row: "other", headerHeight: 44, inSidebar: true,
                                   revealedClose: "dirty") == .sidebar("other", hasPane: false))
    }

    @Test func offsetResistsPastLimit() {
        var tracker = SwipeTracker()
        tracker.move(dx: 196, dy: 0)
        #expect(tracker.displayOffset == 96 + 100 * 0.3)
    }

    @Test func transformFollowsTravelThenStops() {
        var tracker = SwipeTracker()
        tracker.move(dx: 100, dy: 0)
        #expect(tracker.transformFraction == 0.5)
        tracker.move(dx: 100, dy: 0)
        #expect(tracker.transformFraction == 1)
        tracker.move(dx: 10_000, dy: 0)
        #expect(tracker.transformFraction == 1)
    }

    @Test func leftSwipeDoesNotTransform() {
        var tracker = SwipeTracker()
        tracker.move(dx: -100, dy: 0)
        #expect(tracker.transformFraction == 0)
    }

    @Test func pullingBackPastCommitCancels() {
        var tracker = SwipeTracker()
        for _ in 0..<12 { tracker.move(dx: 10, dy: 0) }
        #expect(tracker.isPastCommit)
        for _ in 0..<3 { tracker.move(dx: -5, dy: 0) }
        #expect(tracker.isPastCommit)
        #expect(tracker.end() == .cancel)
    }

    @Test func quickFlickCommitsEarly() {
        var tracker = SwipeTracker()
        tracker.move(dx: 15, dy: 0)
        tracker.move(dx: 20, dy: 0)
        #expect(!tracker.isPastCommit)
        #expect(tracker.end() == .openPopup)
    }

    @Test func releaseSpeedFollowsTimestampsAndExpiresAfterAPause() {
        var tracker = SwipeTracker()
        for step in 0..<10 { tracker.move(dx: 10, dy: 0, time: Double(step) / 100) }
        #expect(abs(tracker.releaseSpeed(at: 0.095) - 1000) < 1)
        #expect(abs(tracker.transformRate(speed: 1000) - 5) < 0.01)
        #expect(tracker.releaseSpeed(at: 0.2) == 0)
    }

    @Test func closingRunsTheTransformBackwards() {
        var tracker = SwipeTracker()
        tracker.move(dx: 10, dy: 0)
        #expect(tracker.closingFraction == 1)
        tracker.move(dx: -110, dy: 0)
        #expect(tracker.closingFraction == 0.5)
        #expect(tracker.isPastCloseCommit)
        tracker.move(dx: -500, dy: 0)
        #expect(tracker.closingFraction == 0)
    }

    @Test func closingRateFollowsLeftwardSpeed() {
        var tracker = SwipeTracker()
        tracker.move(dx: -50, dy: 0)
        #expect(tracker.closingRate(speed: -400) == -2)
        tracker.move(dx: -300, dy: 0)
        #expect(tracker.closingRate(speed: -400) == 0)
    }
}
