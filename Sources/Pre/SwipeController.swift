import AppKit
import Combine
import EditorCore
import SwiftUI

/// Per-window handling of two-finger swipes on sidebar entries, and the popup they open.
///
/// SwiftUI has no per-row horizontal scroll gesture, and the sidebar `List` owns scroll
/// events. A local event monitor sees each trackpad scroll event first, claims a gesture only
/// once `SwipeTracker` decides it is horizontal over a row, and lets everything else through
/// so vertical scrolling is untouched.
@MainActor
final class SwipeController: ObservableObject {
    struct Popup: Equatable {
        var entry: SmartEntry
        /// Where the transform starts and ends, in window coordinates (top-left origin).
        var sourceFrame: CGRect
        /// 0 at the row, 1 fully open. A right swipe sets it directly as the fingers move, so
        /// the entry itself turns into the popup; releases and buttons animate it.
        var fraction: Double
        var sourceSelectionIsEmphasized: Bool
        /// True while the fingers drive the transform.
        var isTracking = false
        /// Where it opens: the pointer, at the height of the row it grows out of. Without
        /// one it opens centered over the main area.
        var anchor: CGPoint?

        /// Set while the card grows into the view it is expanding to.
        var expandFrame: CGRect?
        /// 0 at the popup frame, 1 at `expandFrame`.
        var expansion: Double = 0

        var isExpanding: Bool { expandFrame != nil }
        /// Set once it starts shrinking back into its row for good.
        var isDismissing = false
        var isPresented: Bool { fraction >= 1 && !isTracking && !isExpanding && !isDismissing }
    }

    @Published private(set) var swipingID: SmartEntry.ID?
    @Published private(set) var offset: Double = 0
    @Published private(set) var progress: Double = 0
    @Published private(set) var popup: Popup?

    /// Row frames in window coordinates, reported by each row.
    var rowFrames: [SmartEntry.ID: CGRect] = [:]
    /// The row whose selection the List draws with the accent fill (the list has focus).
    var emphasizedRow: SmartEntry.ID?
    var mainAreaFrame: CGRect = .zero
    var entryLookup: (SmartEntry.ID) -> SmartEntry? = { _ in nil }
    /// The main area's one-place rule: a popup takes its entry out of its view. Dismissing
    /// it closes it (`false`); a swipe let go before it opened cancels it (`true`), which puts
    /// the entry back. Expanding turns it into a view and returns that view's window frame.
    var popupOpened: (SmartEntry) -> Void = { _ in }
    var popupDismissed: (_ cancelled: Bool) -> Void = { _ in }
    var popupExpanded: (_ mainAreaFrame: CGRect) -> CGRect? = { _ in nil }

    weak var window: NSWindow? {
        didSet {
            // `-PreSwipeDisabled YES` turns swipe handling off, as a control for testing.
            guard !UserDefaults.standard.bool(forKey: "PreSwipeDisabled") else { return }
            if monitor == nil, window != nil { installMonitor() }
        }
    }

    nonisolated(unsafe) private var monitor: Any?
    private var tracker: SwipeTracker?
    private var trackedID: SmartEntry.ID?
    private var swallowingMomentum = false
    private var wasPastCommit = false
    /// The tracked swipe is closing the open popup rather than opening one from a row.
    private var isClosing = false
    /// Events held back while the axis is undecided. The list's scroll view takes over a
    /// whole gesture once it sees `began` (responsive scrolling), so `began` can't be let
    /// through until we know the gesture is vertical; then the held events are replayed.
    private var heldEvents: [NSEvent] = []
    private weak var heldScrollView: NSScrollView?

    deinit {
        if let monitor { NSEvent.removeMonitor(monitor) }
    }

    // MARK: Popup

