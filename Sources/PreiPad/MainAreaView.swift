#if os(iOS)
import EditorCore
import PreHostUI
import PreWorkspaceUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// The main area: panes in the shared split layout, draggable dividers, stacked popup cards,
/// and the toolbar with the command bar. Frames come from `SplitGeometry`. Cards
/// that cross the sidebar divider move in `CardPresenter`'s layer above the split view.
struct MainAreaView: View {
    @EnvironmentObject private var model: IPadModel

    var body: some View {
        ZStack(alignment: .topLeading) {
            if let group = model.workspaces {
                MainAreaToolbarOwner(group: group)
                WorkspaceLayers(group) { model in
                    MainAreaLayer()
                        .environmentObject(model)
                        .environment(model.cards.window)
                }
            }
        }
        .background(PaneColors.canvasBackground)
    }

    static let space = "PreMainArea"
}

/// The navigation bar can keep an item from the previous workspace, so each has its own.
private struct MainAreaToolbarOwner: View {
    @ObservedObject var group: ProjectWorkspaces<IPadModel>

    var body: some View {
        MainAreaChrome()
            .environmentObject(group.toolbarOwner)
            .id(ObjectIdentifier(group.toolbarOwner))
    }
}

/// A hidden workspace keeps its size, so resizing the window or sidebar lays out only the one shown.
private struct MainAreaLayer: View {
    @EnvironmentObject private var model: IPadModel
    @Environment(CardWindow.self) private var window

    var body: some View {
        let size: CGSize? = window.isHidden && !model.canvasFrame.isEmpty ? model.canvasFrame.size : nil
        // In an overlay, so a hidden workspace's size never stretches the one shown.
        Color.clear
            .overlay(alignment: .topLeading) {
                MainAreaCanvas(cards: model.cards)
                    .frame(width: size?.width, height: size?.height)
            }
    }
}

/// The shown workspace's toolbar and dialogs.
private struct MainAreaChrome: View {
    @EnvironmentObject private var model: IPadModel

    private var bar: some View {
        Color.clear
        .allowsHitTesting(false)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            WorkspaceToolbar(model: model)
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    WorkspaceToolbarOverflow()
                    if model.workspace == nil {
                        Button("Home", systemImage: SmartEntry.Kind.home.symbolName) { model.perform(.home) }
                    }
                    if let group = model.workspaces {
                        WorkspacesMenu(group)
                        ReturnToMainButton(group)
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
                        Menu("Run On", systemImage: "server.rack") { IPadRunLocationMenu() }
                    }
                    Divider()
                    if model.workspace != nil {
                        Button("Find in Files…", systemImage: "magnifyingglass") { model.perform(.findInFiles) }
                        Button("History", systemImage: SmartEntry.Kind.history.symbolName) { model.perform(.showHistory) }
                    }
                    if model.workspace != nil {
                        Button(HeaderCustomization.toolbarTitle + "…", systemImage: HeaderCustomization.symbolName) {
                            model.headerCustomization = .toolbar
                        }
                    }
                    Button("Settings…", systemImage: "gearshape") { model.perform(.settings) }
                    Button("Pre Help", systemImage: "book") { model.perform(.userGuide) }
                } label: {
                    Label("Workspace", systemImage: "ellipsis.circle")
                }
            }
        }
    }

    var body: some View {
        bar
        .hostBranchSync(model.hostBranches)
        .sheet(item: $model.terminalOptions) { IPadTerminalOptionsSheet(options: $0) }
        .sheet(item: $model.headerCustomization) {
            HeaderCustomizationSheet($0, settings: model.settings) { model.set($0, to: $1) }
        }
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
        if entry?.kind == .popupLauncher {
            PopupLauncher(shortcuts: model.emptyPaneShortcuts, folders: model.emptyPanePinnedFolders,
                          active: model.blankSlotActiveEntries(), columns: model.emptyPaneShortcutColumns,
                          run: { model.runEmptyPaneShortcut($0, pane: nil) },
                          open: { model.openFromView($0) }, unpin: model.toggleEmptyPanePinnedFolder,
                          customize: { model.headerCustomization = .emptyPane }, close: model.closePopup)
        } else {
            standardCard
        }
    }

    private var standardCard: some View {
        let entry = model.entry(id: entryID)
        return VStack(spacing: 0) {
            PaneHeader(entry: entry, pane: isPopup ? nil : pane, isPopup: isPopup, swipeOffsetX: $headerSwipeOffsetX)
            Divider()
            EntryContent(entryID: entryID, pane: isPopup ? nil : pane, inPopup: isPopup)
                .environment(\.findEntryID, entryID)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .modifier(PaneHistorySwipe(pane: isPopup ? nil : pane))
        }
    }
}

