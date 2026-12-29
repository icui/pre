#if os(iOS)
import EditorCore
import PreHostUI
import PreWorkspaceUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// The main area: panes in the shared split layout, draggable dividers, stacked popup cards,
/// and the top-center Spotlight-style command palette. Frames come from `SplitGeometry`. Cards
/// that cross the sidebar divider move in `CardPresenter`'s layer above the split view.
struct MainAreaView: View {
    @EnvironmentObject private var model: IPadModel

    var body: some View {
        ZStack(alignment: .top) {
            MainAreaCanvas(cards: model.cards)
                .background(PaneColors.canvasBackground)

            if model.showingCommands {
                CommandPaletteOverlay()
                    .zIndex(10)
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) { WorkspaceCommandBar() }
            if model.workspace != nil { WorkspaceToolbar(model: model) }
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    WorkspaceToolbarOverflow()
                    if model.workspace == nil {
                        Button("Home", systemImage: SmartEntry.Kind.home.symbolName) { model.perform(.home) }
                    }
                    Button("New Window", systemImage: "macwindow.badge.plus") { model.openNewWindow() }
                    Button("Hosts…", systemImage: "server.rack") { model.showHosts() }
                    if model.workspace != nil {
                        Divider()
                        if model.git != nil || model.gitRepositoryError != nil {
                            Button("Changes", systemImage: "arrow.triangle.branch") { model.open(model.git?.changes ?? .changes(count: 0)) }
                        } else if !model.hasGitDirectory {
                            Button("Initialize Git Repository", systemImage: "arrow.triangle.branch") { model.initializeRepository() }
                        }
                        Button("Plan", systemImage: SmartEntry.Kind.plan.symbolName) { model.open(.plan(for: model.plan.document)) }
                        Menu("Tasks", systemImage: "play.circle") { TaskMenuItems() }
                        Button("New Chat", systemImage: "bubble.left") { model.newChat() }
                        Button("New Terminal…", systemImage: "terminal") { model.perform(.newTerminalWithOptions) }
                        Menu("Run On", systemImage: "server.rack") { IPadRunLocationMenu(isHeaded: false) }
                    }
                    Divider()
                    if model.workspace != nil {
                        Button("Find in Files…", systemImage: "magnifyingglass") { model.perform(.findInFiles) }
                        Button("History", systemImage: SmartEntry.Kind.history.symbolName) { model.perform(.showHistory) }
                    }
                    if model.workspace != nil {
                        Menu("Customize Toolbar", systemImage: "slider.horizontal.3") {
                            TitlebarItemToggles(isShown: model.showsToolbarItem, toggle: model.toggleToolbarItem)
                        }
                    }
                    Button("Settings…", systemImage: "gearshape") { model.perform(.settings) }
                    Button("Pre Help", systemImage: "book") { model.perform(.userGuide) }
                } label: {
                    Label("Workspace", systemImage: "ellipsis.circle")
                }
            }
        }
        .hostSyncReview(model.hostSync, drafts: { model.unsavedDrafts(in: $0) }, onApply: { model.refreshContents() })
        .sheet(item: $model.terminalOptions) { IPadTerminalOptionsSheet(options: $0) }
        .alert(model.terminalAlert?.title ?? "",
               isPresented: Binding(get: { model.terminalAlert != nil }, set: { if !$0 { model.terminalAlert = nil } }),
               presenting: model.terminalAlert) { alert in
            switch alert {
            case .busy(let id, _, _):
                Button("End", role: .destructive) { model.closeHostTerminal(id, confirmed: true) }
                Button("Cancel", role: .cancel) {}
            case .unreachable(let id, _):
                Button("Remove from Pre", role: .destructive) { model.forgetHostTerminal(id) }
                Button("Keep", role: .cancel) {}
            }
        } message: { Text($0.message) }
        .alert(model.fileAction?.rawValue ?? "",
               isPresented: Binding(get: { model.fileAction != nil }, set: { if !$0 { model.fileAction = nil } }),
               presenting: model.fileAction) { action in
            if action != .trash { TextField("Name", text: $model.actionName) }
            Button(action.rawValue, role: action == .trash ? .destructive : nil) { model.apply(action) }
            Button("Cancel", role: .cancel) {}
        } message: { action in
            if action == .trash { Text(model.actionURL?.lastPathComponent ?? "") }
        }
        .confirmationDialog(model.conflict.map { "“\($0.lastPathComponent)” changed since you opened it." } ?? "",
                            isPresented: Binding(get: { model.conflict != nil }, set: { if !$0 { model.conflict = nil } }),
                            titleVisibility: .visible) {
            if let url = model.conflict {
                Button("Replace with My Version", role: .destructive) { model.save(url, force: true) }
                Button("Discard My Changes and Reload") { model.reload(url) }
            }
            Button("Cancel", role: .cancel) {}
        }
        .alert(model.newBranchStart.map { "New Branch from \($0.prefix(7))" } ?? "New Branch", isPresented: $model.isCreatingBranch) {
            TextField("Branch name", text: $model.newBranchName)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
            Button("Cancel", role: .cancel) {}
            Button("Create") { model.confirmCreateBranch() }
        } message: {
            Text(model.newBranchStart == nil ? "The branch starts at the current commit. Your changes come along."
                 : "Your uncommitted changes come along when they don’t conflict.")
        }
        .alert("Cherry-Pick Commit", isPresented: $model.isChoosingCherryPick) {
            TextField("Commit hash or branch", text: $model.cherryPickRevision)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
            Button("Cancel", role: .cancel) {}
            Button("Cherry-Pick") { model.cherryPick(model.cherryPickRevision) }
        } message: {
            Text("Enter a commit hash or branch name to apply its commit onto the current branch.")
        }
        .confirmationDialog(model.gitConfirmation?.title ?? "",
                            isPresented: Binding(get: { model.gitConfirmation != nil },
                                                 set: { if !$0 { model.gitConfirmation = nil } }),
                            titleVisibility: .visible,
                            presenting: model.gitConfirmation) { confirmation in
            Button(confirmation.actionTitle, role: .destructive) { model.confirmGitAction(confirmation) }
            Button("Cancel", role: .cancel) {}
        } message: { confirmation in
            Text(confirmation.message)
        }
        .alert(model.gitCredentialRequest.map { "Sign in to \($0.host)" } ?? "",
               isPresented: Binding(get: { model.gitCredentialRequest != nil },
                                    set: { if !$0 { model.gitCredentialRequest = nil } }),
               presenting: model.gitCredentialRequest) { request in
            TextField("User name", text: Binding(get: { model.gitCredentialRequest?.user ?? request.user },
                                                 set: { model.gitCredentialRequest?.user = $0 }))
                .textContentType(.username)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            SecureField("Password or access token", text: Binding(get: { model.gitCredentialRequest?.secret ?? "" },
                                                                  set: { model.gitCredentialRequest?.secret = $0 }))
            Button("Cancel", role: .cancel) {}
            Button("Sign In") { if let current = model.gitCredentialRequest { model.submitCredentials(current) } }
        } message: { request in
            Text(request.refused ? "\(request.host) refused the saved credentials. They’re replaced in the Keychain once the new ones work."
                 : "\(request.host) needs a user name and access token. Pre saves them in this iPad’s Keychain once they work.")
        }
        .gitServerAlert($model.gitServerRequest)
        .confirmationDialog(model.pushRejectedBranch.map { "The remote has commits that “\($0)” doesn’t have." } ?? "",
                            isPresented: Binding(get: { model.pushRejectedBranch != nil },
                                                 set: { if !$0 { model.pushRejectedBranch = nil } }),
                            titleVisibility: .visible) {
            Button("Pull") { model.pull() }
            Button("Force Push", role: .destructive) { model.forcePush() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Pull to bring them in, then push again. Force pushing replaces them with your branch, and they are lost from \(model.git?.status.upstream ?? "the remote").")
        }
    }

    static let space = "PreMainArea"
}

