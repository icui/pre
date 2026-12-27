#if os(iOS)
import EditorCore
import PreHostUI
import PreWorkspaceUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// The main area: panes in the shared split layout, draggable dividers, stacked popup cards,
/// and the top-center Spotlight-style command palette. Frames come from `SplitGeometry` and
/// card motion runs on `PreWorkspaceUI`'s shared `CardMotionChrome` and `Motion.spring`, so
/// a pane keeps its view when the tree changes.
struct MainAreaView: View {
    @EnvironmentObject private var model: IPadModel

    var body: some View {
        ZStack(alignment: .top) {
            MainAreaCanvas(popupMotion: model.popupMotion)
                .background(PaneColors.canvasBackground)

            if model.showingCommands {
                CommandPaletteOverlay()
                    .zIndex(10)
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) { WorkspaceCommandBar() }
            if model.workspace != nil, model.showsToolbarItem(.runTask) {
                ToolbarItem(placement: .primaryAction) { TaskToolbarControl() }
            }
            if model.workspace != nil, model.showsToolbarItem(.host) {
                ToolbarItem(placement: .primaryAction) { RunLocationButton() }
            }
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Button("Home", systemImage: SmartEntry.Kind.home.symbolName) { model.perform(.home) }
                    Button("Hosts…", systemImage: "server.rack") { model.showHosts() }
                    if model.workspace != nil {
                        Divider()
                        if model.git != nil || model.gitRepositoryError != nil {
                            Button("Changes", systemImage: "arrow.triangle.branch") { model.open(model.git?.changes ?? .changes(count: 0)) }
                        } else if !model.hasGitDirectory {
                            Button("Initialize Git Repository", systemImage: "arrow.triangle.branch") { model.initializeRepository() }
                        }
                        Button("Plan", systemImage: SmartEntry.Kind.plan.symbolName) { model.open(.plan(for: nil)) }
                        Menu("Tasks", systemImage: "play.circle") { TaskMenuItems(selectOnly: false) }
                        Button("New Chat", systemImage: "bubble.left") { model.newChat() }
                        Button("New Terminal…", systemImage: "terminal") { model.perform(.newTerminalWithOptions) }
                        Menu("Run On", systemImage: "server.rack") { IPadRunLocationMenu(isHeaded: false) }
                    }
                    Divider()
                    if model.workspace != nil {
                        Button("Find in Files…", systemImage: "magnifyingglass") { model.perform(.findInFiles) }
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

/// NavigationSplitView clips the detail column. Only the moving surface crosses the
/// divider. The live editor stays in the canvas ForEach through opening and docking.
struct SidebarPopupMotion: View {
    @EnvironmentObject private var model: IPadModel
    @ObservedObject var popupMotion: PopupMotionCoordinator
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { proxy in
            let origin = proxy.frame(in: .global).origin
            let canvas = model.canvasFrame
            if !reduceMotion {
                ForEach(popupMotion.popups) { popup in
                    SidebarPopupSurface(
                        entry: popup.entry, source: popup.sourceFrame,
                        target: popupMotion.targetFrame(for: popup),
                        fraction: popup.hasRowSource ? popup.fraction : 1
                    )
                    .offset(x: canvas.minX - origin.x, y: canvas.minY - origin.y)
                    .transition(.identity)
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

private struct SidebarPopupSurface: View, Animatable {
    let entry: SmartEntry
    let source: CGRect
    let target: CGRect
    var fraction: Double

    nonisolated var animatableData: Double {
        get { fraction }
        set { fraction = newValue }
    }

    var body: some View {
        if fraction > 0, fraction < 1 {
            let frame = PopupHandoff.interpolate(source, target, fraction)
            let radius = 6 + (PopupMetrics.cornerRadius - 6) * fraction
            RoundedRectangle(cornerRadius: radius)
                .fill(PaneColors.cardBackground)
                .shadow(color: .black.opacity(0.22 * fraction), radius: 3 + 13 * fraction, y: 1 + 5 * fraction)
                .overlay(alignment: .topLeading) {
                    SmartEntryLabel(entry: entry, selected: false, emphasized: false)
                        .padding(.horizontal, PopupMetrics.titleInset)
                        .frame(height: min(frame.height, PopupMetrics.headerHeight))
                }
                .frame(width: frame.width, height: frame.height)
                .opacity(PopupHandoff.ramp(fraction, 0, 0.25) * (1 - PopupHandoff.ramp(fraction, 0.55, 1)))
                .position(x: frame.midX, y: frame.midY)
        }
    }
}

/// Canvas laying out sibling pane cards, blank slots, dividers, and stacked popups with
/// `PreWorkspaceUI`'s shared `CardMotionChrome`, `PopupStackLayout`, and `Motion.spring`.
private struct MainAreaCanvas: View {
    @EnvironmentObject private var model: IPadModel
    @ObservedObject var popupMotion: PopupMotionCoordinator
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var pinch = PinchFeedback()

    fileprivate struct Card: Identifiable {
        let id: String
        let entryID: SmartEntry.ID
        let pane: MainAreaLayout.PaneID?
        let popup: PresentedPopup?
        let stackIndex: Int
        let stackDepth: Int
        let frame: CGRect

        var pinchTarget: PinchTarget? {
            if let popup { return .popup(popup.id, entryID) }
            return pane.map { .pane($0, entryID) }
        }
    }

    private struct BlankSlot: Identifiable {
        let id: MainAreaLayout.PaneID
        let frame: CGRect
    }

    private func innerArea(for size: CGSize) -> CGRect {
        let side: CGFloat = 10, top: CGFloat = 6, bottom: CGFloat = 10
        guard size.width > side * 2, size.height > top + bottom else {
            return CGRect(origin: .zero, size: .zero)
        }
        return CGRect(x: side, y: top, width: size.width - side * 2, height: size.height - top - bottom)
    }

    var body: some View {
        GeometryReader { proxy in
            let bounds = CGRect(origin: .zero, size: proxy.size)
            let area = innerArea(for: proxy.size)
            let layout = model.area.layout
            let geometry = SplitGeometry(root: layout.root, size: area.size, fractions: layout.splitFractionsCGFloat)
            let stack = PopupStackLayout.visibleItems(from: popupMotion.popups)
            let visiblePopups = stack.visible
            let topPopup = stack.top
            let isAnyPopupDragging = model.isDraggingPopup
            let allowBackgroundHits = topPopup == nil || isAnyPopupDragging
            let popupOwnedIDs = Set(popupMotion.popups.filter { !$0.keepsPane }.map(\.entry.id))
            let panes = geometry.panes.compactMap { pane -> Card? in
                guard let entryID = pane.entry else { return nil }
                return Card(id: entryID, entryID: entryID, pane: pane.id, popup: nil,
                            stackIndex: 0, stackDepth: 0,
                            frame: pane.frame.offsetBy(dx: area.minX, dy: area.minY))
            }
            let blankSlots = geometry.panes.compactMap { pane -> BlankSlot? in
                guard pane.entry == nil else { return nil }
                return BlankSlot(id: pane.id, frame: pane.frame.offsetBy(dx: area.minX, dy: area.minY))
            }
            let popupCards = visiblePopups.map { item -> Card in
                let popup = item.item
                let cardID = popup.keepsPane ? "peek:\(popup.entry.id)" : popup.entry.id
                let target = popupMotion.targetFrame(for: popup)
                let frame = PopupMetrics.cardFrame(
                    isFloatingPopup: popup.fixedTarget == nil,
                    isMinimizing: popup.fixedTarget != nil,
                    reduceMotion: reduceMotion,
                    fraction: popup.fraction,
                    paneFraction: popup.paneFraction,
                    sourceFrame: popup.sourceFrame,
                    targetFrame: target,
                    restingFrame: target,
                    sourcePaneFrame: popup.sourcePaneFrame
                )
                return Card(id: cardID, entryID: popup.entry.id, pane: nil, popup: popup,
                            stackIndex: item.index, stackDepth: item.depth, frame: frame)
            }
            let cards = panes.filter { !popupOwnedIDs.contains($0.entryID) } + popupCards
            let showsFocus = geometry.panes.count > 1

            ZStack(alignment: .topLeading) {
                if geometry.panes.isEmpty, !area.isEmpty {
                    BlankPane(pane: nil)
                        .frame(width: area.width, height: area.height)
                        .overlay { IPadDropHighlight(pane: nil, size: area.size) }
                        .onDrop(of: [.paneEntry], delegate: IPadPaneDropDelegate(pane: nil, size: area.size, model: model))
                        .position(x: area.midX, y: area.midY)
                        .environment(\.isOccludedByPopup, !allowBackgroundHits)
                        .allowsHitTesting(allowBackgroundHits)
                }

                if !popupMotion.popups.isEmpty {
                    Color.black.opacity(isAnyPopupDragging ? 0 : 0.12 * stack.backdropFloatFraction)
                        .ignoresSafeArea()
                        .contentShape(.rect)
                        .allowsHitTesting(!isAnyPopupDragging && topPopup?.isPresented == true)
                        .onTapGesture { model.closePopup() }
                        .accessibilityLabel("Dismiss popup")
                        .accessibilityAddTraits(.isButton)
                        .zIndex(isAnyPopupDragging ? -2 : 1)
                }

                ForEach(blankSlots) { slot in
                    let isFocused = showsFocus && allowBackgroundHits && layout.focusedPane == slot.id
                    BlankPane(pane: slot.id, isFocused: isFocused)
                        .frame(width: slot.frame.width, height: slot.frame.height)
                        .overlay { IPadDropHighlight(pane: slot.id, size: slot.frame.size) }
                        .onDrop(of: [.paneEntry], delegate: IPadPaneDropDelegate(pane: slot.id, size: slot.frame.size, model: model))
                        .simultaneousGesture(TapGesture().onEnded { model.focus(slot.id) })
                        .position(x: slot.frame.midX, y: slot.frame.midY)
                        .environment(\.isOccludedByPopup, !allowBackgroundHits)
                        .allowsHitTesting(allowBackgroundHits)
                        .transition(Motion.paneTransition(reduceMotion: reduceMotion))
                        .zIndex(slot.id == layout.focusedPane ? 0.25 : 0)
                }

                ForEach(cards) { card in
                    let floating = card.popup
                    let isFloatingPopup = floating != nil && floating?.fixedTarget == nil
                    let isMinimizing = floating?.fixedTarget != nil
                    let hidingForDrag = floating != nil && isAnyPopupDragging
                    let target = floating.map { popupMotion.targetFrame(for: $0) } ?? card.frame
                    let hasFocusBorder = !isFloatingPopup && !isMinimizing && showsFocus
                        && allowBackgroundHits && card.pane == layout.focusedPane

                    IPadCardView(
                        card: card,
                        target: target,
                        bounds: bounds,
                        allowBackgroundHits: allowBackgroundHits,
                        isAnyPopupDragging: isAnyPopupDragging,
                        hidingForDrag: hidingForDrag,
                        hasFocusBorder: hasFocusBorder
                    )
                    .zIndex(hidingForDrag ? -1 : (floating != nil ? (2.0 + Double(card.stackIndex) * 0.01) : (card.pane == layout.focusedPane ? 0.5 : 0)))
                }

                ForEach(geometry.dividers) { divider in
                    DividerHandle(divider: divider, origin: area.origin)
                        .allowsHitTesting(allowBackgroundHits)
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
            .environment(pinch)
            .gesture(MinimizePinchGesture(model: model, feedback: pinch) { point in
                guard !model.isDraggingPopup else { return nil }
                if let popup = popupMotion.topPopup {
                    guard popup.isPresented, popupMotion.targetFrame(for: popup).contains(point) else { return nil }
                    return .popup(popup.id, popup.entry.id)
                }
                return cards.first { $0.pane != nil && $0.frame.contains(point) }?.pinchTarget
            })
            .coordinateSpace(.named(MainAreaView.space))
            .animation(reduceMotion ? nil : Motion.spring, value: layout.root)
            .onChange(of: proxy.frame(in: .global), initial: true) { _, frame in
                popupMotion.bounds = CGRect(origin: .zero, size: frame.size)
                model.canvasFrame = frame
            }
            .onChange(of: Dictionary(panes.map { ($0.entryID, $0.frame) }, uniquingKeysWith: { first, _ in first }), initial: true) { _, frames in
                popupMotion.paneFrames = frames
            }
            .onChange(of: reduceMotion, initial: true) { _, value in
                model.reduceMotion = value
            }
        }
    }
}

/// Wraps one card so live header-swipe rubber-banding offsets the entire card (surface, shadow,
/// border and content) without re-evaluating sibling cards.
private struct IPadCardView: View {
    @EnvironmentObject private var model: IPadModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let card: MainAreaCanvas.Card
    let target: CGRect
    let bounds: CGRect
    let allowBackgroundHits: Bool
    let isAnyPopupDragging: Bool
    let hidingForDrag: Bool
    let hasFocusBorder: Bool

    @State private var headerSwipeOffsetX: CGFloat = 0

    var body: some View {
        let floating = card.popup
        let depth = card.stackDepth
        let isFloatingPopup = floating != nil && floating?.fixedTarget == nil
        let isMinimizing = floating?.fixedTarget != nil
        let isDismissingInPlace = isFloatingPopup && floating?.isDismissing == true && floating?.hasRowSource == false
        let stackScale: CGFloat = floating != nil
            ? PopupMetrics.stackScale(depth: depth, reduceMotion: reduceMotion) : 1
        let stackOffsetY: CGFloat = (floating != nil && depth > 0 && !reduceMotion)
            ? PopupMetrics.stackYOffset(depth: depth, target: target, bounds: bounds) : 0
        let entry = floating?.entry ?? model.entry(id: card.entryID)
        let motionFraction: Double = isDismissingInPlace ? 1 : (floating?.fraction ?? 1)
        let motionPaneFraction: Double = floating?.paneFraction ?? 1
        let insertionAnchor = UnitPoint(
            x: bounds.width > 0 ? target.midX / bounds.width : 0.5,
            y: bounds.height > 0 ? target.midY / bounds.height : 0.5
        )
        let cardTransition: AnyTransition = if let floating {
            (!floating.hasRowSource && floating.paneFraction == 0 && floating.fixedTarget == nil)
                ? Motion.inPlacePopupTransition(reduceMotion: reduceMotion, anchor: insertionAnchor)
                : .identity
        } else {
            Motion.paneTransition(reduceMotion: reduceMotion)
        }

        IPadCardContent(
            entryID: card.entryID,
            pane: isFloatingPopup ? nil : card.pane,
            isPopup: isFloatingPopup,
            headerSwipeOffsetX: $headerSwipeOffsetX
        )
        .environment(\.isOccludedByPopup, (floating == nil && !allowBackgroundHits) || depth > 0)
        .allowsHitTesting(depth == 0 ? (floating?.isPresented ?? allowBackgroundHits) : false)
        .modifier(CardMotionChrome(
            fraction: motionFraction,
            paneFraction: motionPaneFraction,
            isFloatingPopup: isFloatingPopup,
            isMinimizing: isMinimizing,
            reduceMotion: reduceMotion,
            sourceFrame: floating?.sourceFrame ?? card.frame,
            targetFrame: target,
            restingFrame: card.frame,
            sourcePaneFrame: floating?.sourcePaneFrame,
            stackScale: stackScale,
            stackOffsetY: stackOffsetY,
            depth: depth,
            isDismissingInPlace: isDismissingInPlace,
            isAnyPopupDragging: isAnyPopupDragging,
            hasFocusBorder: hasFocusBorder,
            accessibilityLabel: "\(isFloatingPopup ? "Popup" : "Pane"): \(entry?.title ?? "Pane")",
            onTapRecessed: floating.map { popup in { model.popToPopup(id: popup.id) } },
            decorator: IPadCardChromeDecorator(
                isFloatingPopup: isFloatingPopup,
                isMinimizing: isMinimizing,
                isDismissing: floating?.isDismissing == true,
                depth: depth,
                pane: card.pane,
                pinchTarget: card.pinchTarget,
                headerSwipeOffsetX: reduceMotion ? 0 : headerSwipeOffsetX,
                model: model
            )
        ))
        .opacity(hidingForDrag ? 0 : (reduceMotion && !isDismissingInPlace ? min(floating?.fraction ?? 1, 1) : 1))
        .allowsHitTesting(hidingForDrag ? false : (floating != nil ? (depth > 0 ? !isAnyPopupDragging : floating!.isPresented) : allowBackgroundHits))
        .transition(cardTransition)
    }
}

/// iPad-specific drop target, pinch-to-minimize, swipe offset, and tap-to-focus hooks plugged
/// into `CardMotionChrome`.
private struct IPadCardChromeDecorator: CardChromeDecorator {
    let isFloatingPopup: Bool
    let isMinimizing: Bool
    let isDismissing: Bool
    let depth: Int
    let pane: MainAreaLayout.PaneID?
    let pinchTarget: PinchTarget?
    let headerSwipeOffsetX: CGFloat
    let model: IPadModel

    @MainActor
    func modifier(for size: CGSize) -> Modifier {
        Modifier(
            isFloatingPopup: isFloatingPopup,
            isMinimizing: isMinimizing,
            isDismissing: isDismissing,
            depth: depth,
            pane: pane,
            pinchTarget: pinchTarget,
            size: size,
            headerSwipeOffsetX: headerSwipeOffsetX,
            model: model
        )
    }

    struct Modifier: ViewModifier {
        let isFloatingPopup: Bool
        let isMinimizing: Bool
        let isDismissing: Bool
        let depth: Int
        let pane: MainAreaLayout.PaneID?
        let pinchTarget: PinchTarget?
        let size: CGSize
        let headerSwipeOffsetX: CGFloat
        let model: IPadModel

        @Environment(PinchFeedback.self) private var pinch

        func body(content: Content) -> some View {
            let isInteractive = !isMinimizing && !isDismissing && depth == 0
            let isInteractivePane = isInteractive && !isFloatingPopup && pane != nil
            content
                .offset(x: isInteractive ? headerSwipeOffsetX : 0)
                .overlay {
                    if isInteractivePane, let pane {
                        IPadDropHighlight(pane: pane, size: size)
                    }
                }
                .onDrop(
                    of: isInteractivePane ? [.paneEntry] : [],
                    delegate: IPadPaneDropDelegate(pane: pane, size: size, model: model)
                )
                .scaleEffect(pinch.target == pinchTarget ? pinch.scale : 1)
                .gesture(PaneFocusTap(isEnabled: isInteractivePane) {
                    if let pane { model.focus(pane) }
                })
        }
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
            PaneHeader(entry: entry, pane: isPopup ? nil : pane, isPopup: isPopup, swipeOffsetX: $headerSwipeOffsetX) {
                if isPopup {
                    Button("Expand to Pane", systemImage: "arrow.up.left.and.arrow.down.right") { model.expandPopup() }
                    Button("Close", systemImage: "xmark") { model.closePopup() }
                        .keyboardShortcut(.cancelAction)
                } else if let pane {
                    LayoutMenu(pane: pane)
                    Button("Minimize", systemImage: "minus") { model.minimizePane(pane) }
                    Button("Close Pane", systemImage: "xmark") { model.close(pane) }
                }
            }
            Divider()
            EntryContent(entryID: entryID, pane: isPopup ? nil : pane, inPopup: isPopup)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

/// The gap between two panes. Dragging resizes 1:1; a double tap animates back to half.
private struct DividerHandle: View {
    @EnvironmentObject private var model: IPadModel
    let divider: SplitGeometry.Divider
    let origin: CGPoint

    var body: some View {
        let width = divider.horizontal ? max(divider.frame.width, 20) : divider.frame.width
        let height = divider.horizontal ? divider.frame.height : max(divider.frame.height, 20)
        Color.clear
            .contentShape(Rectangle())
            .frame(width: width, height: height)
            .position(x: origin.x + divider.frame.midX, y: origin.y + divider.frame.midY)
            .gesture(divider.resizeGesture(in: MainAreaView.space, origin: origin, minimumDistance: 2) { fraction, _ in
                model.setSplitFraction(Double(fraction), for: divider.id)
            })
            .onTapGesture(count: 2) { model.resetSplitFraction(for: divider.id) }
            .hoverEffect(.highlight)
            .accessibilityLabel(divider.horizontal ? "Vertical split divider" : "Horizontal split divider")
            .accessibilityHint("Drag to resize. Double-tap to reset.")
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
                    offsetX = 0
                    perform(action)
                } else if tracker.axis == .horizontal {
                    offsetX = dampedOffset(for: tracker.travelX)
                }
            }
            .onEnded { _ in
                if !fired, model.draggingEntryID == nil,
                   let action = target?.action(for: tracker, releasing: true) {
                    fired = true
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    offsetX = 0
                    perform(action)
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

/// Capture the presentation, not just the entry: reopening a popup during a pinch
/// must not let the old gesture close the new presentation.
private enum PinchTarget: Equatable {
    case popup(UUID, SmartEntry.ID)
    case pane(MainAreaLayout.PaneID, SmartEntry.ID)

    @MainActor
    func minimize(in model: IPadModel) {
        guard !model.isDraggingPopup else { return }
        switch self {
        case let .popup(id, entry):
            guard model.popupMotion.topPopup?.id == id, model.area.popup?.entry == entry else { return }
            model.closePopup()
        case let .pane(pane, entry):
            guard model.area.popup == nil, model.area.layout.entry(in: pane) == entry else { return }
            model.minimizePane(pane)
        }
    }
}

/// Only the matching card reads scale, so changes don't rebuild the canvas.
@MainActor @Observable
private final class PinchFeedback {
    var target: PinchTarget?
    var scale: CGFloat = 1
}

/// The canvas survives the card's removal. Trackpad transforms can have no touches,
/// so use the recognizer's local location once and wait for UIKit to finish delivery.
private struct MinimizePinchGesture: UIGestureRecognizerRepresentable {
    let model: IPadModel
    let feedback: PinchFeedback
    let targetAt: (CGPoint) -> PinchTarget?

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> UIPinchGestureRecognizer {
        let recognizer = UIPinchGestureRecognizer()
        recognizer.delegate = context.coordinator
        return recognizer
    }

    func handleUIGestureRecognizerAction(_ recognizer: UIPinchGestureRecognizer, context: Context) {
        let coordinator = context.coordinator
        switch recognizer.state {
        case .began:
            coordinator.tracker = PinchTracker()
            feedback.scale = 1
            feedback.target = targetAt(context.converter.localLocation)
        case .changed:
            guard feedback.target != nil else { return }
            if coordinator.tracker.move(recognizer.scale - 1 - coordinator.tracker.magnification) {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
            }
            if !model.reduceMotion {
                feedback.scale = 1 - min(max(0, 1 - recognizer.scale) * 0.65, 0.14)
            }
        case .ended, .cancelled, .failed:
            guard let target = feedback.target else { return }
            let minimize = recognizer.state == .ended && recognizer.scale <= 1 - PinchTracker.threshold
            let animation: Animation = minimize ? .linear(duration: Motion.duration) : Motion.spring
            withAnimation(model.reduceMotion ? nil : animation) {
                feedback.target = nil
                feedback.scale = 1
            }
            if minimize {
                DispatchQueue.main.async { [model] in target.minimize(in: model) }
            }
        default:
            break
        }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var tracker = PinchTracker()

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

/// Recessed capsule mode picker matching Mac's `FileModePicker` in `PaneHeader`.
private struct IPadFileModePicker: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Binding var isPreview: Bool

    private var trackFill: Color {
        colorScheme == .dark ? Color.black.opacity(0.22) : Color.black.opacity(0.06)
    }

    private var trackBorder: Color {
        colorScheme == .dark ? Color.white.opacity(0.08) : Color.black.opacity(0.08)
    }

    private var thumbFill: Color {
        colorScheme == .dark ? Color.white.opacity(0.16) : PaneColors.cardBackground
    }

    var body: some View {
        HStack(spacing: 2) {
            segment(title: "File", symbol: "doc.text", selected: !isPreview) {
                withAnimation(reduceMotion ? nil : Motion.paneOpen) { isPreview = false }
            }
            segment(title: "Preview", symbol: "eye", selected: isPreview) {
                withAnimation(reduceMotion ? nil : Motion.paneOpen) { isPreview = true }
            }
        }
        .padding(2)
        .background { Capsule().fill(trackFill) }
        .overlay { Capsule().strokeBorder(trackBorder, lineWidth: 0.5) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("File view")
    }

    private func segment(title: String, symbol: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .regular))
                .foregroundStyle(selected ? Color.primary : PaneColors.secondary)
                .frame(width: 34, height: 24)
                .background {
                    if selected {
                        Capsule()
                            .fill(thumbFill)
                            .shadow(color: .black.opacity(colorScheme == .dark ? 0.25 : 0.12), radius: 1.5, y: 0.5)
                    }
                }
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// The shared pane header: icon, draggable title, capsule mode picker, and trailing actions.
private struct PaneHeader<Actions: View>: View {
    @EnvironmentObject private var model: IPadModel
    let entry: SmartEntry?
    let pane: MainAreaLayout.PaneID?
    let isPopup: Bool
    @Binding var swipeOffsetX: CGFloat
    @ViewBuilder let actions: () -> Actions

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                history
                draggableTitle.frame(minWidth: 94, idealWidth: 94)
                hostLabel
                fileActions
                actions()
            }
            HStack(spacing: 6) {
                draggableTitle
                hostLabel
                Menu {
                    history
                    fileActionsMenu
                    actions()
                } label: {
                    Label("Pane Actions", systemImage: "ellipsis.circle")
                }
            }
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.borderless)
        .foregroundStyle(.paneSecondary)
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
        .labelStyle(.titleAndIcon)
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

    @ViewBuilder private var hostLabel: some View {
        if let entry, let terminal = model.hostTerminal(entry.id) { HostTerminalStatus(terminal.remote) }
        if let entry, let session = model.chats.session(entry.id), let account = model.usageAccount(session) {
            AgentUsageBadge(provider: session.provider, account: account, modelValue: model.chatModel(session).option.value, refresh: nil,
                            showAllProviders: { model.showAgentSetting(SettingKey<String>.agentDefaultProvider.rawValue) })
        }
    }

    @ViewBuilder private var history: some View {
        if let pane {
            let layout = model.area.layout
            Button("Back", systemImage: "chevron.left") { model.navigate(in: pane, offset: -1) }
                .disabled(layout.destinations(in: pane, forward: false).isEmpty)
            Button("Forward", systemImage: "chevron.right") { model.navigate(in: pane, offset: 1) }
                .disabled(layout.destinations(in: pane, forward: true).isEmpty)
        }
    }

    @ViewBuilder private var fileActions: some View {
        if let url = entry?.url, model.canPreview(url) {
            IPadFileModePicker(isPreview: Binding(
                get: { model.previews.contains(url) },
                set: { preview in
                    if preview { model.previews.insert(url) } else { model.previews.remove(url) }
                }
            ))
        }
        if let url = entry?.url, model.buffers[url]?.isEdited == true {
            Button("Save", systemImage: "square.and.arrow.down") { model.save(url) }
        }
    }

    @ViewBuilder private var fileActionsMenu: some View {
        if let url = entry?.url, model.canPreview(url) {
            let isPreview = model.previews.contains(url)
            Button(isPreview ? "Show File" : "Show Preview", systemImage: isPreview ? "doc.text" : "eye") {
                if isPreview { model.previews.remove(url) } else { model.previews.insert(url) }
            }
        }
        if let url = entry?.url, model.buffers[url]?.isEdited == true {
            Button("Save", systemImage: "square.and.arrow.down") { model.save(url) }
        }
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

        let minimizeAction: (@MainActor () -> Void)? = (!isPopup && pane != nil) ? { @MainActor in if let pane { model.minimizePane(pane) } } : nil
        let expandAction: (@MainActor () -> Void)? = isPopup ? { @MainActor in model.expandPopup() } : nil
        let canPin = model.canTogglePin(decorated)
        let togglePinAction: (@MainActor () -> Void)? = canPin ? { @MainActor in model.togglePin(decorated) } : nil
        let closeSplitAction: (@MainActor () -> Void)? = (!isPopup && pane != nil) ? { @MainActor in if let pane { model.close(pane, collapseSlot: true) } } : nil

        let emptyPanePinURL = entry.kind.showsExplorer && model.workspace != nil ? entry.url : nil
        result.append(contentsOf: ContextMenuItem.paneControls(
            isPopup: isPopup,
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
                                            .font(.system(size: 12, weight: .medium))
                                        if size.width >= 230 {
                                            Text(restore.entry.title)
                                                .font(.system(size: 13, weight: .medium))
                                                .lineLimit(1)
                                                .truncationMode(.middle)
                                        } else if size.width >= 170 {
                                            Text("Restore")
                                                .font(.system(size: 13, weight: .medium))
                                        }
                                    }
                                    .foregroundStyle(.paneSecondary)
                                    .padding(.horizontal, 8)
                                    .frame(height: 28)
                                    .background(Color.secondary.opacity(0.10), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("Restore \(restore.entry.title)")
                            }
                            Spacer(minLength: 4)
                            layoutMenu(pane, canRemove: canRemove)
                                .labelStyle(.iconOnly)
                                .buttonStyle(.borderless)
                                .foregroundStyle(.paneSecondary)
                            if canRemove {
                                Button("Remove Empty Pane", systemImage: "xmark") {
                                    model.close(pane, collapseSlot: true)
                                }
                                .labelStyle(.iconOnly)
                                .buttonStyle(.borderless)
                                .foregroundStyle(.paneSecondary)
                            }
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
                if let url = entry.url { FileContent(url: url, pane: pane).id(url) }
            case .find:
                ProjectFind(inPopup: inPopup)
            case .changes:
                IPadChangesView(inPopup: inPopup)
            case .diff, .commit:
                if entry.detail == SmartEntry.branchDiffDetail {
                    IPadBranchDiffView(entry: entry, state: model.branchChanges).id(entry.id)
                } else {
                    IPadGitDiffView(entry: entry)
                }
            case .settings:
                IPadSettingsView()
            case .help:
                GuideView(library: model.guide)
            case .plan:
                if let root = model.workspace?.root { IPadPlan(root: root).id(root) }
            case .build:
                IPadTaskView(entryID: entry.id, inPopup: inPopup)
            case .problems:
                IPadProblemsView(inPopup: inPopup)
            case .chat:
                IPadChat(id: entry.id).id(entry.id)
            case .terminal:
                IPadTerminalPane(entryID: entry.id)
            default:
                ContentUnavailableView("Not Available on iPad Yet", systemImage: entry.kind.symbolName)
            }
        } else {
            ContentUnavailableView("This Item Is No Longer Available", systemImage: "questionmark.folder")
        }
    }
}
#endif