/// Keep the pointer region on the handle itself, inside the canvas positioning modifier.
private struct DividerPointer: UIViewRepresentable {
    let horizontal: Bool

    func makeUIView(context: Context) -> Handle {
        let view = Handle()
        view.addInteraction(UIPointerInteraction(delegate: view))
        return view
    }

    func updateUIView(_ view: Handle, context: Context) {
        view.horizontal = horizontal
    }

    final class Handle: UIView, UIPointerInteractionDelegate {
        var horizontal = false

        func pointerInteraction(_ interaction: UIPointerInteraction, styleFor region: UIPointerRegion) -> UIPointerStyle? {
            let style = UIPointerStyle(shape: horizontal ? .verticalBeam(length: 20) : .horizontalBeam(length: 20))
            style.accessories = horizontal ? [.arrow(.left), .arrow(.right)] : [.arrow(.top), .arrow(.bottom)]
            return style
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
        DividerPointer(horizontal: divider.horizontal)
            .frame(width: width, height: height)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 2, coordinateSpace: .named(MainAreaView.space))
                .updating(drag) { value, state, _ in state = .init(id: divider.id, fraction: fraction(value)) }
                .onEnded { model.setSplitFraction(Double(fraction($0)), for: divider.id) })
            .onTapGesture(count: 2) { model.resetSplitFraction(for: divider.id) }
            .position(x: origin.x + divider.frame.midX, y: origin.y + divider.frame.midY)
            .accessibilityLabel(divider.horizontal ? "Vertical split divider" : "Horizontal split divider")
            .accessibilityHint("Drag to resize. Double-tap to reset.")
    }

    private func fraction(_ value: DragGesture.Value) -> CGFloat {
        divider.fraction(at: CGPoint(x: value.location.x - origin.x, y: value.location.y - origin.y))
    }
}