/// The canvas: sibling pane cards, blank slots, dividers and stacked popups, always as the
/// committed layout has them. A card that is leaving keeps its view, hidden, until its picture
/// has gone, so reopening it returns the same editor.
private struct MainAreaCanvas: View {
    @EnvironmentObject private var model: IPadModel
    @ObservedObject var cards: CardPresenter
    @Environment(CardWindow.self) private var window
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Resizes the split while a divider is dragged. The drop commits it; a cancel discards it.
    @GestureState private var dividerDrag: DividerDrag?

    fileprivate struct DividerDrag: Equatable {
        let id: SplitGeometry.Divider.ID
        let fraction: CGFloat
    }

    private struct Placed: Identifiable {
        /// The entry, so a card keeps its view between pane and popup.
        var id: SmartEntry.ID { card.entry }
        let card: CardPresentation.Card
        let frame: CGRect
        var depth = 0
        var order = 0
        var isLeaving = false
    }

    /// Changes that animate: where entries are, not how wide.
    private struct Arrangement: Equatable {
        let root: MainAreaLayout.Node?
        let popups: [SmartEntry.ID]
    }

    var body: some View {
        GeometryReader { proxy in
            let bounds = CGRect(origin: .zero, size: proxy.size)
            let area = CardPresenter.paneArea(in: proxy.size)
            let layout = model.area.layout
            let fractions = layout.splitFractionsCGFloat.merging(dividerDrag.map { [$0.id: $0.fraction] } ?? [:]) { $1 }
            let geometry = SplitGeometry(root: layout.root, size: area.size, fractions: fractions)
            let frames = Dictionary(uniqueKeysWithValues: geometry.panes.map { ($0.id, $0.frame.offsetBy(dx: area.minX, dy: area.minY)) })
            let popups = cards.state.cards.filter(\.isPopup)
            let isDraggingPopup = model.isDraggingPopup
            let panesTakeInput = popups.isEmpty || isDraggingPopup
            let showsFocus = geometry.panes.count > 1

            ZStack(alignment: .topLeading) {
                if geometry.panes.isEmpty, !area.isEmpty {
                    BlankPane(pane: nil)
                        .frame(width: area.width, height: area.height)
                        .overlay { IPadDropHighlight(pane: nil, size: area.size) }
                        .onDrop(of: [.paneEntry], delegate: IPadPaneDropDelegate(pane: nil, size: area.size, model: model))
                        .position(x: area.midX, y: area.midY)
                        .modifier(Covered(isCovered: !panesTakeInput))
                }

                if !popups.isEmpty {
                    Color.black.opacity(isDraggingPopup ? 0 : CardPresenter.dimming)
                        .ignoresSafeArea()
                        .contentShape(.rect)
                        .allowsHitTesting(!isDraggingPopup)
                        .onTapGesture { model.closePopup() }
                        .accessibilityLabel("Dismiss popup")
                        .accessibilityAddTraits(.isButton)
                        .transition(.opacity)
                        .zIndex(isDraggingPopup ? -2 : 1)
                }

                ForEach(geometry.panes.filter { $0.entry == nil }, id: \.id) { slot in
                    let frame = frames[slot.id] ?? .zero
                    BlankPane(pane: slot.id, isFocused: showsFocus && panesTakeInput && layout.focusedPane == slot.id)
                        .frame(width: frame.width, height: frame.height)
                        .overlay { IPadDropHighlight(pane: slot.id, size: frame.size) }
                        .onDrop(of: [.paneEntry], delegate: IPadPaneDropDelegate(pane: slot.id, size: frame.size, model: model))
                        .simultaneousGesture(TapGesture().onEnded { model.focus(slot.id) })
                        .position(x: frame.midX, y: frame.midY)
                        .modifier(Covered(isCovered: !panesTakeInput))
                        .transition(Motion.paneTransition(reduceMotion: reduceMotion))
                        .zIndex(slot.id == layout.focusedPane ? 0.25 : 0)
                }

                ForEach(placed(popups: popups, frames: frames, bounds: bounds)) { item in
                    let pane: MainAreaLayout.PaneID? = if case .pane(let id) = item.card.role { id } else { nil }
                    let isFocusedPane = pane != nil && pane == layout.focusedPane
                    IPadCardView(
                        tracking: cards.tracking,
                        card: item.card,
                        pane: pane,
                        frame: item.frame,
                        bounds: bounds,
                        depth: item.depth,
                        takesInput: !item.isLeaving && (item.card.isPopup ? !isDraggingPopup : panesTakeInput),
                        isHidden: item.isLeaving || (item.card.isPopup && isDraggingPopup),
                        isConcealed: cards.concealed.contains(item.id),
                        // The presenter's layer shows its move; the card itself is already in place.
                        isMoving: cards.state.moves[item.id] != nil,
                        hasFocusBorder: showsFocus && panesTakeInput && isFocusedPane
                    )
                    .zIndex(item.isLeaving || (item.card.isPopup && isDraggingPopup) ? -1
                            : item.card.isPopup ? 2 + Double(item.order) * 0.01
                            // Above the dimming of a popup that is still fading out.
                            : cards.state.moves[item.id] != nil ? 1.5 : (isFocusedPane ? 0.5 : 0))
                }

                ForEach(geometry.dividers) { divider in
                    DividerHandle(divider: divider, origin: area.origin, drag: $dividerDrag)
                        .modifier(Covered(isCovered: !panesTakeInput))
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
            .background { CardCanvasAnchor(window: window) }
            .gesture(MinimizePinchGesture(model: model))
            .coordinateSpace(.named(MainAreaView.space))
            .animation(reduceMotion ? nil : Motion.spring, value: Arrangement(root: layout.root, popups: popups.map(\.entry)))
            .onChange(of: proxy.frame(in: .global), initial: true) { _, frame in
                model.canvasFrame = frame
            }
            .onChange(of: reduceMotion, initial: true) { _, value in
                model.reduceMotion = value
            }
        }
    }

    private func placed(popups: [CardPresentation.Card], frames: [MainAreaLayout.PaneID: CGRect], bounds: CGRect) -> [Placed] {
        let target = PopupMetrics.popupFrame(in: bounds)
        var result: [Placed] = cards.state.cards.compactMap { card in
            guard case .pane(let pane) = card.role else { return nil }
            return frames[pane].map { Placed(card: card, frame: $0) }
        }
        for (index, popup) in popups.enumerated() {
            let depth = popups.count - 1 - index
            guard depth <= PopupMetrics.maxVisibleRecessedDepth else { continue }
            result.append(Placed(card: popup, frame: target, depth: depth, order: index))
        }
        return result + cards.state.leaving.compactMap { card in
            cards.leavingFrames[card.entry].map { Placed(card: card, frame: $0, isLeaving: true) }
        }
    }
}

/// Behind a popup: no taps, menus or VoiceOver focus.
private struct Covered: ViewModifier {
    let isCovered: Bool

    func body(content: Content) -> some View {
        content
            .environment(\.isOccludedByPopup, isCovered)
            .allowsHitTesting(!isCovered)
            .accessibilityHidden(isCovered)
    }
}

/// One card: its surface, content and border at its committed frame, plus the live feedback of
/// a pinch or header swipe.
private struct IPadCardView: View {
    @EnvironmentObject private var model: IPadModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let tracking: CardPresenter.Tracking
    let card: CardPresentation.Card
    let pane: MainAreaLayout.PaneID?
    let frame: CGRect
    let bounds: CGRect
    let depth: Int
    let takesInput: Bool
    let isHidden: Bool
    let isConcealed: Bool
    let isMoving: Bool
    let hasFocusBorder: Bool

    @State private var headerSwipeOffsetX: CGFloat = 0

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: PopupMetrics.cornerRadius)
        let isPopup = card.isPopup
        let isOnTop = takesInput && depth == 0
        let title = model.entry(id: card.entry)?.title ?? "Pane"

        ZStack(alignment: .topLeading) {
            // The shadow is on a bare shape so Core Animation never renders the content for it.
            shape.fill(PaneColors.cardBackground)
                .shadow(color: .black.opacity(isPopup ? 0.22 : 0.10), radius: isPopup ? 16 : 3, y: isPopup ? 6 : 1)
            // The content takes its final size at once and the card reveals it, so an editor or
            // terminal is laid out once, not on every frame.
            Color.clear
                .overlay(alignment: .topLeading) {
                    IPadCardContent(entryID: card.entry, pane: pane, isPopup: isPopup, headerSwipeOffsetX: $headerSwipeOffsetX)
                        .frame(width: frame.width, height: frame.height)
                        .transaction(value: frame.size) { $0.animation = nil }
                }
                .clipShape(shape)
                .modifier(Covered(isCovered: !isOnTop))
            shape.strokeBorder(PaneColors.separator, lineWidth: 0.5)
                .allowsHitTesting(false)
            shape.strokeBorder(Color.accentColor, lineWidth: 1)
                .opacity(hasFocusBorder ? 0.65 : 0)
                .animation(reduceMotion ? nil : Motion.paneOpen, value: hasFocusBorder)
                .allowsHitTesting(false)
            if depth > 0 {
                shape.fill(Color.black.opacity(min(0.06 * Double(depth), 0.18)))
                    .contentShape(shape)
                    .onTapGesture { model.popToPopup(id: card.id) }
                    .accessibilityLabel("Return to \(title)")
                    .accessibilityAddTraits(.isButton)
            }
        }
        .frame(width: frame.width, height: frame.height)
        .overlay { if isOnTop, let pane { IPadDropHighlight(pane: pane, size: frame.size) } }
        .onDrop(of: isOnTop && pane != nil ? [.paneEntry] : [], delegate: IPadPaneDropDelegate(pane: pane, size: frame.size, model: model))
        .gesture(PaneFocusTap(isEnabled: isOnTop && pane != nil) { if let pane { model.focus(pane) } })
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(isPopup ? "Popup" : "Pane"): \(title)")
        .offset(x: isOnTop && !reduceMotion ? headerSwipeOffsetX : 0)
        .scaleEffect(tracking.pinched == card.id ? tracking.scale : 1)
        .scaleEffect(PopupMetrics.stackScale(depth: depth, reduceMotion: reduceMotion), anchor: .top)
        .offset(y: reduceMotion ? 0 : PopupMetrics.stackYOffset(depth: depth, target: frame, bounds: bounds))
        .position(x: frame.midX, y: frame.midY)
        // UIKit and SwiftUI give no touches to a view below 1%.
        .opacity(isHidden ? 0 : isConcealed ? 0.011 : 1)
        .allowsHitTesting(takesInput)
        .accessibilityHidden(isHidden)
        .transaction { if isMoving { $0.animation = nil } }
        .transition(isMoving ? .identity : .asymmetric(insertion: insertion, removal: .identity))
    }

