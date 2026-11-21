import CoreGraphics
import Testing
@testable import EditorCore

@Suite struct PopupPlacementTests {
    let bounds = CGRect(x: 0, y: 52, width: 1100, height: 668)

    func place(_ pointer: CGPoint, label: CGFloat? = 40) -> CGRect {
        PopupPlacement.frame(size: CGSize(width: 600, height: 400), pointer: pointer, labelMinX: label,
                             bounds: bounds, headerHeight: 44, titleInset: 12)
    }

    @Test func headerOpensOnThePointerWithTheTitleWhereTheLabelWas() {
        let frame = place(CGPoint(x: 100, y: 250))
        #expect(frame.minX == 28)
        #expect(frame.minY == 228)
        #expect(frame.size == CGSize(width: 600, height: 400))
    }

    @Test func staysInsideTheWindowNearTheBottom() {
        let frame = place(CGPoint(x: 100, y: 690))
        #expect(frame.maxY == bounds.maxY - 8)
    }

    @Test func staysInsideTheWindowNearTheEdges() {
        #expect(place(CGPoint(x: 10, y: 60), label: 4).origin == CGPoint(x: 8, y: 60))
        #expect(place(CGPoint(x: 1090, y: 300), label: nil).maxX == bounds.maxX - 8)
    }

    @Test func shrinksToFitASmallWindow() {
        let small = PopupPlacement.frame(size: CGSize(width: 600, height: 400), pointer: .zero, labelMinX: nil,
                                         bounds: CGRect(x: 0, y: 0, width: 300, height: 200), headerHeight: 44, titleInset: 12)
        #expect(small == CGRect(x: 8, y: 8, width: 284, height: 184))
    }
}
