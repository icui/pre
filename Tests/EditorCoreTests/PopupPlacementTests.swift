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

    @Test func sidebarBoundsKeepLeftIconsUncoveredForBothSwipeDirections() {
        let mainArea = CGRect(x: 200, y: 52, width: 900, height: 668)
        let popupBounds = PopupPlacement.bounds(forMainArea: mainArea, sidebarIconTrailingEdge: 40)
        #expect(popupBounds == CGRect(x: 40, y: 52, width: 1060, height: 668))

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
        let collapsedMain = CGRect(x: 0, y: 52, width: 1100, height: 668)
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
