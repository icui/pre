import CoreGraphics
import Testing
@testable import EditorCore

@Suite struct PopupPlacementTests {
    let bounds = CGRect(x: 0, y: 52, width: 1100, height: 668)

    func place(_ pointer: CGPoint) -> CGRect {
        PopupPlacement.frame(size: CGSize(width: 600, height: 400), pointer: pointer, bounds: bounds, headerHeight: 44)
    }

    @Test func opensJustRightOfThePointerWithTheHeaderOnIt() {
        let frame = place(CGPoint(x: 100, y: 250))
        #expect(frame.minX == 104)
        #expect(frame.minY == 228)
        #expect(frame.size == CGSize(width: 600, height: 400))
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