    private var insertion: AnyTransition {
        guard card.isPopup else { return Motion.paneTransition(reduceMotion: reduceMotion) }
        let anchor = UnitPoint(x: bounds.width > 0 ? frame.midX / bounds.width : 0.5,
                               y: bounds.height > 0 ? frame.midY / bounds.height : 0.5)
        return Motion.inPlacePopupTransition(reduceMotion: reduceMotion, anchor: anchor)
    }
}

/// Focuses a pane on tap without taking the touch from its content. A SwiftUI `TapGesture`
/// here, even a simultaneous one, stops `List` rows inside the pane from receiving taps.
private struct PaneFocusTap: UIGestureRecognizerRepresentable {
    let isEnabled: Bool
    let action: () -> Void

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> UITapGestureRecognizer {
        let recognizer = UITapGestureRecognizer()
        recognizer.cancelsTouchesInView = false
        recognizer.delaysTouchesEnded = false
        recognizer.delegate = context.coordinator
        recognizer.isEnabled = isEnabled
        return recognizer
    }

    func updateUIGestureRecognizer(_ recognizer: UITapGestureRecognizer, context: Context) {
        recognizer.isEnabled = isEnabled
    }

    func handleUIGestureRecognizerAction(_ recognizer: UITapGestureRecognizer, context: Context) {
        if recognizer.state == .ended { action() }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
    }
}

/// Draws Mac's translucent accent drop-zone highlight over a pane or empty canvas.
private struct IPadDropHighlight: View {
    @EnvironmentObject private var model: IPadModel
    let pane: MainAreaLayout.PaneID?
    let size: CGSize

    var body: some View {
        if let target = model.dropTarget, target.pane == pane {
            DropZoneHighlight(zone: target.zone, size: size)
        }
    }
}

/// Computes `DropZone` from the pane's `SplitGeometry` size and drives `model.dropTarget`.
private struct IPadPaneDropDelegate: DropDelegate {
    let pane: MainAreaLayout.PaneID?
    let size: CGSize
    let model: IPadModel

    func validateDrop(info: DropInfo) -> Bool {
        info.hasItemsConforming(to: [.paneEntry])
    }

    private func zone(_ info: DropInfo) -> DropZone {
        guard let pane else { return .replace }
        return DropZone.zone(
            dragging: model.draggingEntryID,
            over: pane,
            in: model.area.layout,
            at: info.location,
            size: size
        )
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        let next = IPadModel.DropTarget(pane: pane, zone: zone(info))
        if model.dropTarget != next {
            model.dropTarget = next
        }
        return DropProposal(operation: .move)
    }

    func dropExited(info: DropInfo) {
        if model.dropTarget?.pane == pane {
            model.dropTarget = nil
        }
    }

    func performDrop(info: DropInfo) -> Bool {
        let dropZone = zone(info)
        model.dropTarget = nil
        if let id = model.draggingEntryID {
            return model.drop(id, on: pane, zone: dropZone)
        }
        guard let provider = info.itemProviders(for: [.paneEntry]).first else {
            model.endDrag()
            return false
        }
        let pane = pane
        let model = model
        provider.loadDataRepresentation(forTypeIdentifier: UTType.paneEntry.identifier) { data, _ in
            guard let data, let id = PaneDrag.decodeEntryID(from: data) else {
                DispatchQueue.main.async { model.endDrag() }
                return
            }
            DispatchQueue.main.async {
                model.drop(id, on: pane, zone: dropZone)
            }
        }
        return true
    }
}

/// Shared header, divider and entry content for both docked panes and floating popups on iPad.
private struct IPadCardContent: View {
    @EnvironmentObject private var model: IPadModel
    let entryID: SmartEntry.ID
    let pane: MainAreaLayout.PaneID?
    let isPopup: Bool
    @Binding var headerSwipeOffsetX: CGFloat

    var body: some View {
        let entry = model.entry(id: entryID)
        VStack(spacing: 0) {
            PaneHeader(entry: entry, pane: isPopup ? nil : pane, isPopup: isPopup, swipeOffsetX: $headerSwipeOffsetX)
            Divider()
            EntryContent(entryID: entryID, pane: isPopup ? nil : pane, inPopup: isPopup)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .modifier(PaneHistorySwipe(pane: isPopup ? nil : pane))
        }
    }
}

/// The gap between two panes. Dragging resizes 1:1 and saves on release; a double tap animates
/// back to half.
private struct DividerHandle: View {
    @EnvironmentObject private var model: IPadModel
    let divider: SplitGeometry.Divider
    let origin: CGPoint
    let drag: GestureState<MainAreaCanvas.DividerDrag?>

