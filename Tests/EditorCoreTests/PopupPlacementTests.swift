import CoreGraphics
import Testing
@testable import EditorCore

@Suite struct PopupPlacementTests {
    let bounds = CGRect(x: 0, y: 52, width: 1100, height: 668)

    func place(_ pointer: CGPoint, edge: PopupPlacement.Edge = .leading) -> CGRect {
        PopupPlacement.frame(size: CGSize(width: 600, height: 400), pointer: pointer,
                             bounds: bounds, headerHeight: 44, edge: edge)
    }

    @Test func opensJustRightOfThePointerWithTheHeaderOnIt() {
        let frame = place(CGPoint(x: 100, y: 250))
        #expect(frame.minX == 104)
        #expect(frame.minY == 228)
        #expect(frame.size == CGSize(width: 600, height: 400))
    }

    @Test func trailingEdgeMirrorsLeadingEdgeJustLeftOfPointer() {
        let frame = place(CGPoint(x: 900, y: 250), edge: .trailing)
        #expect(frame.maxX == 896)
        #expect(frame.minX == 296)
        #expect(frame.minY == 228)
        #expect(frame.size == CGSize(width: 600, height: 400))
    }

    @Test func trailingEdgeClampsToLeftAndRightWindowBorders() {
        let nearLeft = place(CGPoint(x: 300, y: 250), edge: .trailing)
        #expect(nearLeft.minX == bounds.minX + 8)
        #expect(nearLeft.maxX == bounds.minX + 8 + 600)

        let nearRight = place(CGPoint(x: 1098, y: 250), edge: .trailing)
        #expect(nearRight.maxX == bounds.maxX - 8)
    }

    @Test func trailingEdgeClampsVerticallyAtTopAndBottomBorders() {
        #expect(place(CGPoint(x: 900, y: 60), edge: .trailing).minY == bounds.minY + 8)
        #expect(place(CGPoint(x: 900, y: 690), edge: .trailing).maxY == bounds.maxY - 8)
    }

    @Test func wideMainAreaKeepsPopupInsideMainAreaWithoutCoveringSidebar() {
        let mainArea = CGRect(x: 240, y: 52, width: 900, height: 668)
        #expect(!PopupPlacement.spillsOverSidebar(mainArea: mainArea))
        let popupBounds = PopupPlacement.bounds(forMainArea: mainArea, sidebarIconTrailingEdge: 40)
        #expect(popupBounds == mainArea)
    }

    @Test func narrowMainAreaSpillsOverSidebarWhileKeepingLeftIconsUncovered() {
        let mainArea = CGRect(x: 200, y: 52, width: 600, height: 668)
        #expect(PopupPlacement.spillsOverSidebar(mainArea: mainArea))
        let popupBounds = PopupPlacement.bounds(forMainArea: mainArea, sidebarIconTrailingEdge: 40)
        #expect(popupBounds == CGRect(x: 40, y: 52, width: 760, height: 668))

        let fromLeftSwipe = PopupPlacement.frame(
            size: CGSize(width: 600, height: 400),
            pointer: CGPoint(x: 300, y: 250),
            bounds: popupBounds,
            headerHeight: 44,
            edge: .trailing
        )
        #expect(fromLeftSwipe.minX == 48)

        let fromRightSwipeOnIcon = PopupPlacement.frame(
            size: CGSize(width: 600, height: 400),
            pointer: CGPoint(x: 24, y: 250),
            bounds: popupBounds,
            headerHeight: 44,
            edge: .leading
        )
        #expect(fromRightSwipeOnIcon.minX == 48)
    }

    @Test func collapsedSidebarBoundsSpanFullWindowWidth() {
        let collapsedMain = CGRect(x: 0, y: 52, width: 600, height: 668)
        #expect(!PopupPlacement.spillsOverSidebar(mainArea: collapsedMain))
        let popupBounds = PopupPlacement.bounds(forMainArea: collapsedMain, sidebarIconTrailingEdge: 40)
        #expect(popupBounds == collapsedMain)
    }

    @Test func staysInsideTheWindowNearTheBottom() {
        #expect(place(CGPoint(x: 100, y: 690)).maxY == bounds.maxY - 8)
    }

    @Test func staysInsideTheWindowNearTheEdges() {
        #expect(place(CGPoint(x: 0, y: 60)).origin == CGPoint(x: 8, y: 60))
        #expect(place(CGPoint(x: 1090, y: 300)).maxX == bounds.maxX - 8)
    }

    @Test func shrinksToFitASmallWindow() {
        let small = PopupPlacement.frame(size: CGSize(width: 600, height: 400), pointer: .zero,
                                         bounds: CGRect(x: 0, y: 0, width: 300, height: 200), headerHeight: 44)
        #expect(small == CGRect(x: 8, y: 8, width: 284, height: 184))
    }
}

@Suite struct PopupCommandAndBesidePlacementTests {
    let bounds = CGRect(x: 0, y: 52, width: 1100, height: 668)
    let size = CGSize(width: 600, height: 400)

