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
        #expect(target(100, 84, showingPopup: false) == .paneBody("left"))
        #expect(target(100, 150, showingPopup: false) == .paneBody("left"))
        #expect(target(30, 150, showingPopup: false) == .sidebar("left"))
        #expect(target(30, 150, showingPopup: false, row: "sidebarOnly") == .sidebar("sidebarOnly"))
        #expect(CardSwipeTarget.at(CGPoint(x: 30, y: 400), popup: nil, panes: panes, row: nil, headerHeight: 44) == nil)
        // Starting on a Git status badge carries its peek mode for both open and closed rows.
        #expect(CardSwipeTarget.at(CGPoint(x: 55, y: 150), popup: nil, panes: panes, row: "left",
                                   headerHeight: 44, gitBadge: (entry: "left", mode: .unstaged))
                == .sidebar("left", peekMode: .unstaged))
        #expect(CardSwipeTarget.at(CGPoint(x: 55, y: 200), popup: nil, panes: panes, row: nil,
                                   headerHeight: 44, gitBadge: (entry: "sidebarOnly", mode: .staged))
                == .sidebar("sidebarOnly", peekMode: .staged))
        // An open popup that covers the sidebar still takes priority over sidebar Git badges.
        #expect(CardSwipeTarget.at(CGPoint(x: 55, y: 150), popup: popup, panes: panes, row: "left",
                                   headerHeight: 44, inSidebar: true,
                                   gitBadge: (entry: "left", mode: .unstaged),
                                   sidebarInteractiveWithPopup: false) == .popup)
        // When the popup stays inside the main area, sidebar rows and Git badges remain interactive.
        #expect(CardSwipeTarget.at(CGPoint(x: 30, y: 150), popup: popup, popupEntry: "settings",
                                   panes: panes, row: "sidebarOnly", headerHeight: 44,
                                   inSidebar: true, sidebarInteractiveWithPopup: true)
                == .sidebar("sidebarOnly"))
        #expect(CardSwipeTarget.at(CGPoint(x: 30, y: 150), popup: popup, popupEntry: "settings",
                                   panes: panes, row: "settings", headerHeight: 44,
                                   inSidebar: true, sidebarInteractiveWithPopup: true)
                == .sidebar("settings", isPopup: true))
        #expect(CardSwipeTarget.at(CGPoint(x: 55, y: 150), popup: popup, popupEntry: "settings",
                                   panes: panes, row: "left", headerHeight: 44,
                                   inSidebar: true, gitBadge: (entry: "left", mode: .unstaged),
                                   sidebarInteractiveWithPopup: true)
                == .sidebar("left", peekMode: .unstaged))
        // Blank sidebar space and main-area backdrop still control the popup.
        #expect(CardSwipeTarget.at(CGPoint(x: 30, y: 400), popup: popup, popupEntry: "settings",
                                   panes: panes, row: nil, headerHeight: 44,
                                   inSidebar: true, sidebarInteractiveWithPopup: true) == .popup)
        #expect(CardSwipeTarget.at(CGPoint(x: 400, y: 250), popup: popup, popupEntry: "settings",
                                   panes: panes, row: nil, headerHeight: 44,
                                   inSidebar: false, sidebarInteractiveWithPopup: true) == .popup)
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
                                   revealedClose: "dirty") == .sidebar("other"))
    }

    @Test func offsetResistsPastLimit() {
        var tracker = SwipeTracker()
        tracker.move(dx: 196, dy: 0)
        #expect(tracker.displayOffset == 96 + 100 * 0.3)
    }

    @Test func pullingBackPastCommitCancels() {
        var tracker = SwipeTracker()
        for _ in 0..<12 { tracker.move(dx: 10, dy: 0) }
        #expect(tracker.isPastRightTrigger)
        for _ in 0..<3 { tracker.move(dx: -5, dy: 0) }
        #expect(tracker.isPastRightTrigger)
        #expect(tracker.end() == .cancel)
    }

    @Test func quickFlickCommitsEarly() {
        var tracker = SwipeTracker()
        tracker.move(dx: 10, dy: 0)
        tracker.move(dx: 16, dy: 0)
        #expect(!tracker.isPastRightTrigger)
        #expect(tracker.end() == .openPopup)
    }

    @Test func cardDispatchDistinguishesTravelFromRelease() {
        var swipe = SwipeTracker()
        swipe.move(dx: -24, dy: 0)
        #expect(CardSwipeTarget.popup.action(for: swipe, releasing: false) == nil)
        #expect(CardSwipeTarget.popup.action(for: swipe, releasing: true) == .dismiss)
        swipe.move(dx: -10, dy: 0)
        #expect(CardSwipeTarget.paneTitle("a").action(for: swipe, releasing: false) == .floatPane("a"))
        #expect(CardSwipeTarget.paneBody("a").action(for: swipe, releasing: false) == nil)
        #expect(CardSwipeTarget.paneBody("a").action(for: swipe, releasing: true) == .history("a", forward: true))
        #expect(CardSwipeTarget.sidebar("a").action(for: swipe, releasing: false) == nil)
        var right = SwipeTracker()
        right.move(dx: 34, dy: 0)
        #expect(CardSwipeTarget.sidebar("a").action(for: right, releasing: false) == .peek("a", nil))
        #expect(CardSwipeTarget.sidebar("a", isPopup: true).action(for: right, releasing: false) == nil)
        #expect(CardSwipeTarget.sidebar("a", isPopup: true, peekMode: .staged).action(for: right, releasing: false)
                == .peek("a", .staged))
    }

    @Test func triggerThresholdsFireInBothDirections() {
        var right = SwipeTracker()
        right.move(dx: 20, dy: 0)
        #expect(!right.isPastRightTrigger)
        right.move(dx: 10, dy: 0)
        #expect(right.isPastRightTrigger)
        #expect(!right.isPastLeftTrigger)

        var left = SwipeTracker()
        left.move(dx: -20, dy: 0)
        #expect(!left.isPastLeftTrigger)
        left.move(dx: -10, dy: 0)
        #expect(left.isPastLeftTrigger)
        #expect(!left.isPastRightTrigger)
    }
}
