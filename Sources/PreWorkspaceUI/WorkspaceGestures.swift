import EditorCore
import SwiftUI

public extension SplitGeometry.Divider {
    @MainActor func resizeGesture(in space: String, origin: CGPoint = .zero, minimumDistance: CGFloat,
                       resize: @escaping (CGFloat, Bool) -> Void) -> some Gesture {
        func update(_ point: CGPoint, finished: Bool) {
            let local = CGPoint(x: point.x - origin.x, y: point.y - origin.y)
            resize(fraction(at: local), finished)
        }
        return DragGesture(minimumDistance: minimumDistance, coordinateSpace: .named(space))
            .onChanged { update($0.location, finished: false) }
            .onEnded { update($0.location, finished: true) }
    }
}