    var body: some View {
        let width = divider.horizontal ? max(divider.frame.width, 20) : divider.frame.width
        let height = divider.horizontal ? divider.frame.height : max(divider.frame.height, 20)
        Color.clear
            .contentShape(Rectangle())
            .frame(width: width, height: height)
            .position(x: origin.x + divider.frame.midX, y: origin.y + divider.frame.midY)
            .gesture(DragGesture(minimumDistance: 2, coordinateSpace: .named(MainAreaView.space))
                .updating(drag) { value, state, _ in state = .init(id: divider.id, fraction: fraction(value)) }
                .onEnded { model.setSplitFraction(Double(fraction($0)), for: divider.id) })
            .onTapGesture(count: 2) { model.resetSplitFraction(for: divider.id) }
            .hoverEffect(.highlight)
            .accessibilityLabel(divider.horizontal ? "Vertical split divider" : "Horizontal split divider")
            .accessibilityHint("Drag to resize. Double-tap to reset.")
    }

    private func fraction(_ value: DragGesture.Value) -> CGFloat {
        divider.fraction(at: CGPoint(x: value.location.x - origin.x, y: value.location.y - origin.y))
    }
}

/// Horizontal swipe on a pane or popup header with live rubber-band resistance and spring-back
/// on cancel. Leave body drags to text selection and native scroll views.
private struct HeaderSwipe: ViewModifier {
    @EnvironmentObject private var model: IPadModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let target: CardSwipeTarget?
    @Binding var offsetX: CGFloat
    let perform: (CardSwipeTarget.Action) -> Void
    @GestureState private var active = false
    @State private var tracker = SwipeTracker()
    @State private var fired = false

    private static let maxOffset: CGFloat = 24

    func body(content: Content) -> some View {
        content.simultaneousGesture(DragGesture(minimumDistance: 6)
            .updating($active) { _, active, _ in active = true }
            .onChanged { value in
                guard !fired, model.draggingEntryID == nil else { return }
                tracker.move(dx: value.translation.width - tracker.travelX,
                             dy: value.translation.height - tracker.travelY)
                if let action = target?.action(for: tracker, releasing: false) {
                    fired = true
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    fire(action)
                } else if tracker.axis == .horizontal {
                    offsetX = dampedOffset(for: tracker.travelX)
                }
            }
            .onEnded { _ in
                if !fired, model.draggingEntryID == nil,
                   let action = target?.action(for: tracker, releasing: true) {
                    fired = true
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    fire(action)
                } else {
                    springBack()
                }
            })
            .onChange(of: active) {
                if !active {
                    tracker = SwipeTracker()
                    fired = false
                    if offsetX != 0 { springBack() }
                }
            }
    }

    private func fire(_ action: CardSwipeTarget.Action) {
        model.cards.swipeOffset = reduceMotion ? 0 : offsetX
        offsetX = 0
        perform(action)
        model.cards.swipeOffset = 0
    }

    private func dampedOffset(for travelX: Double) -> CGFloat {
        // Pane headers only float on left swipe; resist rightward drags strongly.
        if case .paneTitle = target, travelX > 0 {
            return min(CGFloat(travelX) * 0.12, 6)
        }
        let sign: CGFloat = travelX < 0 ? -1 : 1
        let magnitude = CGFloat(abs(travelX))
        let damped = Self.maxOffset * (1 - exp(-magnitude / 38))
        return sign * damped
    }

    private func springBack() {
        withAnimation(reduceMotion ? nil : Motion.spring) {
            offsetX = 0
        }
    }
}

/// The canvas survives the card's removal. Trackpad transforms can have no touches,
/// so use the recognizer's local location once and wait for UIKit to finish delivery.
private struct MinimizePinchGesture: UIGestureRecognizerRepresentable {
    let model: IPadModel

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> UIPinchGestureRecognizer {
        let recognizer = UIPinchGestureRecognizer()
        recognizer.delegate = context.coordinator
        return recognizer
    }

    func handleUIGestureRecognizerAction(_ recognizer: UIPinchGestureRecognizer, context: Context) {
        let coordinator = context.coordinator, cards = model.cards
        switch recognizer.state {
        case .began:
            coordinator.tracker = PinchTracker()
            coordinator.target = model.draggingEntryID == nil ? cards.beginPinch(at: context.converter.localLocation) : nil
        case .changed:
            guard let target = coordinator.target, cards.tracking.pinched == target else { return }
            if coordinator.tracker.move(recognizer.scale - 1 - coordinator.tracker.magnification) {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
            }
            cards.changePinch(scale: recognizer.scale)
        case .ended, .cancelled, .failed:
            guard let target = coordinator.target else { return }
            coordinator.target = nil
            // Something else closed, replaced or took over the card.
            guard cards.tracking.pinched == target else { return }
            guard recognizer.state == .ended, recognizer.scale <= 1 - PinchTracker.threshold else { return cards.cancelTracking() }
            // The card stays at this size until it goes, so it leaves from where the fingers left it.
            DispatchQueue.main.async { [model] in model.minimizeCard(target) }
        default:
            break
        }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var tracker = PinchTracker()
        var target: CardPresentation.ID?

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard let pinch = gestureRecognizer as? UIPinchGestureRecognizer, let view = pinch.view else { return true }
            return !view.previewTakesPinch(at: pinch.location(in: view), scale: pinch.scale)
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
    }
}

extension UIView {
    var enclosingCell: UIView? {
        var cursor = superview
        while let current = cursor {
            if current is UICollectionViewCell || current is UITableViewCell { return current }
            cursor = current.superview
        }
        return nil
    }
}

/// Native `UIDragInteraction` attached to a sidebar row, pane header, or popup header so both
/// touch-and-hold and pointer drags start cleanly and always notify `onEndDrag` even when
/// cancelled (keeping `draggingEntryID` and dragged popups from getting stuck).
struct IPadEntryDragSource: UIViewRepresentable {
    let entryID: SmartEntry.ID
    var sidebarPreview: ((UIView) -> UIDragPreview?)?
    let onBeginDrag: () -> Void
    let onEndDrag: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    func makeUIView(context: Context) -> AnchorView {
        let view = AnchorView()
        view.onAttach = { [weak coordinator = context.coordinator] anchor, host in
            coordinator?.attach(anchor: anchor, to: host)
        }
        return view
    }

    func updateUIView(_ uiView: AnchorView, context: Context) {
        context.coordinator.parent = self
        uiView.onAttach = { [weak coordinator = context.coordinator] anchor, host in
            coordinator?.attach(anchor: anchor, to: host)
        }
        if let host = uiView.superview {
            context.coordinator.attach(anchor: uiView, to: host)
        }
    }

    static func dismantleUIView(_ uiView: AnchorView, coordinator: Coordinator) {
        coordinator.detach()
    }

    final class AnchorView: UIView {
        var onAttach: ((UIView, UIView) -> Void)?

