#if os(iOS)
import Combine
import EditorCore
import PreWorkspaceUI
import SwiftUI
import UIKit

/// The views of one workspace window.
@MainActor @Observable
final class CardWindow {
    static let sidebarRowRadius: CGFloat = 12

    /// Fills the canvas; its hosting view holds the drawn cards.
    @ObservationIgnored weak var canvas: UIView?
    @ObservationIgnored weak var overlay: UIView?
    @ObservationIgnored let sidebarRows = NSMapTable<NSString, UIView>.strongToWeakObjects()
    /// The window covers its screen, so its sidebar is solid instead of translucent.
    var isFullScreen = true
    /// The workspace's panes stay built but another workspace is shown.
    var isHidden = false

    /// The main area's toolbar.
    var navigationBar: UINavigationBar? {
        var next: UIResponder? = canvas
        while let responder = next {
            if let controller = responder as? UINavigationController { return controller.navigationBar }
            next = responder.next
        }
        return nil
    }
}

/// Moves cards between the main area and the sidebar. The workspace's `MainAreaState` decides
/// every result, and the canvas draws it at once. This only carries a picture of the card from
/// where it was to where it already is, in one layer above the split view, so opening or closing a card
/// never waits for an animation.
@MainActor
final class CardPresenter: ObservableObject {
    /// How the next layout change came about.
    struct Cue {
        /// The sidebar row a popup opens from, in canvas coordinates.
        var row: CGRect?
        /// The card goes back to its sidebar row instead of fading where it is.
        var toSidebar = false
    }

    /// Follows one pinch or header swipe. Only the matching card reads it, so changes don't
    /// rebuild the canvas.
    @MainActor @Observable
    final class Tracking {
        fileprivate(set) var pinched: CardPresentation.ID?
        fileprivate(set) var scale: CGFloat = 1
    }

    @Published private(set) var state = CardPresentation()
    /// Cards already in place and taking input, but not drawn until their picture lands on them.
    @Published private(set) var concealed: Set<SmartEntry.ID> = []
    /// Where cards that are leaving were, so their hidden views keep their size.
    private(set) var leavingFrames: [SmartEntry.ID: CGRect] = [:]
    let tracking = Tracking()
    /// The sideways offset a header swipe had when it fired.
    var swipeOffset: CGFloat = 0
    var cue = Cue()
    var reduceMotion = false

    let window = CardWindow()
    var canvas: UIView? { window.canvas }
    var overlay: UIView? { window.overlay }
    var entry: (SmartEntry.ID) -> SmartEntry? = { _ in nil }
    var row: (SmartEntry.ID) -> CGRect? = { _ in nil }
    var iconPack: any IconPack = BuiltInIconPack.shared

    private var area = MainAreaState()
    private var canvasFrame = CGRect.zero
    private var bounds: CGRect { CGRect(origin: .zero, size: canvasFrame.size) }
    private var flights: [SmartEntry.ID: CardFlight] = [:]
    /// A closing card's picture, taken before the keyboard starts to move.
    private var prepared: (card: CardPresentation.ID, picture: UIView)?
    /// A still of the main area from before a card opened from its row. It hides the finished layout, which
    /// already takes input, until the card lands.
    private var cover: UIView?
    private var dimming = UIView()
    /// Pictures of moves that are over, fading out over the finished layout.
    private var fading: [UIView] = []
    /// The keyboard is on its way in or out. A picture would hold up the main thread until it
    /// has arrived, so cards travel with their title and surface alone.
    private var isKeyboardMoving = false
    private var keyboardObservers: Set<AnyCancellable> = []
    /// How much a popup darkens the main area behind it.
    static let dimming = 0.12

    init() {
        let center = NotificationCenter.default
        for (name, moving) in [(UIResponder.keyboardWillShowNotification, true), (UIResponder.keyboardWillHideNotification, true),
                               (UIResponder.keyboardDidShowNotification, false), (UIResponder.keyboardDidHideNotification, false)] {
            center.publisher(for: name).sink { [weak self] _ in
                MainActor.assumeIsolated { self?.isKeyboardMoving = moving }
            }.store(in: &keyboardObservers)
        }
    }

    // MARK: Geometry