    /// The open popup's frame: just right of the pointer like a context menu, inside the window
    /// below the toolbar (the sidebar included).
    func targetFrame(for popup: Popup) -> CGRect {
        let area = mainAreaFrame
        guard area.width > 0 else { return .zero }
        let size = CGSize(width: min(area.width - 80, 760), height: min(area.height - 80, 560))
        guard let anchor = popup.anchor else {
            return CGRect(x: area.midX - size.width / 2, y: area.midY - size.height / 2,
                          width: size.width, height: size.height)
        }
        let bounds = CGRect(x: 0, y: area.minY, width: area.maxX, height: area.height)
        return PopupPlacement.frame(size: size, pointer: anchor, bounds: bounds,
                                    headerHeight: PopupMetrics.headerHeight)
    }

    /// The pointer's horizontal position at the row's height, in window coordinates.
    private func anchor(for row: CGRect) -> CGPoint {
        var x = row.minX + 48
        if let window, let contentView = window.contentView {
            x = contentView.convert(window.mouseLocationOutsideOfEventStream, from: nil).x
        }
        return CGPoint(x: x, y: row.midY)
    }

    /// Opens `entry` as a popup, growing it out of its sidebar row.
    func presentPopup(_ entry: SmartEntry, from frame: CGRect? = nil) {
        let row = frame ?? rowFrames[entry.id]
        let source = row ?? .zero
        if let open = popup, open.entry.id != entry.id { popupDismissed(false) }
        popupOpened(entry)
        popup = Popup(entry: entry, sourceFrame: source, fraction: 0, sourceSelectionIsEmphasized: emphasizedRow == entry.id, anchor: row.map(anchor(for:)))
        if row == nil, let current = popup { popup?.sourceFrame = targetFrame(for: current) }
        // Render once at the row's frame, then animate to the popup frame.
        DispatchQueue.main.async { [self] in
            withAnimation(Motion.spring) { popup?.fraction = 1 }
        }
    }

