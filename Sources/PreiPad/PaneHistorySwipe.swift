#if os(iOS)
import EditorCore
import PreWorkspaceUI
import SwiftUI
import UIKit

/// Two-finger trackpad swipe over a pane's content: right goes back, left goes forward, on lift,
/// as on the Mac. Finger touches stay with text selection and scrolling.
struct PaneHistorySwipe: ViewModifier {
    @EnvironmentObject private var model: IPadModel
    let pane: MainAreaLayout.PaneID?
    @State private var travel: Double = 0

    func body(content: Content) -> some View {
        content
            .overlay {
                if travel != 0 { PaneHistoryArrow(travel: travel).allowsHitTesting(false) }
            }
            .gesture(HistoryScrollGesture(
                isEnabled: pane != nil,
                canGo: { forward in pane.map { !model.destinations(in: $0, forward: forward).isEmpty } ?? false },
                onTravel: { travel = $0 },
                go: { forward in
                    guard let pane, let next = model.destinations(in: pane, forward: forward).first else { return }
                    model.navigate(in: pane, offset: next.offset)
                }
            ))
    }
}

private struct HistoryScrollGesture: UIGestureRecognizerRepresentable {
    let isEnabled: Bool
    let canGo: (_ forward: Bool) -> Bool
    let onTravel: (Double) -> Void
    let go: (_ forward: Bool) -> Void

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator(canGo: canGo) }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let recognizer = UIPanGestureRecognizer()
        recognizer.allowedTouchTypes = []
        recognizer.allowedScrollTypesMask = .continuous
        recognizer.delegate = context.coordinator
        recognizer.isEnabled = isEnabled
        return recognizer
    }

    func updateUIGestureRecognizer(_ recognizer: UIPanGestureRecognizer, context: Context) {
        context.coordinator.canGo = canGo
        if recognizer.isEnabled != isEnabled { recognizer.isEnabled = isEnabled }
    }

    func handleUIGestureRecognizerAction(_ recognizer: UIPanGestureRecognizer, context: Context) {
        let coordinator = context.coordinator
        switch recognizer.state {
        case .began, .changed:
            if recognizer.state == .began { coordinator.tracker = SwipeTracker() }
            let translation = recognizer.translation(in: recognizer.view)
            coordinator.tracker.move(dx: translation.x - coordinator.tracker.travelX,
                                     dy: translation.y - coordinator.tracker.travelY)
            let travel = coordinator.tracker.travelX
            onTravel(coordinator.tracker.axis == .horizontal && canGo(travel < 0) ? travel : 0)
        case .ended:
            onTravel(0)
            // The entry ID only labels the action; the pane decides where to go.
            if case .history(_, let forward)? = CardSwipeTarget.paneBody("").action(for: coordinator.tracker, releasing: true) {
                go(forward)
            }
        case .cancelled, .failed:
            onTravel(0)
        default:
            break
        }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var canGo: (Bool) -> Bool
        var tracker = SwipeTracker()

        init(canGo: @escaping (Bool) -> Bool) { self.canGo = canGo }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard let pan = gestureRecognizer as? UIPanGestureRecognizer, let view = pan.view else { return false }
            let velocity = pan.velocity(in: view)
            guard abs(velocity.x) > abs(velocity.y) * SwipeTracker.Configuration().horizontalBias,
                  canGo(velocity.x < 0) else { return false }
            return !canScroll(at: pan.location(in: view), in: view, back: velocity.x > 0)
        }

        /// Whether content under the pointer, such as a wide code block, can still scroll that way.
        private func canScroll(at point: CGPoint, in root: UIView, back: Bool) -> Bool {
            var next = root.hitTest(point, with: nil)
            while let view = next {
                if let scroll = view as? UIScrollView, scroll.isScrollEnabled {
                    let inset = scroll.adjustedContentInset
                    let end = scroll.contentSize.width + inset.right - scroll.bounds.width
                    if back ? scroll.contentOffset.x > 1 - inset.left : scroll.contentOffset.x < end - 1 { return true }
                }
                if view === root { break }
                next = view.superview
            }
            return false
        }

        /// The pane's own scroll views wait for this to decline, which it does at once for a vertical scroll.
        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
            (other.view as? UIScrollView)?.panGestureRecognizer === other
        }
    }
}
#endif