    static func paneArea(in size: CGSize) -> CGRect {
        let side: CGFloat = 10, top: CGFloat = 6, bottom: CGFloat = 10
        guard size.width > side * 2, size.height > top + bottom else { return .zero }
        return CGRect(x: side, y: top, width: size.width - side * 2, height: size.height - top - bottom)
    }

    private func frame(of card: CardPresentation.Card, in area: MainAreaState) -> CGRect? {
        switch card.role {
        case .popup: return PopupMetrics.popupFrame(in: bounds)
        case .pane(let pane):
            let inner = Self.paneArea(in: bounds.size)
            return SplitGeometry(root: area.layout.root, size: inner.size, fractions: area.layout.splitFractionsCGFloat)
                .panes.first { $0.id == pane }?.frame.offsetBy(dx: inner.minX, dy: inner.minY)
        }
    }

    /// The window, sidebar or keyboard changed the main area.
    func canvasChanged(to frame: CGRect) {
        guard canvasFrame != frame else { return }
        // Closing a card being typed in hides the keyboard, which only makes the area taller.
        let onlyHeight = canvasFrame.origin == frame.origin && canvasFrame.width == frame.width
        canvasFrame = frame
        guard onlyHeight else { return settle() }
        cancelTracking()
        retargetArrivals()
    }

    // MARK: Layout changes

    /// Every change to the main area comes through here, before SwiftUI draws it.
    func commit(_ next: MainAreaState, animated: Bool) {
        let previous = area
        area = next
        var state = state
        let uncovered = Set(state.uncovered.map(\.id))
        let change = state.reconcile(with: next)
        guard animated, !bounds.isEmpty, let overlay, overlay.window != nil, let host else {
            state.cancelMoves()
            if state != self.state { self.state = state }
            return settle()
        }
        guard !change.isEmpty else { return retargetArrivals() }
        if let pinched = tracking.pinched, state.card(pinched) == nil, !change.left.contains(where: { $0.id == pinched }) {
            cancelTracking()
        }
        endFading()

        // One the person was typing in gives up the keyboard after this change, outside layout.
        let responder = canvas?.window?.preFirstResponder

        // A card already in the air turns around from where it is. Only a new popup starts at
        // its row. The canvas floats an existing live card from its pane.
        var landing: [(card: CardPresentation.Card, frame: CGRect)] = []
        for card in change.arrived + change.moved {
            guard let target = frame(of: card, in: next) else { continue }
            if reduceMotion {
                removeFlight(card.entry)
            } else if flights[card.entry] != nil {
                landing.append((card, target))
            } else if card.isPopup, change.arrived.contains(card), let source = cue.row, let item = entry(card.entry) {
                flights[card.entry] = CardFlight(entry: item, row: source, iconPack: iconPack, in: overlay, canvas: canvasOrigin)
                landing.append((card, target))
            }
        }
        // Anything else still landing is already in place under the cover.
        let landingEntries = Set(landing.map(\.card.entry))
        for (entry, move) in state.moves where move.leaving == nil && !landingEntries.contains(entry) {
            state.cancelMove(of: entry)
            removeFlight(entry)
        }

        for card in change.left where uncovered.contains(card.id) {
            guard let rest = frame(of: card, in: previous) else { continue }
            let flight: CardFlight
            if let current = flights[card.entry] {
                flight = current
            } else {
                let shown = visible(card, at: rest)
                let picture = prepared?.card == card.id ? prepared?.picture : picture(of: shown, in: host)
                flight = CardFlight(entry: entry(card.entry), picture: picture, frame: shown, iconPack: iconPack,
                                    in: overlay, canvas: canvasOrigin)
                flights[card.entry] = flight
            }
            if let responder, let canvas, rest.contains(responder.middle(in: canvas)) {
                flight.focused = responder
                DispatchQueue.main.async { [weak self] in
                    if self?.state.moves[card.entry]?.leaving != nil { responder.resignFirstResponder() }
                }
            }
            leavingFrames[card.entry] = rest
            let id = state.beginMove(of: card.entry, leaving: card)
            // A closed popup's row shows only once nothing else covers the main area.
            let destination = cue.toSidebar && next.popup == nil ? row(card.entry) : nil
            flight.leave(to: destination, reduceMotion: reduceMotion) { [weak self] in self?.finish(id, card.entry) }
            if destination != nil { followRow(id, of: card) }
        }

        // A card that turned around already carries its picture. Only a cold open needs the still.
        let isCold = landing.contains { flights[$0.card.entry]?.hasPicture == false }
        if !isCold {
            removeCover()
        } else if cover == nil {
            cover = picture(of: bounds, in: host)
            if let cover {
                cover.frame = bounds.offsetBy(dx: canvasOrigin.x, dy: canvasOrigin.y)
                overlay.insertSubview(cover, at: 0)
                dimming = UIView(frame: cover.bounds)
                dimming.backgroundColor = UIColor.black.withAlphaComponent(Self.dimming)
                dimming.alpha = previous.popup == nil ? 0 : 1
                // The picture already has the dimming of a popup that was open.
                if previous.popup == nil { cover.addSubview(dimming) }
            }
        }
        if isCold {
            UIView.animate(withDuration: Motion.duration, delay: 0, options: [.beginFromCurrentState]) { [dimming] in
                dimming.alpha = next.popup == nil ? 0 : 1
            }
        }
        for (card, target) in landing { land(card.entry, at: target, state: &state) }
        for entry in flights.keys where state.moves[entry] == nil { removeFlight(entry) }
        self.state = state
        let hidden = cover == nil ? Set(landing.map(\.card.entry)) : []
        if concealed != hidden { concealed = hidden }
        prepared = nil
        resetTracking()
    }