    /// Shrinks the popup back into its row. `rate` is the transform's speed in fractions per
    /// second when a swipe lets go (negative while shrinking), so the spring continues it.
    func dismissPopup(rate: Double = 0, cancelled: Bool = false) {
        // Once only: the model ending the popup calls back here, and a second plain spring
        // would restart the shrink from rest, dropping a flick's speed.
        guard var current = popup, !current.isExpanding, !current.isDismissing else { return }
        if SwipeDebug.enabled { SwipeDebug.log("dismiss rate=\(rate) cancelled=\(cancelled)") }
        if let frame = rowFrames[current.entry.id] { current.sourceFrame = frame }
        current.isTracking = false
        current.isDismissing = true
        popup = current
        popupDismissed(cancelled)
        let animation = rate == 0 ? Motion.spring : Motion.release(rate: rate, from: current.fraction, to: 0)
        withAnimation(animation) { popup?.fraction = 0 }
        // The animation's completion callback didn't fire reliably here; remove the card
        // after the spring's duration instead, unless it was reopened meanwhile.
        let delay = rate == 0 ? Motion.duration : Motion.releaseDuration
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [self] in
            if let popup, popup.fraction == 0, !popup.isTracking { self.popup = nil }
        }
    }

    /// Turns the open popup into a view: the card grows into the view's frame and fades,
    /// revealing the view underneath, then goes away.
    func expandPopup() {
        guard let current = popup, current.isPresented else { return }
        let start = targetFrame(for: current)
        // Mark it first, so the model ending the popup doesn't shrink it back to its row.
        popup?.expandFrame = start
        guard let frame = popupExpanded(mainAreaFrame) else { popup = nil; return }
        popup?.expandFrame = frame
        withAnimation(Motion.layout) { popup?.expansion = 1 }
        DispatchQueue.main.asyncAfter(deadline: .now() + Motion.layoutDuration) { [self] in
            if popup?.isExpanding == true { popup = nil }
        }
    }

    // MARK: Swipe tracking

    private func installMonitor() {
        monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            let consumed = MainActor.assumeIsolated { self?.handle(event) ?? false }
            return consumed ? nil : event
        }
    }

    /// Returns true when the event belongs to a claimed horizontal swipe.
    private func handle(_ event: NSEvent) -> Bool {
        if SwipeDebug.enabled {
            SwipeDebug.log("event window=\(event.window === window) eventWin=\(event.window?.windowNumber ?? -1) mine=\(window?.windowNumber ?? -1) precise=\(event.hasPreciseScrollingDeltas) phase=\(event.phase.rawValue) momentum=\(event.momentumPhase.rawValue) dx=\(event.scrollingDeltaX) dy=\(event.scrollingDeltaY) inverted=\(event.isDirectionInvertedFromDevice) loc=\(event.locationInWindow)")
        }
        guard let window, event.window === window, event.hasPreciseScrollingDeltas else { return false }

        if !event.momentumPhase.isEmpty {
            // Inertia after a claimed swipe must not scroll the list.
            if swallowingMomentum {
                if event.momentumPhase.contains(.ended) || event.momentumPhase.contains(.cancelled) {
                    swallowingMomentum = false
                }
                return true
            }
            return false
        }

        let phase = event.phase
        if phase.contains(.began) {
            swallowingMomentum = false
            resetTracking()
            if SwipeDebug.enabled {
                SwipeDebug.log("began hit=\(String(describing: rowID(at: event.locationInWindow, in: window))) frames=\(rowFrames.sorted { $0.value.minY < $1.value.minY }.map { "\($0.key)@\(Int($0.value.minY))" })")
            }
            if SwipeDebug.enabled { SwipeDebug.log("began popup=\(popup.map { "\($0.entry.id) f=\($0.fraction) tracking=\($0.isTracking)" } ?? "nil")") }
            // Outside an open popup, a swipe may close it; over the popup it belongs to the
            // popup's content.
            if let open = popup, open.isPresented,
               !targetFrame(for: open).contains(windowPoint(event.locationInWindow, in: window)) {
                tracker = SwipeTracker()
                trackedID = open.entry.id
                isClosing = true
                heldEvents = [event]
                heldScrollView = scrollView(at: event.locationInWindow, in: window)
                return true
            }
            if popup == nil, let id = rowID(at: event.locationInWindow, in: window) {
                tracker = SwipeTracker()
                trackedID = id
                heldEvents = [event]
                heldScrollView = scrollView(at: event.locationInWindow, in: window)
                return true
            }
            return false
        }

        guard var current = tracker, let id = trackedID else { return false }

        if phase.contains(.changed) {
            // Finger travel: with natural scrolling the deltas already follow the fingers.
            let sign: Double = event.isDirectionInvertedFromDevice ? 1 : -1
            let axis = current.move(dx: sign * event.scrollingDeltaX, dy: sign * event.scrollingDeltaY,
                                    time: event.timestamp)
            tracker = current
            switch axis {
            case .undecided:
                heldEvents.append(event)
                return true
            case .vertical:
                heldEvents.append(event)
                releaseHeldEvents()
                resetTracking()
                return true
            case .horizontal:
                heldEvents = []
                if isClosing { trackClosing(current) } else { track(current, id: id) }
                return true
            }
        }

        if phase.contains(.ended) || phase.contains(.cancelled) {
            if current.axis == .horizontal {
                let outcome = phase.contains(.cancelled) ? .cancel : current.end()
                swallowingMomentum = true
                let speed = current.releaseSpeed(at: event.timestamp)
                if isClosing {
                    finishClosing(close: outcome == .close, rate: current.closingRate(speed: speed))
                } else {
                    finish(outcome, id: id, rate: current.transformRate(speed: speed))
                }
                return true
            }
            // A touch that never moved far enough: give the list the whole gesture.
            heldEvents.append(event)
            releaseHeldEvents()
            resetTracking()
            return true
        }
        return current.axis == .horizontal || !heldEvents.isEmpty
    }

    /// Replays held events to the list's scroll view, which then tracks the rest itself.
    /// Without one (a swipe that started outside an open popup), the window routes them.
    private func releaseHeldEvents() {
        let events = heldEvents
        heldEvents = []
        if let scrollView = heldScrollView {
            for held in events { scrollView.scrollWheel(with: held) }
        } else if let window {
            for held in events { window.sendEvent(held) }
        }
    }

    /// The popup shrinks back toward its row as the fingers move left, the opening transform
    /// in reverse.
    private func trackClosing(_ tracker: SwipeTracker) {
        guard var current = popup else { return }
        if !current.isTracking {
            // The row may have moved (scrolling) since the popup opened.
            if let frame = rowFrames[current.entry.id] { current.sourceFrame = frame }
            current.isTracking = true
        }
        current.fraction = tracker.closingFraction
        popup = current
        if tracker.isPastCloseCommit != wasPastCommit {
            wasPastCommit = tracker.isPastCloseCommit
            NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now)
        }
    }

    /// `rate`: the closing transform's speed when the fingers lifted, in fractions per second.
    private func finishClosing(close: Bool, rate: Double) {
        wasPastCommit = false
        isClosing = false
        tracker = nil
        trackedID = nil
        guard popup?.isTracking == true else { return }
        if close {
            dismissPopup(rate: min(rate, 0))
        } else {
            reopenPopup(rate: max(rate, 0))
        }
    }

    /// Springs a popup that was being closed back to fully open.
    private func reopenPopup(rate: Double = 0) {
        popup?.isTracking = false
        let from = popup?.fraction ?? 1
        withAnimation(rate == 0 ? Motion.spring : Motion.release(rate: rate, from: from, to: 1)) { popup?.fraction = 1 }
    }

    /// Converts a window location to the top-left coordinates the row and popup frames use.
    private func windowPoint(_ locationInWindow: CGPoint, in window: NSWindow) -> CGPoint {
        guard let contentView = window.contentView else { return locationInWindow }
        var point = contentView.convert(locationInWindow, from: nil)
        if !contentView.isFlipped { point.y = contentView.bounds.height - point.y }
        return point
    }

    private func scrollView(at locationInWindow: CGPoint, in window: NSWindow) -> NSScrollView? {
        guard let contentView = window.contentView,
              let superview = contentView.superview ?? Optional(contentView) else { return nil }
        let point = superview.convert(locationInWindow, from: nil)
        return contentView.hitTest(point)?.enclosingScrollView
    }

    /// Right: the entry grows out of its row toward the popup frame with the fingers.
    /// Left: the row slides to reveal the close hint.
    private func track(_ tracker: SwipeTracker, id: SmartEntry.ID) {
        if tracker.travelX > 0 || popup != nil {
            if popup == nil, let entry = entryLookup(id), let frame = rowFrames[id] {
                popupOpened(entry)
                popup = Popup(entry: entry, sourceFrame: frame, fraction: 0, sourceSelectionIsEmphasized: emphasizedRow == id, isTracking: true, anchor: anchor(for: frame))
            }
            popup?.fraction = tracker.transformFraction
        }
        swipingID = id
        offset = min(tracker.displayOffset, 0)
        progress = offset < 0 ? tracker.commitProgress : 0
        // A tick when crossing the commit point, like the click into a Force Touch preview.
        if tracker.isPastCommit != wasPastCommit {
            wasPastCommit = tracker.isPastCommit
            NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now)
        }
    }

    /// `rate`: the transform's speed when the fingers lifted, in fractions per second.
    private func finish(_ outcome: SwipeTracker.Outcome, id: SmartEntry.ID, rate: Double = 0) {
        wasPastCommit = false
        if popup?.isTracking == true {
            if outcome == .openPopup {
                popup?.isTracking = false
                withAnimation(Motion.release(rate: rate, from: popup?.fraction ?? 0, to: 1)) { popup?.fraction = 1 }
            } else {
                dismissPopup(rate: min(rate, 0), cancelled: true)
            }
        }
        // Closing (left swipe) comes with step 2; for now it springs back like a cancel.
        withAnimation(Motion.spring) {
            offset = 0
            progress = 0
        } completion: { [self] in
            if offset == 0 { swipingID = nil }
        }
        tracker = nil
        trackedID = nil
    }

    func beginRowDrag() {
        swallowingMomentum = false
        resetTracking()
    }

    private func resetTracking() {
        tracker = nil
        trackedID = nil
        heldEvents = []
        heldScrollView = nil
        wasPastCommit = false
        if popup?.isTracking == true {
            if isClosing { reopenPopup() } else { dismissPopup(cancelled: true) }
        }
        isClosing = false
        if swipingID != nil {
            withAnimation(Motion.spring) { offset = 0; progress = 0 }
            swipingID = nil
        }
    }

    private func rowID(at locationInWindow: CGPoint, in window: NSWindow) -> SmartEntry.ID? {
        guard let contentView = window.contentView else { return nil }
        let point = windowPoint(locationInWindow, in: window)
        if SwipeDebug.enabled {
            SwipeDebug.log("hit point=\(point) bounds=\(contentView.bounds) flipped=\(contentView.isFlipped) frames=\(rowFrames.values.sorted { $0.minY < $1.minY }.map { "\(Int($0.minX)),\(Int($0.minY)),\(Int($0.width))x\(Int($0.height))" }.joined(separator: " "))")
        }
        // Frames cover row content, not the whole row cell, so pick the nearest row center
        // within half a row instead of requiring the point to be inside the content.
        let candidates = rowFrames.filter { $0.value.minX - 12 <= point.x && point.x <= $0.value.maxX + 12 }
        guard let nearest = candidates.min(by: { abs($0.value.midY - point.y) < abs($1.value.midY - point.y) }),
              abs(nearest.value.midY - point.y) <= 16 else { return nil }
        return nearest.key
    }
}