        override init(frame: CGRect) {
            super.init(frame: frame)
            isUserInteractionEnabled = false
            backgroundColor = .clear
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError() }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window != nil, let host = superview {
                onAttach?(self, host)
            }
        }
    }

    @MainActor
    final class Coordinator: NSObject, UIDragInteractionDelegate {
        var parent: IPadEntryDragSource
        private weak var anchorView: UIView?
        private weak var hostView: UIView?
        private lazy var interaction: UIDragInteraction = {
            let drag = UIDragInteraction(delegate: self)
            drag.isEnabled = true
            return drag
        }()

        init(parent: IPadEntryDragSource) {
            self.parent = parent
        }

        func attach(anchor: UIView, to host: UIView) {
            // SwiftUI hosts the list context menu on the cell. Share its hit area
            // so a held row can transition from the menu into a native drag.
            let host = parent.sidebarPreview != nil ? (anchor.enclosingCell ?? host) : host
            anchorView = parent.sidebarPreview != nil ? host : anchor
            guard hostView !== host else { return }
            detach()
            host.addInteraction(interaction)
            if parent.sidebarPreview == nil {
                CompactMenuPresenter.attachCoordinatedInteraction(to: host)
            }
            hostView = host
        }

        func detach() {
            if let hostView {
                hostView.removeInteraction(interaction)
            }
            hostView = nil
        }

        func dragInteraction(_ interaction: UIDragInteraction, itemsForBeginning session: UIDragSession) -> [UIDragItem] {
            if let anchorView, let hostView {
                let hitRect = anchorView.convert(anchorView.bounds, to: hostView)
                if !hitRect.contains(session.location(in: hostView)) {
                    return []
                }
            }
            let item = UIDragItem(itemProvider: PaneDrag.itemProvider(for: parent.entryID))
            item.localObject = parent.entryID
            return [item]
        }

        func dragInteraction(_ interaction: UIDragInteraction, previewForLifting item: UIDragItem,
                             session: UIDragSession) -> UITargetedDragPreview? {
            guard let cell = hostView else { return nil }
            guard let preview = parent.sidebarPreview?(cell) else {
                return UITargetedDragPreview(view: cell)
            }
            // Use the compact label from lift onward, including the handoff from the menu.
            let target = UIDragPreviewTarget(container: cell, center: session.location(in: cell))
            return UITargetedDragPreview(view: preview.view, parameters: preview.parameters, target: target)
        }

        func dragInteraction(_ interaction: UIDragInteraction, sessionWillBegin session: UIDragSession) {
            parent.onBeginDrag()
        }

        func dragInteraction(_ interaction: UIDragInteraction, session: UIDragSession, didEndWith operation: UIDropOperation) {
            parent.onEndDrag()
        }
    }
}

/// The iPad's pane and popup header. Its controls and sizes come from `PreWorkspaceUI`, as on the
/// Mac; the title drag, swipe, layout menu and narrow-pane menu are its own.
private struct PaneHeader: View {
    @EnvironmentObject private var model: IPadModel
    let entry: SmartEntry?
    let pane: MainAreaLayout.PaneID?
    let isPopup: Bool
    @Binding var swipeOffsetX: CGFloat

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                history
                draggableTitle.frame(minWidth: 94, idealWidth: 94)
                status
                fileModePicker
                Group {
                    saveButton
                    entryControls
                    cardControls
                }
                .paneHeaderButtons()
            }
            HStack(spacing: 8) {
                draggableTitle
                status
                Menu {
                    historyMenuItems
                    fileModeMenuItem
                    saveButton
                    entryControls
                    cardControls
                } label: {
                    Label("Pane Actions", systemImage: "ellipsis.circle").labelStyle(.iconOnly)
                }
                .menuStyle(.button)
                .buttonStyle(FlatToolbarButtonStyle(elevatesWhenPressed: true))
                .font(PopupMetrics.headerControlFont)
            }
        }
        .padding(.horizontal, PopupMetrics.titleInset)
        .frame(height: PopupMetrics.headerHeight)
        .contentShape(Rectangle())
        .modifier(HeaderSwipe(
            target: pane == nil ? .popup : entry.map { .paneTitle($0.id) },
            offsetX: $swipeOffsetX
        ) { action in
            switch action {
            case .expand: model.expandPopup()
            case .dismiss: model.closePopup()
            case .floatPane(let id):
                if let entry, entry.id == id { model.showPopup(entry) }
            default: break
            }
        })
        .compactContextMenu(highlight: .fill) {
            if let entry {
                IPadPaneHeaderContextMenu.items(for: entry, pane: pane, isPopup: isPopup, model: model)
            }
        }
    }

    private var draggableTitle: some View {
        let isProvisional = pane.map { model.area.layout.isProvisional($0) } ?? false
        return Group {
            if let entry, let terminal = model.hostTerminal(entry.id) {
                HostTerminalPaneTitle(entry: entry, remote: terminal.remote, provisional: isProvisional)
            } else {
                PaneTitle(entry: entry, provisional: isProvisional)
            }
        }
        .foregroundStyle(.primary)
        .frame(maxWidth: .infinity, minHeight: PopupMetrics.headerHeight, alignment: .leading)
        .contentShape(Rectangle())
        .background {
            if let entry {
                IPadEntryDragSource(
                    entryID: entry.id,
                    onBeginDrag: { model.beginDrag(entry.id, isPopup: isPopup) },
                    onEndDrag: { model.endDrag() }
                )
            }
        }
        .onTapGesture(count: 2) { if let pane { model.commitProvisional(pane) } }
    }

    @ViewBuilder private var status: some View {
        if let entry, let terminal = model.hostTerminal(entry.id) { HostTerminalStatus(terminal.remote) }
        if let entry, let session = model.chats.session(entry.id), model.showsPaneHeaderItem(.chatUsage),
           let account = model.usageAccount(session) {
            AgentUsageBadge(provider: session.provider, account: account, modelValue: model.chatModel(session).option.value,
                            refresh: { model.refreshHostUsage(for: session.provider, account: account, trigger: $0) },
                            showAllProviders: { model.showAgentSetting(SettingKey<String>.agentDefaultProvider.rawValue) })
                .font(PopupMetrics.headerControlFont)
        }
    }

    /// Back and Forward: tap to step, press and hold for the history, as on the Mac.
    @ViewBuilder private var history: some View {
        if let pane, model.showsHistoryButtons(in: pane) {
            HStack(spacing: 0) {
                historyButton("Back", systemImage: "chevron.left", pane: pane, forward: false)
                historyButton("Forward", systemImage: "chevron.right", pane: pane, forward: true)
            }
            .menuStyle(.button)
            .buttonStyle(FlatToolbarButtonStyle(width: 25))
            .labelStyle(.iconOnly)
            .font(PopupMetrics.headerControlFont)
        }
    }

    private func historyButton(_ title: String, systemImage: String, pane: MainAreaLayout.PaneID, forward: Bool) -> some View {
        let destinations = model.destinations(in: pane, forward: forward)
        return Menu {
            ForEach(destinations, id: \.offset) { destination in
                Button(destination.title) { model.navigate(in: pane, offset: destination.offset) }
            }
        } label: {
            Label(title, systemImage: systemImage)
        } primaryAction: {
            if let next = destinations.first { model.navigate(in: pane, offset: next.offset) }
        }
        .menuOrder(.fixed)
        .disabled(destinations.isEmpty)
        .accessibilityLabel(title)
    }

    @ViewBuilder private var historyMenuItems: some View {
        if let pane, model.showsHistoryButtons(in: pane) {
            let back = model.destinations(in: pane, forward: false).first
            let forward = model.destinations(in: pane, forward: true).first
            Button("Back", systemImage: "chevron.left") { if let back { model.navigate(in: pane, offset: back.offset) } }
                .disabled(back == nil)
            Button("Forward", systemImage: "chevron.right") { if let forward { model.navigate(in: pane, offset: forward.offset) } }
                .disabled(forward == nil)
        }
    }

    @ViewBuilder private var fileModePicker: some View { fileModes(.capsule).fixedSize() }

    @ViewBuilder private var fileModeMenuItem: some View { fileModes(.menu) }

    /// The view modes for a file, with Local and Remote while a host's version differs, or for a remote diff.
    @ViewBuilder private func fileModes(_ style: FileVersionPicker.Style) -> some View {
        if let entry, model.showsPaneHeaderItem(.fileModes) {
            if let ref = SmartEntry.RemoteDiff(entry.id) {
                let modes = FileViewMode.hostModes(canPreview: model.canPreviewText(URL(filePath: ref.path)), isOutside: ref.isOutside)
                if modes.count > 1 {
                    plainModes(modes, style, Binding(get: { model.hostModes[entry.id] ?? ref.defaultMode }, set: { model.hostModes[entry.id] = $0 }))
                }
            } else if entry.kind == .file, let url = entry.url {
                let modes: [FileViewMode] = model.canPreview(url) ? [.file, .preview] : [.file]
                let selection = Binding<FileViewMode>(
                    get: { model.hostModes[entry.id] ?? (model.previews.contains(url) ? .preview : .file) },
                    set: {
                        model.hostModes[entry.id] = $0.isHostView ? $0 : nil
                        if $0 == .preview { model.previews.insert(url) } else if $0 == .file { model.previews.remove(url) }
                    }
                )
                if let path = model.syncedPath(of: entry), let root = model.git?.root, let sync = model.hostSync {
                    FileVersionPicker(state: model.remoteChanges, sync: sync, path: path, root: root, chosenHost: model.runHost?.id,
                                      modes: modes, canPreview: model.canPreviewText(url), change: nil, style: style, selection: selection)
                } else if modes.count > 1 {
                    plainModes(modes, style, selection)
                }
            }
        }
    }

    @ViewBuilder private func plainModes(_ modes: [FileViewMode], _ style: FileVersionPicker.Style, _ selection: Binding<FileViewMode>) -> some View {
        switch style {
        case .capsule: FileModePicker(modes: modes, selection: selection)
        case .menu: FileModeMenuItems(modes: modes, selection: selection)
        }
    }

    @ViewBuilder private var saveButton: some View {
        if let url = entry?.url, model.buffers[url]?.isEdited == true {
            PaneHeaderButton("Save", systemImage: "square.and.arrow.down") { model.save(url) }
        }
    }

    @ViewBuilder private var entryControls: some View {
        if let entry, entry.kind.showsExplorer, let url = entry.url {
            ExplorerHeaderControls(shows: model.showsPaneHeaderItem) {
                model.begin(.file, at: url)
            } newFolder: {
                model.begin(.folder, at: url)
            }
        } else if let entry, entry.kind == .build {
            let task = model.configuredTask(for: entry.id)
            // Without a host, the pane itself asks for one.
            let start: (() -> Void)? = if let task, model.taskHost != nil { { model.runTask(task) } } else { nil }
            TaskHeaderControls(
                run: model.taskRuns.run(entry.id),
                runTitle: model.taskHost?.title("Run Task") ?? "Run Task",
                editTitle: "Edit tasks.json",
                canRerun: !model.startingRemoteReruns.contains(entry.id),
                shows: model.showsPaneHeaderItem,
                start: start,
                stop: { model.stopTask(entry.id) },
                rerun: { model.rerunTask(entry.id) },
                showProblems: { model.showProblems() },
                edit: task == nil ? nil : { model.editWorkspaceTasks() }
            )
        }
    }

    @ViewBuilder private var cardControls: some View {
        if let pane { LayoutMenu(pane: pane) }
        PaneHeaderCardControls(
            isPopup: isPopup,
            shows: model.showsPaneHeaderItem,
            minimize: pane.map { pane in { model.minimizePane(pane) } },
            expand: isPopup ? { model.expandPopup() } : nil,
            close: { if isPopup { model.closePopup() } else if let pane { model.close(pane) } }
        )
    }
}