    /// Closing an entry can sort its row elsewhere. Aim for where the list has put it.
    private func followRow(_ id: Int, of card: CardPresentation.Card) {
        FrameDelay.run(after: 2) { [weak self] in
            guard let self, self.state.moves[card.entry]?.id == id, let flight = self.flights[card.entry],
                  let row = self.row(card.entry), row != flight.target else { return }
            let next = self.state.beginMove(of: card.entry, leaving: card)
            flight.leave(to: row, reduceMotion: false) { [weak self] in self?.finish(next, card.entry) }
        }
    }

    private func land(_ entry: SmartEntry.ID, at target: CGRect, state: inout CardPresentation) {
        guard let flight = flights[entry] else { return }
        let id = state.beginMove(of: entry)
        leavingFrames[entry] = nil
        flight.land(at: target) { [weak self] in self?.finish(id, entry) }
        guard !flight.hasPicture else { return }
        // SwiftUI has drawn the card under the cover two frames from now.
        FrameDelay.run(after: 2) { [weak self] in
            guard let self, self.cover != nil, self.state.moves[entry]?.id == id, let host = self.host,
                  let picture = self.picture(of: target, in: host) else { return }
            flight.show(picture)
        }
    }

    /// The split changed while a card was on its way in.
    private func retargetArrivals() {
        var state = state
        var changed = false
        for (entry, move) in state.moves where move.leaving == nil {
            guard let card = state.card(showing: entry), let target = frame(of: card, in: area),
                  flights[entry]?.target != target else { continue }
            land(entry, at: target, state: &state)
            changed = true
        }
        if changed { self.state = state }
    }

    private func finish(_ id: Int, _ entry: SmartEntry.ID) {
        var state = state
        let leaving = state.moves[entry]?.leaving != nil
        guard state.finishMove(id) else { return }
        let flight = flights.removeValue(forKey: entry), focused = flight?.focused
        leavingFrames[entry] = nil
        self.state = state
        if concealed.contains(entry) { concealed.remove(entry) }
        var over = flight.map { [$0.view] } ?? []
        if let cover, state.moves.values.allSatisfy({ $0.leaving != nil }) {
            over.append(cover)
            self.cover = nil
        }
        fadeOut(over, leaving: leaving)
        // Reopened before it had gone: typing continues, unless the person moved on.
        if let focused, focused.window != nil, state.uncovered.contains(where: { $0.entry == entry }),
           overlay?.window?.preFirstResponder == nil {
            focused.becomeFirstResponder()
        }
    }

    /// Shows the committed layout now: after rotating or leaving the scene.
    func settle() {
        flights.values.forEach { $0.remove() }
        flights = [:]
        endFading()
        leavingFrames = [:]
        removeCover()
        if !concealed.isEmpty { concealed = [] }
        isKeyboardMoving = false
        prepared = nil
        cancelTracking()
        guard !state.moves.isEmpty else { return }
        state.cancelMoves()
    }

