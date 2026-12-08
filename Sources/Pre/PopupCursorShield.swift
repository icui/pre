import AppKit
import SwiftUI

private struct PopupOccludedKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// True for views rendered in a background pane behind an active floating popup (or inside
    /// a non-interactive Core Animation opening clone). Used to suppress AppKit hit-testing,
    /// cursor rects, tracking-area cursor updates, and SwiftUI selectable-text I-beam bleed.
    var isOccludedByPopup: Bool {
        get { self[PopupOccludedKey.self] }
        set { self[PopupOccludedKey.self] = newValue }
    }
}

/// Hides a floating popup while something inside it (an explorer row) is dragged out, so the
/// panes behind it can take the drop; `end` restores it unless the drop tiled the entry.
struct PopupContentDrag {
    let begin: () -> Void
    let end: () -> Void
}

private struct PopupContentDragKey: EnvironmentKey {
    static var defaultValue: PopupContentDrag? { nil }
}

extension EnvironmentValues {
    var popupContentDrag: PopupContentDrag? {
        get { self[PopupContentDragKey.self] }
        set { self[PopupContentDragKey.self] = newValue }
    }
}

/// Implemented by AppKit container views hosted via `NSViewRepresentable` (such as code editors,
/// search fields, and future embedded terminals) so `PopupEventOcclusionGuard` can drop all
/// tracking-area and cursor-update events destined for their entire subtree while occluded.
@MainActor
protocol PopupOccludableView: NSView {
    var isOccludedByPopup: Bool { get }
}

extension NSView {
    /// Returns true if this view or any ancestor is a `PopupOccludableView` currently occluded
    /// behind an active floating popup.
    @MainActor
    var isInsideOccludedPopupRegion: Bool {
        var current: NSView? = self
        while let view = current {
            if let occludable = view as? PopupOccludableView, occludable.isOccludedByPopup {
                return true
            }
            current = view.superview
        }
        return false
    }
}

/// Drops AppKit tracking-area cursor and enter/exit events destined for any `NSView` occluded
/// behind an active floating popup in the same window. This stops `NSTextView`, `NSScrollView`,
/// `NSTextField`, SwiftUI selectable text, and third-party `NSView`s (e.g. terminals) from
/// flashing `NSCursor.iBeam` through thin SwiftUI gaps on a popup, while preserving normal
/// cursor updates inside the active popup itself (e.g. Find's search field or a File popup's
/// editor).
struct PopupEventOcclusionGuard: NSViewRepresentable {
    let isActive: Bool

    func makeNSView(context: Context) -> GuardView {
        let view = GuardView()
        view.isActive = isActive
        return view
    }

    func updateNSView(_ view: GuardView, context: Context) {
        view.isActive = isActive
    }

    static func dismantleNSView(_ view: GuardView, coordinator: ()) {
        view.tearDown()
    }

    @MainActor
    final class GuardView: NSView {
        private var monitor: Any?

        var isActive: Bool = false {
            didSet {
                guard oldValue != isActive else { return }
                updateMonitor()
                if isActive {
                    resetStaleIBeamIfNeeded()
                }
            }
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            updateMonitor()
            if isActive, window != nil {
                resetStaleIBeamIfNeeded()
            }
        }

        override func hitTest(_ point: NSPoint) -> NSView? {
            nil
        }

        func tearDown() {
            if let monitor {
                NSEvent.removeMonitor(monitor)
                self.monitor = nil
            }
        }

        private func updateMonitor() {
            let shouldInstall = isActive && window != nil
            if shouldInstall && monitor == nil {
                // Only monitor tracking-area event types where `event.trackingArea` is legal.
                // Accessing `event.trackingArea` on `.mouseMoved` raises
                // `NSInternalInconsistencyException` and breaks mouse movement in the popup.
                monitor = NSEvent.addLocalMonitorForEvents(
                    matching: [.cursorUpdate, .mouseEntered, .mouseExited]
                ) { [weak self] event in
                    guard let self, self.isActive, let window = self.window, event.window === window else {
                        return event
                    }
                    guard let owner = event.trackingArea?.owner as? NSView else {
                        return event
                    }
                    if owner.isInsideOccludedPopupRegion {
                        return nil
                    }
                    // Belt-and-suspenders z-order check for cursor/enter events from any AppKit
                    // view behind the popup that did not opt into `PopupOccludableView`: if the
                    // topmost hit-test target at the pointer is not inside `owner`, `owner` is
                    // occluded and must not change the cursor. (`NSHostingView` passes because
                    // the hit target is `NSHostingView` or one of its descendants.)
                    if event.type == .cursorUpdate || event.type == .mouseEntered,
                       let frame = window.contentView?.superview {
                        let hit = frame.hitTest(frame.convert(event.locationInWindow, from: nil))
                        if let hit, !hit.isDescendant(of: owner) {
                            return nil
                        }
                    }
                    return event
                }
            } else if !shouldInstall, let monitor {
                NSEvent.removeMonitor(monitor)
                self.monitor = nil
            }
        }

        private func resetStaleIBeamIfNeeded() {
            guard NSCursor.current == .iBeam,
                  let window,
                  let frame = window.contentView?.superview else { return }
            let hit = frame.hitTest(frame.convert(window.mouseLocationOutsideOfEventStream, from: nil))
            if !(hit is NSTextView || hit is NSTextField) {
                NSCursor.arrow.set()
            }
        }
    }
}

private struct PopupSafeTextSelection: ViewModifier {
    @Environment(\.isOccludedByPopup) private var isOccluded

    func body(content: Content) -> some View {
        if isOccluded {
            content.textSelection(.disabled)
        } else {
            content.textSelection(.enabled)
        }
    }
}

extension View {
    /// Enables text selection except while occluded behind a floating popup, preventing
    /// SwiftUI selectable-text cursor rects from bleeding through the popup card.
    func popupSafeTextSelection() -> some View {
        modifier(PopupSafeTextSelection())
    }
}