/// Horizontal swipe on a pane or popup header, by finger or with two fingers on a trackpad, with
/// live rubber-band resistance and spring-back on cancel. Leave body drags to text selection and native scroll views.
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
            .onChanged { move(to: $0.translation) }
            .onEnded { _ in release() })
            .onChange(of: active) {
                if !active { reset() }
            }
            .gesture(HeaderScrollGesture(
                onMove: { move(to: CGSize(width: $0.x, height: $0.y)) },
                onEnd: { lifted in
                    if lifted { release() }
                    reset()
                }
            ))
    }

    private func move(to translation: CGSize) {
        guard !fired, model.draggingEntryID == nil else { return }
        tracker.move(dx: translation.width - tracker.travelX, dy: translation.height - tracker.travelY)
        if let action = target?.action(for: tracker, releasing: false) {
            fire(action)
        } else if tracker.axis == .horizontal {
            offsetX = dampedOffset(for: tracker.travelX)
        }
    }

    private func release() {
        if !fired, model.draggingEntryID == nil, let action = target?.action(for: tracker, releasing: true) {
            fire(action)
        } else {
            springBack()
        }
    }

    private func reset() {
        tracker = SwipeTracker()
        fired = false
        if offsetX != 0 { springBack() }
    }

    /// Once per swipe: the card changes role under the fingers, so the rest of the travel must not
    /// act on its new one.
    private func fire(_ action: CardSwipeTarget.Action) {
        fired = true
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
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

/// Two-finger trackpad scrolling over a header. Finger touches stay with `HeaderSwipe`'s drag.
private struct HeaderScrollGesture: UIGestureRecognizerRepresentable {
    let onMove: (CGPoint) -> Void
    /// False when the system cancelled the swipe.
    let onEnd: (_ lifted: Bool) -> Void

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let recognizer = UIPanGestureRecognizer()
        recognizer.allowedTouchTypes = []
        recognizer.allowedScrollTypesMask = .continuous
        return recognizer
    }

    func handleUIGestureRecognizerAction(_ recognizer: UIPanGestureRecognizer, context: Context) {
        switch recognizer.state {
        // The window doesn't move with the card, which follows the swipe.
        case .began, .changed: onMove(recognizer.translation(in: nil))
        case .ended: onEnd(true)
        case .cancelled, .failed: onEnd(false)
        default: break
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

/// Native `UIDragInteraction` attached to a sidebar or explorer row, pane header, or popup header so both
/// touch-and-hold and pointer drags start cleanly and always notify `onEndDrag` even when
/// cancelled (keeping `draggingEntryID` and dragged popups from getting stuck).
struct IPadEntryDragSource: UIViewRepresentable {
    @Environment(\.self) private var environment
    let entry: SmartEntry
    let isInPane: Bool
    /// A list row's whole cell starts the drag, and its button keeps its taps.
    let inList: Bool
    let onBeginDrag: () -> Void
    let onEndDrag: () -> Void

    private func preview(for host: UIView) -> UIDragPreview? {
        // The context menu can hide the live source before UIKit snapshots it.
        let preview = HStack(spacing: 5) {
            SmartEntryIcon(entry: entry, isInPane: isInPane, emphasized: false)
            Text(entry.title)
                .font(.callout)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(maxWidth: min(240, host.bounds.width))
        .foregroundStyle(.primary)
        .environment(\.colorScheme, environment.colorScheme)
        .environment(\.dynamicTypeSize, environment.dynamicTypeSize)
        .environment(\.iconPack, environment.iconPack)
        let renderer = ImageRenderer(content: preview)
        renderer.scale = environment.displayScale
        guard let image = renderer.uiImage else { return nil }
        let parameters = UIDragPreviewParameters()
        parameters.visiblePath = UIBezierPath(roundedRect: CGRect(origin: .zero, size: image.size),
                                              cornerRadius: CardWindow.sidebarRowRadius)
        return UIDragPreview(view: UIImageView(image: image), parameters: parameters)
    }

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    func makeUIView(context: Context) -> AnchorView {
        let view = AnchorView()
        view.isUserInteractionEnabled = !inList
        view.onAttach = { [weak coordinator = context.coordinator] anchor in
            coordinator?.attach(to: anchor)
        }
        return view
    }

    func updateUIView(_ uiView: AnchorView, context: Context) {
        context.coordinator.parent = self
        if uiView.window != nil { context.coordinator.attach(to: uiView) }
    }

    static func dismantleUIView(_ uiView: AnchorView, coordinator: Coordinator) {
        coordinator.detach()
    }

    final class AnchorView: UIView {
        var onAttach: ((UIView) -> Void)?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window != nil { onAttach?(self) }
        }
    }

    @MainActor
    final class Coordinator: NSObject, UIDragInteractionDelegate {
        var parent: IPadEntryDragSource
        private weak var hostView: UIView?
        private lazy var interaction: UIDragInteraction = {
            let drag = UIDragInteraction(delegate: self)
            drag.isEnabled = true
            return drag
        }()

        init(parent: IPadEntryDragSource) {
            self.parent = parent
        }

        func attach(to anchor: UIView) {
            // Share the menu's hit target. A list owns a cell per row, but SwiftUI can
            // share one superview across many headers, so each title hosts its own drag.
            let host = parent.inList ? (anchor.enclosingCell ?? anchor) : anchor
            guard hostView !== host else { return }
            detach()
            host.addInteraction(interaction)
            if !parent.inList {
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
            let item = UIDragItem(itemProvider: PaneDrag.itemProvider(for: parent.entry.id))
            item.localObject = parent.entry.id
            return [item]
        }

        func dragInteraction(_ interaction: UIDragInteraction, previewForLifting item: UIDragItem,
                             session: UIDragSession) -> UITargetedDragPreview? {
            guard let host = hostView else { return nil }
            guard let preview = parent.preview(for: host) else {
                return UITargetedDragPreview(view: host)
            }
            // Use the compact label from lift onward, including the handoff from the menu.
            let target = UIDragPreviewTarget(container: host, center: session.location(in: host))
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
/// Mac; the title drag, swipe and narrow-pane menu are its own.
private struct PaneHeader: View {
    @EnvironmentObject private var model: IPadModel
    let entry: SmartEntry?
    let pane: MainAreaLayout.PaneID?
    let isPopup: Bool
    @Binding var swipeOffsetX: CGFloat

    var body: some View {
        ViewThatFits(in: .horizontal) {
            fullHeader(showsPlace: true)
            fullHeader(showsPlace: false)
            HStack(spacing: 8) {
                draggableTitle
                status(showsPlace: false)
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

    private func fullHeader(showsPlace: Bool) -> some View {
        HStack(spacing: 8) {
            history
            draggableTitle.frame(minWidth: 94, idealWidth: 94)
            status(showsPlace: showsPlace)
            fileModePicker
            Group {
                saveButton
                entryControls
                cardControls
            }
            .paneHeaderButtons()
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
        .overlay {
            if let entry {
                IPadEntryDragSource(
                    entry: entry, isInPane: !isPopup, inList: false,
                    onBeginDrag: { model.beginDrag(entry.id, isPopup: isPopup) },
                    onEndDrag: { model.endDrag() }
                )
            }
        }
        .onTapGesture(count: 2) { if let pane { model.commitProvisional(pane) } }
    }

    /// `showsPlace` names a chat's place beside its icon.
    @ViewBuilder private func status(showsPlace: Bool) -> some View {
        if let entry, let terminal = model.hostTerminal(entry.id) { HostTerminalStatus(terminal.remote) }
        if let entry, entry.kind == .find { FindStatusLabel(state: model.findInFiles) }
        if let entry, let session = model.chats.session(entry.id) {
            ForEach(model.settings.paneHeaderControls(for: .chat), id: \.self) { item in
                switch item {
                case .chatLocation: IPadChatHostBadge(session: session, showsName: showsPlace)
                case .chatUsage: usage(session)
                default: EmptyView()
                }
            }
        }
    }

    @ViewBuilder private func usage(_ session: ChatSession) -> some View {
        if let account = model.usageAccount(session) {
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

    @ViewBuilder private var fileModePicker: some View { fileModes(asMenu: false).fixedSize() }

    @ViewBuilder private var fileModeMenuItem: some View { fileModes(asMenu: true) }

    /// The view modes for a file, here or a host's version.
    @ViewBuilder private func fileModes(asMenu: Bool) -> some View {
        if let entry, model.showsPaneHeaderItem(.fileModes) {
            if let file = SmartEntry.HostFile(entry.id) {
                let modes = FileViewMode.hostModes(canPreview: model.canPreviewText(URL(filePath: file.path)), isOutside: file.isOutside)
                modePicker(modes, asMenu, Binding(get: { model.hostModes[entry.id] ?? file.defaultMode }, set: { model.hostModes[entry.id] = $0 }))
            } else if entry.kind == .file, let url = entry.url, model.canPreview(url) {
                modePicker([.file, .preview], asMenu, Binding(
                    get: { model.previews.contains(url) ? .preview : .file },
                    set: { if $0 == .preview { model.previews.insert(url) } else { model.previews.remove(url) } }
                ))
            }
        }
    }

    @ViewBuilder private func modePicker(_ modes: [FileViewMode], _ asMenu: Bool, _ selection: Binding<FileViewMode>) -> some View {
        if modes.count > 1 {
            if asMenu { FileModeMenuItems(modes: modes, selection: selection) } else { FileModePicker(modes: modes, selection: selection) }
        }
    }

    @ViewBuilder private var saveButton: some View {
        if let url = entry?.url, model.buffers[url]?.isEdited == true {
            PaneHeaderButton("Save", systemImage: "square.and.arrow.down") { model.save(url) }
        }
    }

    @ViewBuilder private var entryControls: some View {
        if let entry, entry.kind.showsExplorer, let url = entry.url {
            let explorer = model.explorer(for: url)
            ExplorerHeaderControls(items: model.settings.paneHeaderControls(for: entry.kind), explorer: explorer) {
                model.begin(.file, at: explorer?.activeFolder ?? url)
            } newFolder: {
                model.begin(.folder, at: explorer?.activeFolder ?? url)
            }
        } else if let entry, entry.kind == .find {
            ProjectFindHeaderControls(state: model.findInFiles)
        } else if let entry, entry.kind == .build {
            let task = model.configuredTask(for: entry.id)
            // Without a host, the pane itself asks for one.
            let start: (() -> Void)? = if let task, model.taskPlace != nil { { model.runTask(task) } } else { nil }
            TaskHeaderControls(
                run: model.taskRuns.run(entry.id),
                runTitle: model.taskPlace?.title("Run Task") ?? "Run Task",
                editTitle: "Edit tasks.json",
                canRerun: !model.startingRemoteReruns.contains(entry.id),
                items: model.settings.paneHeaderControls(for: .build),
                start: start,
                stop: { model.stopTask(entry.id) },
                rerun: { model.rerunTask(entry.id) },
                showProblems: { model.showProblems() },
                edit: task == nil ? nil : { model.editWorkspaceTasks() }
            )
        }
    }

    @ViewBuilder private var cardControls: some View {
        PaneHeaderCardControls(
            isPopup: isPopup,
            // Also for a popup under a terminal's, whose button would close the one on top.
            closesOnEscape: !model.terminalTakesEscape && !model.isFinding,
            shows: model.showsPaneHeaderItem,
            minimize: pane.map { pane in { model.minimizePane(pane) } },
            expand: isPopup ? { model.expandPopup() } : nil,
            close: { if isPopup { model.closePopup() } else if let pane { model.requestClose(pane) } }
        )
    }
}

@MainActor
private enum IPadPaneHeaderContextMenu {
    static func items(for entry: SmartEntry, pane: MainAreaLayout.PaneID?, isPopup: Bool, model: IPadModel) -> [ContextMenuItem] {
        var result: [ContextMenuItem] = []
        let decorated = model.pinned(entry)
        if let find = model.findControllers[entry.id] {
            result.append(.button(EditorCommand.find.descriptor.title, systemImage: "magnifyingglass") {
                if let pane { model.focus(pane) }
                find.presentFind(query: nil)
            })
            result.append(.divider)
        }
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
        let closeSplitAction: (@MainActor () -> Void)? = (!isPopup && pane != nil) ? { @MainActor in if let pane { model.requestClose(pane, collapseSlot: true) } } : nil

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
                else if let pane { model.requestClose(pane) }
            },
            canCloseSplit: model.area.layout.slots.count > 1,
            closeSplit: closeSplitAction
        ))
        result.append(.divider)
        result.append(.button(HeaderCustomization.paneHeaderTitle + "…", systemImage: HeaderCustomization.symbolName) {
            model.headerCustomization = .paneHeader(entry.kind, isPopup: isPopup)
        })
        return result
    }

    private static func enclosingFolderItems(_ enclosing: [FileOperations.EnclosingFolder], model: IPadModel) -> [ContextMenuItem] {
        enclosing.map { item in
            .button(
                item.folder == model.workspace?.root ? model.projectName ?? "" : ContextMenuLabels.enclosingFolderDisplayName(for: item.folder),
                systemImage: ContextMenuLabels.enclosingFolderSymbol(for: item.folder),
                disabled: !FileManager.default.fileExists(atPath: item.folder.path)
            ) {
                model.openFolder(item.folder)
            }
        }
    }
}

/// Structured empty slot matching Mac's `BlankSlotLeaf`: top utility bar (Restore last closed,
/// layout menu, Remove Empty Pane) plus centered launcher tile grid and Active entries list.
private struct BlankPane: View {
    @EnvironmentObject private var model: IPadModel
    @Environment(\.iconPack) private var iconPack
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let pane: MainAreaLayout.PaneID?
    var isFocused: Bool = false

    private func customizeItem() -> ContextMenuItem {
        .button(HeaderCustomization.emptyPaneTitle + "…", systemImage: HeaderCustomization.symbolName) {
            model.headerCustomization = .emptyPane
        }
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
                onRemove: { model.requestClose(pane, collapseSlot: true) }
            ) {
                Divider()
                Button(HeaderCustomization.emptyPaneTitle + "…", systemImage: HeaderCustomization.symbolName) {
                    model.headerCustomization = .emptyPane
                }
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
        let active = model.blankSlotActiveEntries(limit: 8)
        let canRemove = pane != nil && model.area.layout.slots.count > 1
        let shortcuts = model.emptyPaneShortcuts
        let pinnedFolders = model.emptyPanePinnedFolders
        let totalTiles = shortcuts.count + pinnedFolders.count
        let activeColumns = min(model.emptyPaneShortcutColumns, max(1, totalTiles))

        GeometryReader { proxy in
            let size = proxy.size
            let showLauncher = size.width >= 180 && size.height >= 150
            let showActive = !active.isEmpty && size.width >= 220 && size.height >= 220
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
                                        model.requestClose(pane, collapseSlot: true)
                                    }
                                }
                            }
                            .paneHeaderButtons()
                        }
                        .padding(.horizontal, PopupMetrics.titleInset)
                        .frame(height: PopupMetrics.headerHeight)
                    }

                    // Zone B: Centered launcher tile grid + Active entries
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

                        if showActive {
                            let maxCount = size.height >= 420 ? 8 : (size.height >= 320 ? 5 : 3)
                            EmptyPaneActiveSection(entries: Array(active.prefix(maxCount))) { entry in
                                model.openInBlankSlot(entry, pane: pane)
                            }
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
                    onRemove: { model.requestClose(pane, collapseSlot: true) },
                    customize: customizeItem()
                )
            } else {
                customizeItem()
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
                if let url = entry.url, let explorer = model.explorer(for: url) { ExplorerView(explorer: explorer, inPopup: inPopup).id(url) }
            case .file:
                if let shown = model.hostFile(shownBy: entry), let repo = model.git, let sync = model.hostBranches {
                    IPadHostFileView(file: shown.file, mode: shown.mode, repo: repo, sync: sync).id("host:\(entry.id)")
                } else if let url = entry.url {
                    FileContent(url: url, pane: pane).id(url)
                }
            case .find:
                ProjectFind(state: model.findInFiles)
            case .changes:
                IPadChangesView()
            case .diff, .commit:
                if let shown = model.hostFile(shownBy: entry), let repo = model.git, let sync = model.hostBranches {
                    IPadHostFileView(file: shown.file, mode: shown.mode, repo: repo, sync: sync).id(entry.id)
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