@MainActor
private enum IPadPaneHeaderContextMenu {
    static func items(for entry: SmartEntry, pane: MainAreaLayout.PaneID?, isPopup: Bool, model: IPadModel) -> [ContextMenuItem] {
        var result: [ContextMenuItem] = []
        let decorated = model.pinned(entry)
        if let url = entry.url, entry.kind == .file || entry.kind.showsExplorer {
            let canonical = FileNode.canonical(url)
            let enclosing = model.enclosingFolders(for: canonical)
            let relative = model.relativePath(for: canonical)

            if entry.kind == .file {
                result.append(.button(
                    EditorCommand.openContainingFolder.descriptor.title,
                    systemImage: "folder",
                    disabled: !model.canOpenContainingFolder(canonical)
                ) {
                    model.openContainingFolder(canonical)
                })

                if !enclosing.isEmpty {
                    result.append(.submenu("Enclosing Folders", systemImage: "folder") {
                        enclosingFolderItems(enclosing, model: model)
                    })
                }

                result.append(.button("Copy Path", systemImage: "doc.on.doc") {
                    model.copyToPasteboard(canonical.path)
                })
                if let relative {
                    result.append(.button("Copy Relative Path", systemImage: "doc.on.doc") {
                        model.copyToPasteboard(relative)
                    })
                }

                if model.canMutateFileItem(canonical) {
                    result.append(.divider)
                    result.append(.button(EditorCommand.renameFile.descriptor.title, systemImage: "pencil") {
                        model.begin(.rename, at: canonical)
                    })
                    result.append(.button(EditorCommand.duplicateFile.descriptor.title, systemImage: "plus.square.on.square") {
                        model.begin(.duplicate, at: canonical)
                    })
                    result.append(.button(EditorCommand.moveToTrash.descriptor.title, systemImage: "trash", role: .destructive) {
                        model.begin(.trash, at: canonical)
                    })
                }
            } else {
                result.append(.button(
                    "Open Enclosing Folder",
                    systemImage: "folder",
                    disabled: !model.canOpenEnclosingFolder(canonical)
                ) {
                    model.openEnclosingFolder(canonical)
                })

                if !enclosing.isEmpty {
                    result.append(.submenu("Enclosing Folders", systemImage: "folder") {
                        enclosingFolderItems(enclosing, model: model)
                    })
                }

                result.append(.button("Copy Path", systemImage: "doc.on.doc") {
                    model.copyToPasteboard(canonical.path)
                })
                if let relative {
                    result.append(.button("Copy Relative Path", systemImage: "doc.on.doc") {
                        model.copyToPasteboard(relative)
                    })
                }

                if entry.kind == .mainFolder {
                    result.append(.button(
                        "Open .pre Folder",
                        systemImage: "folder",
                        disabled: !model.canOpenPreFolder(main: canonical)
                    ) {
                        model.openPreFolder(main: canonical)
                    })
                }

                result.append(.divider)
                result.append(.button("New File…", systemImage: "doc.badge.plus") {
                    model.begin(.file, at: canonical)
                })
                result.append(.button(EditorCommand.newFolder.descriptor.title, systemImage: "folder.badge.plus") {
                    model.begin(.folder, at: canonical)
                })

                if model.canMutateFileItem(canonical) {
                    result.append(.divider)
                    result.append(.button(EditorCommand.renameFile.descriptor.title, systemImage: "pencil") {
                        model.begin(.rename, at: canonical)
                    })
                    result.append(.button(EditorCommand.duplicateFile.descriptor.title, systemImage: "plus.square.on.square") {
                        model.begin(.duplicate, at: canonical)
                    })
                    result.append(.button(EditorCommand.moveToTrash.descriptor.title, systemImage: "trash", role: .destructive) {
                        model.begin(.trash, at: canonical)
                    })
                }
            }

            result.append(.divider)
        } else if entry.kind == .terminal, let remote = model.hostTerminal(entry.id)?.remote {
            let remotePath = remote.terminal?.directory ?? remote.record.path
            result.append(.button("Copy Remote Path", systemImage: "doc.on.doc") {
                model.copyToPasteboard(remotePath)
            })
            result.append(.divider)
        }

        let keepPaneAction: (@MainActor () -> Void)? = (!isPopup && pane.map { model.area.layout.isProvisional($0) } == true)
            ? { @MainActor in if let pane { model.commitProvisional(pane) } }
            : nil
        let minimizeAction: (@MainActor () -> Void)? = (!isPopup && pane != nil) ? { @MainActor in if let pane { model.minimizePane(pane) } } : nil
        let expandAction: (@MainActor () -> Void)? = isPopup ? { @MainActor in model.expandPopup() } : nil
        let canPin = model.canTogglePin(decorated)
        let togglePinAction: (@MainActor () -> Void)? = canPin ? { @MainActor in model.togglePin(decorated) } : nil
        let closeSplitAction: (@MainActor () -> Void)? = (!isPopup && pane != nil) ? { @MainActor in if let pane { model.close(pane, collapseSlot: true) } } : nil

        let emptyPanePinURL = entry.kind.showsExplorer && model.workspace != nil ? entry.url : nil
        result.append(contentsOf: ContextMenuItem.paneControls(
            isPopup: isPopup,
            keepPane: keepPaneAction,
            minimize: minimizeAction,
            expand: expandAction,
            isPinnedInSidebar: canPin ? decorated.isPersistent : nil,
            toggleSidebarPin: togglePinAction,
            isPinnedToEmptyPane: emptyPanePinURL.map { model.isFolderPinnedToEmptyPane($0) },
            toggleEmptyPanePin: emptyPanePinURL.map { url in { @MainActor in model.toggleEmptyPanePinnedFolder(url) } },
            close: {
                if isPopup { model.closePopup() }
                else if let pane { model.close(pane) }
            },
            canCloseSplit: model.area.layout.slots.count > 1,
            closeSplit: closeSplitAction
        ))
        result.append(.divider)
        result.append(.submenu(title: "Show in Header", systemImage: "slider.horizontal.3",
                               items: PaneHeaderItem.items(for: entry.kind, isPopup: isPopup).map { item in
            .toggle(title: item.title, isOn: model.showsPaneHeaderItem(item)) { model.togglePaneHeaderItem(item) }
        }))
        return result
    }