    @Test func commandPopupIsCenteredHorizontallyInTheUpperThird() {
        let frame = PopupPlacement.commandFrame(size: size, bounds: bounds)
        #expect(frame.midX == bounds.midX)
        #expect(frame.minY == 52 + CGFloat(668 - 400) / 3)
        #expect(frame.size == size)
    }

    @Test func commandPopupShrinksToFitSmallWindows() {
        let small = CGRect(x: 0, y: 52, width: 400, height: 300)
        let frame = PopupPlacement.commandFrame(size: size, bounds: small)
        #expect(frame.minX == 8)
        #expect(frame.width == 384)
        #expect(frame.minY == 60)
        #expect(frame.maxY == small.maxY - 8)
    }

    @Test func besideFrameOpensOnTheRoomierSideOfTheSourcePane() {
        let leftPane = CGRect(x: 200, y: 52, width: 300, height: 668)
        let frame = PopupPlacement.besideFrame(size: size, source: CGPoint(x: 300, y: 400),
                                               avoiding: leftPane, bounds: bounds, headerHeight: 44)
        #expect(frame.minX == 508)
        #expect(frame.width == 584)
        let rightPane = CGRect(x: 650, y: 52, width: 450, height: 668)
        let other = PopupPlacement.besideFrame(size: size, source: CGPoint(x: 800, y: 400),
                                               avoiding: rightPane, bounds: bounds, headerHeight: 44)
        #expect(other.maxX == 642)
        #expect(other.width == 600)
    }

    @Test func besideFrameCentersContentOnTheSourceHeight() {
        let pane = CGRect(x: 0, y: 52, width: 400, height: 668)
        let frame = PopupPlacement.besideFrame(size: size, source: CGPoint(x: 100, y: 400),
                                               avoiding: pane, bounds: bounds, headerHeight: 44)
        #expect(frame.minY + 44 + (frame.height - 44) / 2 == 400)
        let low = PopupPlacement.besideFrame(size: size, source: CGPoint(x: 100, y: 710),
                                             avoiding: pane, bounds: bounds, headerHeight: 44)
        #expect(low.maxY == bounds.maxY - 8)
    }

    @Test func besideFrameFallsBackToCenteredWhenNoSideFits() {
        let full = CGRect(x: 0, y: 52, width: 1100, height: 668)
        let frame = PopupPlacement.besideFrame(size: size, source: CGPoint(x: 100, y: 400),
                                               avoiding: full, bounds: bounds, headerHeight: 44)
        #expect(frame.midX == bounds.midX)
        #expect(frame.width == 600)
        let none = PopupPlacement.besideFrame(size: size, source: CGPoint(x: 100, y: 400),
                                              avoiding: nil, bounds: bounds, headerHeight: 44)
        #expect(none.midX == bounds.midX)
    }
}

@Suite struct PopupBesidePointerPlacementTests {
    let bounds = CGRect(x: 0, y: 52, width: 1100, height: 668)
    let size = CGSize(width: 600, height: 400)

    @Test func opensJustRightOfAClickOnTheLeft() {
        let frame = PopupPlacement.besidePointerFrame(size: size, source: CGPoint(x: 300, y: 400),
                                                      bounds: bounds, headerHeight: 44)
        #expect(frame.minX == 316)
        #expect(frame.width == 600)
        #expect(frame.minY + 44 + (frame.height - 44) / 2 == 400)
    }

    @Test func opensJustLeftOfAClickOnTheRightAndNarrowsToFit() {
        let frame = PopupPlacement.besidePointerFrame(size: size, source: CGPoint(x: 900, y: 400),
                                                      bounds: bounds, headerHeight: 44)
        #expect(frame.maxX == 884)
        #expect(frame.width == 600)
        let mid = PopupPlacement.besidePointerFrame(size: size, source: CGPoint(x: 560, y: 400),
                                                    bounds: bounds, headerHeight: 44)
        #expect(mid.maxX == 544)
        #expect(mid.width == 536)
    }

    @Test func centersOnTheClickWhenNoSideFits() {
        let narrow = CGRect(x: 0, y: 52, width: 700, height: 668)
        let frame = PopupPlacement.besidePointerFrame(size: size, source: CGPoint(x: 350, y: 400),
                                                      bounds: narrow, headerHeight: 44)
        #expect(frame.midX == 350)
    }
}

@Suite struct PopupCenteringTests {
    @Test func commandPopupCentersOnTheMainAreaButStaysInBounds() {
        let bounds = CGRect(x: 40, y: 52, width: 1060, height: 668)
        let frame = PopupPlacement.commandFrame(size: CGSize(width: 600, height: 400), bounds: bounds, centerX: 640)
        #expect(frame.midX == 640)
        let wide = PopupPlacement.commandFrame(size: CGSize(width: 1000, height: 400), bounds: bounds, centerX: 640)
        #expect(wide.maxX == bounds.maxX - 8)
    }
}