    func rename(_ old: SmartEntry.ID, to new: SmartEntry.ID) {
        guard old != new else { return }
        // A terminal can start before its opening animation ends. Finish under the old
        // identity so the cover is released before rename invalidates the completion.
        if let move = state.moves[old] { finish(move.id, old) }
        state.rename(old, to: new)
    }

    private func removeFlight(_ entry: SmartEntry.ID) {
        flights.removeValue(forKey: entry)?.remove()
    }

    private func fadeOut(_ views: [UIView], leaving: Bool) {
        fading += views
        // On opening, keep the picture until the still behind it has gone. On return,
        // fade the whole card into the sidebar row, even when a still is present.
        let duration = leaving ? Motion.duration : Motion.duration * 0.4
        UIView.animate(withDuration: duration, delay: 0, options: .beginFromCurrentState) {
            if leaving { views.forEach { $0.alpha = 0 } }
            else { views.last?.alpha = 0 }
        } completion: { [weak self] _ in
            views.forEach { $0.removeFromSuperview() }
            self?.fading.removeAll { views.contains($0) }
        }
    }

    private func endFading() {
        fading.forEach { $0.removeFromSuperview() }
        fading = []
    }

    private func removeCover() {
        cover?.removeFromSuperview()
        cover = nil
    }

    // MARK: Tracking

    func beginPinch(at point: CGPoint) -> CardPresentation.ID? {
        tracking.scale = 1
        tracking.pinched = state.uncovered.first { frame(of: $0, in: area)?.contains(point) == true }?.id
        return tracking.pinched
    }

    func changePinch(scale: CGFloat) {
        guard tracking.pinched != nil, !reduceMotion else { return }
        // Keep the initial response, then ease toward 80% throughout the pinch.
        let travel = max(0, 1 - scale)
        tracking.scale = 0.8 + 0.2 * exp(-0.65 * travel / 0.2)
    }

    /// Springs the card back. A gesture that goes on afterwards has no target left.
    func cancelTracking() {
        guard tracking.pinched != nil else { return }
        withAnimation(reduceMotion ? nil : Motion.spring) { resetTracking() }
    }

    private func resetTracking() {
        if tracking.pinched != nil { tracking.pinched = nil }
        if tracking.scale != 1 { tracking.scale = 1 }
    }

    // MARK: Focus

    /// The card as a pinch or header swipe has it.
    private func visible(_ card: CardPresentation.Card, at rest: CGRect) -> CGRect {
        let scale = tracking.pinched == card.id ? tracking.scale : 1
        return rest.insetBy(dx: rest.width * (1 - scale) / 2, dy: rest.height * (1 - scale) / 2).offsetBy(dx: swipeOffset, dy: 0)
    }

    /// Gives up the keyboard before a card closes. UIKit resigning it while SwiftUI takes the
    /// view out can cycle back into layout. The flight keeps the view, to focus it again if the
    /// card is reopened before it has gone.
    func releaseFocus(of entry: SmartEntry.ID) -> UIView? {
        guard let card = state.uncovered.first(where: { $0.entry == entry }), let frame = frame(of: card, in: area),
              let canvas, let view = canvas.window?.preFirstResponder else { return nil }
        guard frame.contains(view.middle(in: canvas)) else { return nil }
        // Copying the screen waits for the keyboard's animation once it has started.
        if flights[entry] == nil, let host, let picture = picture(of: visible(card, at: frame), in: host) {
            prepared = (card.id, picture)
        }
        view.resignFirstResponder()
        return view
    }

    func keepFocus(_ view: UIView?, for entry: SmartEntry.ID) {
        if let view { flights[entry]?.focused = view }
    }

    // MARK: Pictures

    /// The view of the controller that hosts the canvas. SwiftUI draws every card in it.
    private var host: UIView? {
        var responder: UIResponder? = canvas
        while let current = responder {
            if let controller = current as? UIViewController { return controller.view }
            responder = current.next
        }
        return nil
    }