    private static func enclosingFolderItems(_ enclosing: [FileOperations.EnclosingFolder], model: IPadModel) -> [ContextMenuItem] {
        enclosing.map { item in
            .button(
                ContextMenuLabels.enclosingFolderDisplayName(for: item.folder),
                systemImage: ContextMenuLabels.enclosingFolderSymbol(for: item.folder),
                disabled: !FileManager.default.fileExists(atPath: item.folder.path)
            ) {
                model.openFolder(item.folder)
            }
        }
    }
}

private struct LayoutMenu: View {
    @EnvironmentObject private var model: IPadModel
    let pane: MainAreaLayout.PaneID

    var body: some View {
        Menu {
            Button("Split Right", systemImage: "rectangle.righthalf.inset.filled") { split(.right) }
            Button("Split Left", systemImage: "rectangle.lefthalf.inset.filled") { split(.left) }
            Button("Split Above", systemImage: "rectangle.tophalf.inset.filled") { split(.top) }
            Button("Split Below", systemImage: "rectangle.bottomhalf.inset.filled") { split(.bottom) }
            if !model.area.layout.splitFractions.isEmpty {
                Divider()
                Button("Reset Split Sizes", systemImage: "equal.square") { model.perform(.resetSplitSizes) }
            }
            if model.area.layout.slots.count > 1 {
                Divider()
                Button("Close Split", systemImage: "xmark.rectangle") { model.close(pane, collapseSlot: true) }
            }
        } label: {
            Label("Layout", systemImage: "ellipsis")
        }
        .menuStyle(.button)
    }

    private func split(_ edge: MainAreaLayout.Edge) {
        model.focus(pane)
        model.split(edge)
    }
}

/// Structured empty slot matching Mac's `BlankSlotLeaf`: top utility bar (Restore last closed,
/// layout menu, Remove Empty Pane) plus centered launcher tile grid and Recent entries list.
private struct BlankPane: View {
    @EnvironmentObject private var model: IPadModel
    @Environment(\.iconPack) private var iconPack
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let pane: MainAreaLayout.PaneID?
    var isFocused: Bool = false

    private func shortcutItem() -> ContextMenuItem {
        .emptyPaneShortcuts(
            available: IPadModel.emptyPaneShortcutChoices,
            chosen: model.chosenEmptyPaneShortcuts,
            columns: model.emptyPaneShortcutColumns,
            onToggle: { model.toggleEmptyPaneShortcut($0) },
            onSetColumns: { model.setEmptyPaneShortcutColumns($0) }
        )
    }

    /// The ⋯ menu: the context menu without Restore, which has its own button beside it.
    private func layoutMenu(_ pane: MainAreaLayout.PaneID, canRemove: Bool) -> some View {
        Menu {
            EmptyPaneContextMenuItems(
                restoreTitle: nil,
                onRestore: {},
                onSplit: { split($0, from: pane) },
                canResetSplits: !model.area.layout.splitFractions.isEmpty,
                onResetSplits: { model.perform(.resetSplitSizes) },
                canRemove: canRemove,
                onRemove: { model.close(pane, collapseSlot: true) }
            ) {
                Divider()
                EmptyPaneShortcutsMenu(
                    available: IPadModel.emptyPaneShortcutChoices,
                    chosen: model.chosenEmptyPaneShortcuts,
                    columns: model.emptyPaneShortcutColumns,
                    onToggle: { model.toggleEmptyPaneShortcut($0) },
                    onSetColumns: { model.setEmptyPaneShortcutColumns($0) }
                )
            }
        } label: {
            Label("Layout Options", systemImage: "ellipsis")
        }
        .menuStyle(.button)
    }

    private func split(_ edge: MainAreaLayout.Edge, from pane: MainAreaLayout.PaneID) {
        model.focus(pane)
        model.split(edge)
    }