/// Shared motion values. `-PreAnimationScale 8` slows animations down for inspection.
enum Motion {
    static var scale: Double {
        let value = UserDefaults.standard.double(forKey: "PreAnimationScale")
        return value > 0 ? value : 1
    }

    static var duration: Double { 0.42 * scale }
    static var spring: Animation { .spring(duration: duration, bounce: 0.12) }
    /// Split layout changes: quicker and without bounce, so panes settle crisply.
    static var layout: Animation { .spring(duration: layoutDuration, bounce: 0) }
    static var layoutDuration: Double { 0.2 * scale }

    /// Settling after a swipe lets go: shorter, and starting at the fingers' speed so a quick
    /// swipe carries straight through instead of slowing down and restarting.
    static var releaseDuration: Double { 0.3 * scale }
    static func release(rate: Double, from: Double, to: Double) -> Animation {
        let distance = to - from
        // SwiftUI's initial velocity is in units of the remaining distance per second.
        let velocity = abs(distance) > 0.01 ? min(max(rate / distance, 0), 30) : 0
        return .interpolatingSpring(duration: releaseDuration, bounce: 0.1, initialVelocity: velocity / scale)
    }
}

/// Reports the hosting `NSWindow` so the swipe monitor can ignore other windows.
///
/// Only non-nil windows are reported. When SwiftUI rebuilds part of the tree (opening a folder
/// changes the window's title and proxy icon), the old reader view leaves the window after the
/// new one has joined it, and reporting that nil turned swipes off for good. The receiver
/// holds the window weakly, so it still clears when the window closes.
struct WindowReader: NSViewRepresentable {
    let onWindow: (NSWindow) -> Void

    func makeNSView(context: Context) -> ReaderView {
        let view = ReaderView()
        view.onWindow = onWindow
        return view
    }

    func updateNSView(_ nsView: ReaderView, context: Context) {}

    final class ReaderView: NSView {
        var onWindow: ((NSWindow) -> Void)?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window { onWindow?(window) }
        }
    }
}

/// `-PreSwipeDebug YES` appends swipe events to /tmp/pre-swipe.log.
enum SwipeDebug {
    static let enabled = UserDefaults.standard.bool(forKey: "PreSwipeDebug")
    static func log(_ line: String) {
        guard let data = (line + "\n").data(using: .utf8) else { return }
        let url = URL(fileURLWithPath: "/tmp/pre-swipe.log")
        if let handle = try? FileHandle(forWritingTo: url) {
            handle.seekToEndOfFile(); handle.write(data); try? handle.close()
        } else {
            try? data.write(to: url)
        }
    }
}
