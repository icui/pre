import Foundation
import Testing
@testable import EditorCore

struct SplitGeometryTests {
    @Test func nestedSplitKeepsOuterDividerAndUserSize() throws {
        var layout = MainAreaLayout()
        let editor = layout.open("editor")
        let changes = layout.open("changes", at: .split(editor, .right))
        let size = CGSize(width: 810, height: 450)
        let initial = SplitGeometry(root: layout.root, size: size)
        let divider = try #require(initial.dividers.first)
        let fraction = divider.fraction(at: CGPoint(x: 605, y: 0))
        layout.open("terminal", at: .split(changes, .bottom))
        let nested = SplitGeometry(root: layout.root, size: size, fractions: [divider.id: fraction])
        #expect(nested.panes.map(\.id).first == editor)
        #expect(nested.panes.map(\.frame) == [
            CGRect(x: 0, y: 0, width: 600, height: 450),
            CGRect(x: 610, y: 0, width: 200, height: 220),
            CGRect(x: 610, y: 230, width: 200, height: 220)
        ])
    }

    @Test func tinyWindowKeepsFramesInsideBounds() {
        var layout = MainAreaLayout()
        let first = layout.open("a")
        layout.open("b", at: .split(first, .left))
        layout.open("c", at: .split(first, .top))
        let bounds = CGRect(x: 0, y: 0, width: 5, height: 2)
        let geometry = SplitGeometry(root: layout.root, size: bounds.size)
        #expect(geometry.panes.allSatisfy { bounds.contains($0.frame) })
    }
}