    private var canvasOrigin: CGPoint {
        guard let canvas, let overlay else { return .zero }
        return canvas.convert(.zero, to: overlay)
    }

    /// What the main area shows inside `rect` right now. Copying the whole view and cropping it
    /// is several times cheaper than asking UIKit for a large part of it.
    private func picture(of rect: CGRect, in host: UIView) -> UIView? {
        guard !isKeyboardMoving, let canvas, let copy = host.snapshotView(afterScreenUpdates: false) else { return nil }
        let picture = UIView(frame: CGRect(origin: .zero, size: rect.size))
        picture.clipsToBounds = true
        let origin = canvas.convert(rect.origin, to: host)
        copy.frame.origin = CGPoint(x: -origin.x, y: -origin.y)
        picture.addSubview(copy)
        return picture
    }
}

/// One card on its way: a surface, a picture of its content at natural size, and its row's label.
@MainActor
private final class CardFlight {
    let view = UIView()
    private let shadow = UIView()
    private let clip = UIView()
    private let label: UIView
    private var picture: UIView?
    var hasPicture: Bool { picture != nil }
    private let origin: CGPoint
    private(set) var target: CGRect
    weak var focused: UIView?

    private init(entry: SmartEntry?, frame: CGRect, rowHeight: CGFloat, iconPack: any IconPack, in overlay: UIView, canvas: CGPoint) {
        origin = canvas
        target = frame
        let title = UIHostingController(rootView: Group {
            if let entry {
                SmartEntryLabel(entry: entry, selected: false, emphasized: false)
                    .padding(.horizontal, PopupMetrics.titleInset)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .environment(\.iconPack, iconPack)
            }
        })
        title.view.backgroundColor = .clear
        title.safeAreaRegions = []
        label = title.view
        view.isUserInteractionEnabled = false
        view.accessibilityElementsHidden = true
        shadow.backgroundColor = .entryCardBackground
        shadow.layer.cornerCurve = .continuous
        clip.layer.cornerCurve = .continuous
        shadow.layer.shadowColor = UIColor.black.cgColor
        shadow.layer.shadowOpacity = 0.22
        shadow.layer.shadowRadius = 16
        shadow.layer.shadowOffset = CGSize(width: 0, height: 6)
        clip.clipsToBounds = true
        clip.backgroundColor = .entryCardBackground
        clip.layer.borderWidth = 0.5
        clip.layer.borderColor = UIColor.separator.resolvedColor(with: overlay.traitCollection).cgColor
        view.addSubview(shadow)
        view.addSubview(clip)
        clip.addSubview(label)
        overlay.addSubview(view)
        label.frame = CGRect(x: 0, y: 0, width: frame.width, height: rowHeight)
        place(frame)
    }

    /// A card opening from its row.
    convenience init(entry: SmartEntry, row: CGRect, iconPack: any IconPack, in overlay: UIView, canvas: CGPoint) {
        self.init(entry: entry, frame: row, rowHeight: row.height, iconPack: iconPack, in: overlay, canvas: canvas)
        round(CardWindow.sidebarRowRadius)
        shadow.alpha = 0
    }

    /// A card leaving the main area, exactly as it looks now.
    convenience init(entry: SmartEntry?, picture: UIView?, frame: CGRect, iconPack: any IconPack, in overlay: UIView, canvas: CGPoint) {
        self.init(entry: entry, frame: frame, rowHeight: PopupMetrics.headerHeight, iconPack: iconPack, in: overlay, canvas: canvas)
        round(PopupMetrics.cornerRadius)
        guard let picture else { return }
        label.alpha = 0
        let content = Self.withoutEdge(picture)
        self.picture = content
        clip.insertSubview(content, belowSubview: label)
    }

    /// The moving card has its own border and corners. A picture's would show inside a larger one.
    private static func withoutEdge(_ picture: UIView) -> UIView {
        let content = UIView(frame: picture.bounds.insetBy(dx: 1, dy: 1))
        content.clipsToBounds = true
        content.layer.cornerRadius = PopupMetrics.cornerRadius - 1
        picture.frame.origin = CGPoint(x: -1, y: -1)
        content.addSubview(picture)
        return content
    }

    private func place(_ frame: CGRect) {
        view.frame = frame.offsetBy(dx: origin.x, dy: origin.y)
        shadow.frame = view.bounds
        clip.frame = view.bounds
    }