    var body: some View {
        let restore = pane.flatMap { model.restorableEntry(for: $0) }
        let recent = model.blankSlotRecentEntries(restorableID: restore?.entry.id, limit: 8)
        let canRemove = pane != nil && model.area.layout.slots.count > 1
        let shortcuts = model.emptyPaneShortcuts
        let pinnedFolders = model.emptyPanePinnedFolders
        let totalTiles = shortcuts.count + pinnedFolders.count
        let activeColumns = min(model.emptyPaneShortcutColumns, max(1, totalTiles))

        GeometryReader { proxy in
            let size = proxy.size
            let showLauncher = size.width >= 180 && size.height >= 150
            let showRecent = !recent.isEmpty && size.width >= 220 && size.height >= 220
            let compactTiles = size.width < 240
            let tileSpacing: CGFloat = 8
            let minTileWidth: CGFloat = compactTiles ? 44 : 74
            let maxLauncherWidth = max(420, CGFloat(activeColumns) * 99 + CGFloat(activeColumns - 1) * tileSpacing)
            let availableWidth = min(maxLauncherWidth, max(0, size.width - 40))
            let maxFittingColumns = max(1, Int((availableWidth + tileSpacing) / (minTileWidth + tileSpacing)))
            let gridColumns = min(activeColumns, maxFittingColumns)

            ZStack {
                RoundedRectangle(cornerRadius: PopupMetrics.cornerRadius, style: .continuous)
                    .fill(Color.secondary.opacity(isFocused ? 0.08 : 0.04))
                    .overlay {
                        RoundedRectangle(cornerRadius: PopupMetrics.cornerRadius, style: .continuous)
                            .strokeBorder(style: StrokeStyle(lineWidth: 1, dash: [5, 4]))
                            .foregroundStyle(.tertiary)
                            .opacity(isFocused ? 0 : 1)
                    }
                    .overlay {
                        RoundedRectangle(cornerRadius: PopupMetrics.cornerRadius, style: .continuous)
                            .strokeBorder(Color.accentColor, lineWidth: 1)
                            .opacity(isFocused ? 0.65 : 0)
                            .allowsHitTesting(false)
                    }
                    .animation(reduceMotion ? nil : Motion.paneOpen, value: isFocused)

                VStack(spacing: 0) {
                    // Zone A: Top utility bar (Restore last closed + Layout + Close Split)
                    if let pane {
                        HStack(spacing: 8) {
                            if let restore {
                                Button {
                                    model.restoreBlankSlot(pane)
                                } label: {
                                    HStack(spacing: 5) {
                                        Image(systemName: "arrow.uturn.backward")
                                            .font(.system(size: 11, weight: .medium))
                                        if size.width >= 230 {
                                            Text(restore.entry.title)
                                                .font(.system(size: 12, weight: .medium))
                                                .lineLimit(1)
                                                .truncationMode(.middle)
                                        } else if size.width >= 170 {
                                            Text("Restore")
                                                .font(.system(size: 12, weight: .medium))
                                        }
                                    }
                                    .frame(maxWidth: max(80, size.width - 100), alignment: .leading)
                                }
                                .buttonStyle(FlatToolbarButtonStyle(flexibleWidth: true))
                                .accessibilityLabel("Restore \(restore.entry.title)")
                            }
                            Spacer(minLength: 4)
                            Group {
                                layoutMenu(pane, canRemove: canRemove)
                                if canRemove {
                                    PaneHeaderButton("Remove Empty Pane", systemImage: "xmark") {
                                        model.close(pane, collapseSlot: true)
                                    }
                                }
                            }
                            .paneHeaderButtons()
                        }
                        .padding(.horizontal, PopupMetrics.titleInset)
                        .frame(height: PopupMetrics.headerHeight)
                    }

                    // Zone B: Centered launcher tile grid + Recent entries
                    Spacer(minLength: 8)
                    VStack(spacing: 16) {
                        if showLauncher, totalTiles > 0 {
                            let columns = Array(
                                repeating: GridItem(.flexible(minimum: minTileWidth), spacing: tileSpacing),
                                count: gridColumns
                            )
                            LazyVGrid(columns: columns, alignment: .leading, spacing: tileSpacing) {
                                ForEach(shortcuts, id: \.self) { shortcut in
                                    EmptyPaneTile(title: shortcut.buttonTitle, tooltip: shortcut.title,
                                                  glyph: shortcut.glyph(in: iconPack), compact: compactTiles) {
                                        model.runEmptyPaneShortcut(shortcut, pane: pane)
                                    }
                                }
                                ForEach(pinnedFolders) { folder in
                                    EmptyPaneTile(title: folder.title,
                                                  tooltip: folder.url.flatMap { model.relativePath(for: $0) } ?? folder.title,
                                                  glyph: .sfSymbol(folder.kind.symbolName), compact: compactTiles) {
                                        model.openInBlankSlot(folder, pane: pane)
                                    }
                                    .compactContextMenu(highlight: .rounded) {
                                        ContextMenuItem.button("Open", systemImage: "arrow.up.forward.square") {
                                            model.openInBlankSlot(folder, pane: pane)
                                        }
                                        if let url = folder.url {
                                            ContextMenuItem.emptyPanePin(isPinned: true) {
                                                model.toggleEmptyPanePinnedFolder(url)
                                            }
                                        }
                                    }
                                }
                            }
                        }

                        if showRecent {
                            let maxCount = size.height >= 420 ? 8 : (size.height >= 320 ? 5 : 3)
                            let visibleRecent = Array(recent.prefix(maxCount))
                            VStack(alignment: .leading, spacing: 6) {
                                Text("Recent")
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(.paneTertiary)
                                    .padding(.horizontal, 6)
                                VStack(alignment: .leading, spacing: 2) {
                                    ForEach(visibleRecent) { entry in
                                        Button {
                                            model.openInBlankSlot(entry, pane: pane)
                                        } label: {
                                            HStack(spacing: 8) {
                                                Image(systemName: entry.kind.symbolName)
                                                    .font(.system(size: 13))
                                                    .foregroundStyle(.paneSecondary)
                                                    .frame(width: 18, alignment: .center)
                                                Text(entry.title)
                                                    .font(.system(size: 13))
                                                    .foregroundStyle(.primary)
                                                    .lineLimit(1)
                                                    .truncationMode(.middle)
                                                Spacer(minLength: 0)
                                            }
                                            .padding(.horizontal, 8)
                                            .frame(height: 30)
                                            .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                                        }
                                        .buttonStyle(.plain)
                                    }
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    .frame(maxWidth: maxLauncherWidth)
                    .padding(.horizontal, 20)
                    Spacer(minLength: 12)
                }
            }
            .contentShape(RoundedRectangle(cornerRadius: PopupMetrics.cornerRadius, style: .continuous))
        }
        .compactContextMenu {
            if let pane {
                ContextMenuItem.emptyPane(
                    restoreTitle: restore?.entry.title,
                    onRestore: { model.restoreBlankSlot(pane) },
                    onSplit: { split($0, from: pane) },
                    canResetSplits: !model.area.layout.splitFractions.isEmpty,
                    onResetSplits: { model.perform(.resetSplitSizes) },
                    canRemove: canRemove,
                    onRemove: { model.close(pane, collapseSlot: true) },
                    shortcuts: shortcutItem()
                )
            } else {
                shortcutItem()
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Empty pane")
    }
}

/// What an entry shows, in a pane or a popup.
private struct EntryContent: View {
    @EnvironmentObject private var model: IPadModel
    let entryID: String
    let pane: MainAreaLayout.PaneID?
    let inPopup: Bool

    var body: some View {
        if let entry = model.entry(id: entryID) {
            switch entry.kind {
            case .home:
                IPadHomeView(inPopup: inPopup)
            case .mainFolder, .folder:
                if let url = entry.url { ExplorerView(root: url, inPopup: inPopup).id(url) }
            case .file:
                if let shown = model.hostFile(shownBy: entry), let repo = model.git, let sync = model.hostSync {
                    IPadHostFileView(entry: entry, ref: shown.ref, mode: shown.mode, repo: repo, sync: sync).id("host:\(entry.id)")
                } else if let url = entry.url {
                    FileContent(url: url, pane: pane).id(url)
                }
            case .find:
                ProjectFind()
            case .changes:
                IPadChangesView()
            case .diff, .commit:
                if let shown = model.hostFile(shownBy: entry), let repo = model.git, let sync = model.hostSync {
                    IPadHostFileView(entry: entry, ref: shown.ref, mode: shown.mode, repo: repo, sync: sync).id(entry.id)
                } else if let ref = SmartEntry.parseRunDiff(entry.id) {
                    IPadRunDiff(ref: ref, entryID: entry.id).id(entry.id)
                } else if entry.detail == SmartEntry.branchDiffDetail {
                    IPadBranchDiffView(entry: entry, state: model.branchChanges).id(entry.id)
                } else {
                    IPadGitDiffView(entry: entry)
                }
            case .settings:
                IPadSettingsView()
            case .help:
                GuideView(library: model.guide)
            case .plan:
                if let stepID = SmartEntry.parsePlanStepID(entry.id) {
                    PlanStepEntryView(plan: model.plan, stepID: stepID).id(entry.id)
                } else {
                    PlanView(plan: model.plan)
                }
            case .build:
                IPadTaskView(entryID: entry.id, inPopup: inPopup)
            case .problems:
                IPadProblemsView()
            case .history:
                IPadHistoryView()
            case .chat:
                IPadChat(id: entry.id).id(entry.id)
            case .terminal:
                if let history = model.terminalHistory.first(where: { $0.id == entry.id }) {
                    IPadTerminalHistoryPane(history: history).id(entry.id)
                } else {
                    IPadTerminalPane(entryID: entry.id)
                }
            default:
                ContentUnavailableView("Not Available on iPad Yet", systemImage: entry.kind.symbolName)
            }
        } else {
            ContentUnavailableView("This Item Is No Longer Available", systemImage: "questionmark.folder")
        }
    }
}
#endif