    private func round(_ radius: CGFloat) {
        shadow.layer.cornerRadius = radius
        clip.layer.cornerRadius = radius
    }

    private static let options: UIView.AnimationOptions = [.beginFromCurrentState, .allowUserInteraction]

    private func spring(_ changes: @escaping () -> Void, completion: (() -> Void)? = nil) {
        UIView.animate(springDuration: Motion.duration, bounce: 0, initialSpringVelocity: 0, delay: 0, options: Self.options,
                       animations: changes, completion: { _ in completion?() })
    }

    func land(at frame: CGRect, completion: @escaping () -> Void) {
        target = frame
        spring({
            self.view.transform = .identity
            self.view.alpha = 1
            self.shadow.alpha = 1
            self.place(frame)
            self.round(PopupMetrics.cornerRadius)
        }, completion: completion)
        guard let picture else { return }
        UIView.animate(withDuration: Motion.duration * 0.3, delay: 0, options: Self.options) {
            picture.alpha = 1
            self.label.alpha = 0
        }
    }

    /// The card's real content, once SwiftUI has drawn it. The row's label gives way to its header.
    func show(_ image: UIView) {
        let old = picture, next = Self.withoutEdge(image)
        picture = next
        next.alpha = 0
        clip.insertSubview(next, belowSubview: label)
        UIView.animate(withDuration: Motion.duration * 0.3, delay: 0, options: Self.options) {
            next.alpha = 1
            self.label.alpha = 0
        } completion: { _ in old?.removeFromSuperview() }
    }

    func leave(to row: CGRect?, reduceMotion: Bool, completion: @escaping () -> Void) {
        guard let row, !reduceMotion else {
            spring({
                if !reduceMotion { self.view.transform = CGAffineTransform(scaleX: Motion.inPlacePopupScale, y: Motion.inPlacePopupScale) }
                self.view.alpha = 0
            }, completion: completion)
            return
        }
        target = row
        spring({
            self.place(row)
            self.label.frame = CGRect(origin: .zero, size: row.size)
            self.round(CardWindow.sidebarRowRadius)
            self.shadow.alpha = 0
        }, completion: completion)
        UIView.animate(withDuration: Motion.duration * 0.5, delay: Motion.duration * 0.3, options: Self.options) {
            self.picture?.alpha = 0
            self.label.alpha = 1
        }
    }

    func remove() {
        view.removeFromSuperview()
    }
}

/// Runs once after SwiftUI and Core Animation have drawn some frames.
@MainActor
private final class FrameDelay: NSObject {
    private var remaining: Int
    private let action: () -> Void

    private init(_ frames: Int, _ action: @escaping () -> Void) {
        remaining = frames
        self.action = action
    }

    static func run(after frames: Int, _ action: @escaping () -> Void) {
        let delay = FrameDelay(frames, action)
        CADisplayLink(target: delay, selector: #selector(tick(_:))).add(to: .main, forMode: .common)
    }

    @objc private func tick(_ link: CADisplayLink) {
        remaining -= 1
        guard remaining <= 0 else { return }
        link.invalidate()
        action()
    }
}

extension UIView {
    fileprivate func middle(in view: UIView) -> CGPoint { convert(CGPoint(x: bounds.midX, y: bounds.midY), to: view) }

    var preFirstResponder: UIView? {
        if isFirstResponder { return self }
        for view in subviews { if let found = view.preFirstResponder { return found } }
        return nil
    }
}

/// The view the presenter measures the main area from.
struct CardCanvasAnchor: UIViewRepresentable {
    let window: CardWindow

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        window.canvas = view
        return view
    }

    func updateUIView(_ view: UIView, context: Context) {}
}

/// The layer above the split view that moving cards cross the sidebar in. It takes no input and
/// holds nothing at rest.
struct CardOverlay: UIViewRepresentable {
    let presenter: CardPresenter
    let window: CardWindow
    @Environment(\.iconPack) private var iconPack

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        view.accessibilityElementsHidden = true
        window.overlay = view
        return view
    }

    func updateUIView(_ view: UIView, context: Context) { presenter.iconPack = iconPack }
}
#endif
