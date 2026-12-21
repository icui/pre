#if os(iOS)
import EditorCore
import PreWorkspaceUI
import SwiftUI

/// The main area: panes in the shared split layout, draggable dividers, and stacked popup cards
/// on top. Frames come from `SplitGeometry` and card motion runs on `PreWorkspaceUI`'s shared
/// `CardMotionChrome` and `Motion.spring`, so a pane keeps its view when the tree changes.
struct MainAreaView: View {
    @EnvironmentObject private var model: IPadModel

    var body: some View {
        if model.workspace == nil {
            ContentUnavailableView("No Project Open", systemImage: "folder",
                                   description: Text("Choose a project, or use + to add one."))
        } else {
            MainAreaCanvas(popupMotion: model.popupMotion)
                .background(Color(uiColor: .systemGroupedBackground))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .principal) { WorkspaceCommandBar() }
                ToolbarItem(placement: .primaryAction) {
                    Menu {
                        if model.git != nil || model.gitRepositoryError != nil {
                            Button("Changes", systemImage: "arrow.triangle.branch") { model.open(model.git?.changes ?? .changes(count: 0)) }
                        } else if !model.hasGitDirectory {
                            Button("Initialize Git Repository", systemImage: "arrow.triangle.branch") { model.initializeRepository() }
                        }
                        Divider()
                        Button("Find in Files…", systemImage: "magnifyingglass") { model.perform(.findInFiles) }
                        Button("Settings…", systemImage: "gearshape") { model.perform(.settings) }
                        Button("Pre User Guide", systemImage: "book") { model.perform(.userGuide) }
                        Button("Quick Start", systemImage: "lightbulb") { model.perform(.quickStart) }
                    } label: {
                        Label("Workspace", systemImage: "ellipsis.circle")
                    }
                }
            }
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
            .alert("New Branch", isPresented: $model.isCreatingBranch) {
                TextField("Branch name", text: $model.newBranchName)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                Button("Cancel", role: .cancel) {}
                Button("Create") { model.confirmCreateBranch() }
            } message: {
                Text("Creates a new local branch at HEAD and switches to it.")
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

    static let space = "PreMainArea"
}

/// Canvas laying out sibling pane cards, blank slots, dividers, and stacked popups with
/// `PreWorkspaceUI`'s shared `CardMotionChrome`, `PopupStackLayout`, and `Motion.spring`.
private struct MainAreaCanvas: View {
    @EnvironmentObject private var model: IPadModel
    @ObservedObject var popupMotion: PopupMotionCoordinator
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private struct Card: Identifiable {
        let id: String
        let entryID: SmartEntry.ID
        let pane: MainAreaLayout.PaneID?
        let popup: PresentedPopup?
        let stackIndex: Int
        let stackDepth: Int
        let frame: CGRect
    }

    private struct BlankSlot: Identifiable {
        let id: MainAreaLayout.PaneID
        let frame: CGRect
    }

    private func innerArea(for size: CGSize) -> CGRect {
        let side: CGFloat = 8, top: CGFloat = 6, bottom: CGFloat = 8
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
            let allowBackgroundHits = topPopup == nil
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
                        .dropDestination(for: PaneDrag.self) { items, point in
                            guard let item = items.first else { return false }
                            return model.drop(item.id, on: nil, at: point, size: area.size)
                        }
                        .position(x: area.midX, y: area.midY)
                        .environment(\.isOccludedByPopup, !allowBackgroundHits)
                        .allowsHitTesting(allowBackgroundHits)
                }

                if !popupMotion.popups.isEmpty {
                    Color.black.opacity(0.12 * stack.backdropFloatFraction)
                        .ignoresSafeArea()
                        .contentShape(.rect)
                        .allowsHitTesting(topPopup?.isPresented == true)
                        .onTapGesture { model.closePopup() }
                        .accessibilityLabel("Dismiss popup")
                        .accessibilityAddTraits(.isButton)
                        .zIndex(1)
                }

                ForEach(blankSlots) { slot in
                    let isFocused = showsFocus && layout.focusedPane == slot.id
                    BlankPane(pane: slot.id, isFocused: isFocused)
                        .frame(width: slot.frame.width, height: slot.frame.height)
                        .dropDestination(for: PaneDrag.self) { items, point in
                            guard let item = items.first else { return false }
                            return model.drop(item.id, on: slot.id, at: point, size: slot.frame.size)
                        }
                        .simultaneousGesture(TapGesture().onEnded { model.focus(slot.id) })
                        .position(x: slot.frame.midX, y: slot.frame.midY)
                        .environment(\.isOccludedByPopup, !allowBackgroundHits)
                        .allowsHitTesting(allowBackgroundHits)
                        .transition(Motion.paneTransition(reduceMotion: reduceMotion))
                        .zIndex(slot.id == layout.focusedPane ? 0.25 : 0)
                }

                ForEach(cards) { card in
                    let floating = card.popup
                    let depth = card.stackDepth
                    let isFloatingPopup = floating != nil && floating?.fixedTarget == nil
                    let isMinimizing = floating?.fixedTarget != nil
                    let isDismissingInPlace = isFloatingPopup && floating?.isDismissing == true && floating?.hasRowSource == false
                    let target = floating.map { popupMotion.targetFrame(for: $0) } ?? card.frame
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
                        (floating.paneFraction == 0 && floating.fixedTarget == nil)
                            ? Motion.inPlacePopupTransition(reduceMotion: reduceMotion, anchor: insertionAnchor)
                            : .identity
                    } else {
                        Motion.paneTransition(reduceMotion: reduceMotion)
                    }
                    let hasFocusBorder = !isFloatingPopup && !isMinimizing && showsFocus
                        && allowBackgroundHits && card.pane == layout.focusedPane

                    IPadCardContent(
                        entryID: card.entryID,
                        pane: isFloatingPopup ? nil : card.pane,
                        isPopup: isFloatingPopup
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
                        isAnyPopupDragging: false,
                        hasFocusBorder: hasFocusBorder,
                        accessibilityLabel: "\(isFloatingPopup ? "Popup" : "Pane"): \(entry?.title ?? "Pane")",
                        onTapRecessed: floating.map { popup in { model.popToPopup(id: popup.id) } },
                        decorator: IPadCardChromeDecorator(
                            isFloatingPopup: isFloatingPopup,
                            isMinimizing: isMinimizing,
                            depth: depth,
                            pane: card.pane,
                            entryID: card.entryID,
                            model: model
                        )
                    ))
                    .opacity(reduceMotion && !isDismissingInPlace ? min(floating?.fraction ?? 1, 1) : 1)
                    .allowsHitTesting(floating != nil ? (depth > 0 ? true : floating!.isPresented) : allowBackgroundHits)
                    .transition(cardTransition)
                    .zIndex(floating != nil ? (2.0 + Double(card.stackIndex) * 0.01) : (card.pane == layout.focusedPane ? 0.5 : 0))
                }

                ForEach(geometry.dividers) { divider in
                    DividerHandle(divider: divider, origin: area.origin)
                        .allowsHitTesting(allowBackgroundHits)
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
            .coordinateSpace(.named(MainAreaView.space))
            .animation(reduceMotion ? nil : Motion.spring, value: layout.root)
            .onChange(of: bounds, initial: true) { _, next in
                popupMotion.bounds = next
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

/// iPad-specific drop target, pinch-to-minimize, and tap-to-focus hooks plugged into `CardMotionChrome`.
private struct IPadCardChromeDecorator: CardChromeDecorator {
    let isFloatingPopup: Bool
    let isMinimizing: Bool
    let depth: Int
    let pane: MainAreaLayout.PaneID?
    let entryID: SmartEntry.ID
    let model: IPadModel

    @MainActor
    func modifier(for size: CGSize) -> Modifier {
        Modifier(
            isFloatingPopup: isFloatingPopup,
            isMinimizing: isMinimizing,
            depth: depth,
            pane: pane,
            entryID: entryID,
            size: size,
            model: model
        )
    }

    struct Modifier: ViewModifier {
        let isFloatingPopup: Bool
        let isMinimizing: Bool
        let depth: Int
        let pane: MainAreaLayout.PaneID?
        let entryID: SmartEntry.ID
        let size: CGSize
        let model: IPadModel

        func body(content: Content) -> some View {
            if isMinimizing || depth > 0 {
                content
            } else if isFloatingPopup {
                content
                    .modifier(MinimizePinch {
                        if model.area.popup?.entry == entryID { model.closePopup() }
                    })
            } else if let pane {
                content
                    .dropDestination(for: PaneDrag.self) { items, point in
                        guard let item = items.first else { return false }
                        return model.drop(item.id, on: pane, at: point, size: size)
                    }
                    .modifier(MinimizePinch {
                        if model.area.layout.entry(in: pane) == entryID { model.minimizePane(pane) }
                    })
                    .simultaneousGesture(TapGesture().onEnded { model.focus(pane) })
            } else {
                content
            }
        }
    }
}

/// Shared header, divider and entry content for both docked panes and floating popups on iPad.
private struct IPadCardContent: View {
    @EnvironmentObject private var model: IPadModel
    let entryID: SmartEntry.ID
    let pane: MainAreaLayout.PaneID?
    let isPopup: Bool

    var body: some View {
        let entry = model.entry(id: entryID)
        VStack(spacing: 0) {
            PaneHeader(entry: entry, pane: isPopup ? nil : pane) {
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

/// Leave body drags to text selection and native scroll views.
private struct HeaderSwipe: ViewModifier {
    let target: CardSwipeTarget?
    let perform: (CardSwipeTarget.Action) -> Void
    @GestureState private var active = false
    @State private var tracker = SwipeTracker()
    @State private var fired = false

    func body(content: Content) -> some View {
        content.simultaneousGesture(DragGesture(minimumDistance: 6)
            .updating($active) { _, active, _ in active = true }
            .onChanged { value in
                guard !fired else { return }
                tracker.move(dx: value.translation.width - tracker.travelX,
                             dy: value.translation.height - tracker.travelY)
                if let action = target?.action(for: tracker, releasing: false) {
                    fired = true
                    perform(action)
                }
            }
            .onEnded { _ in
                if !fired, let action = target?.action(for: tracker, releasing: true) { perform(action) }
            })
            .onChange(of: active) {
                if !active { tracker = SwipeTracker(); fired = false }
            }
    }
}

private struct MinimizePinch: ViewModifier {
    let minimize: () -> Void
    @GestureState private var active = false
    @State private var tracker = PinchTracker()

    func body(content: Content) -> some View {
        content.simultaneousGesture(MagnifyGesture()
            .updating($active) { _, active, _ in active = true }
            .onChanged { value in
                if tracker.move(value.magnification - 1 - tracker.magnification) { minimize() }
            })
            .onChange(of: active) { if !active { tracker = PinchTracker() } }
    }
}

/// The shared pane header: icon, title and trailing actions.
private struct PaneHeader<Actions: View>: View {
    @EnvironmentObject private var model: IPadModel
    let entry: SmartEntry?
    let pane: MainAreaLayout.PaneID?
    @ViewBuilder let actions: () -> Actions

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                history
                title.frame(minWidth: 94, idealWidth: 94)
                fileActions
                actions()
            }
            HStack(spacing: 6) {
                title
                Menu {
                    history
                    fileActions
                    actions()
                } label: {
                    Label("Pane Actions", systemImage: "ellipsis.circle")
                }
            }
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.borderless)
        .foregroundStyle(.secondary)
        .padding(.horizontal, PopupMetrics.titleInset)
        .frame(height: PopupMetrics.headerHeight)
        .contentShape(Rectangle())
        .modifier(HeaderSwipe(target: pane == nil ? .popup : entry.map { .paneTitle($0.id) }) { action in
            switch action {
            case .expand: model.expandPopup()
            case .dismiss: model.closePopup()
            case .floatPane(let id):
                if let entry, entry.id == id { model.showPopup(entry) }
            default: break
            }
        })
    }

    private var title: some View {
        PaneTitle(entry: entry, provisional: pane.map { model.area.layout.isProvisional($0) } ?? false)
            .foregroundStyle(.primary)
            .labelStyle(.titleAndIcon)
            .onTapGesture(count: 2) { if let pane { model.commitProvisional(pane) } }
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
            Picker("File view", selection: Binding(
                get: { model.previews.contains(url) },
                set: { preview in
                    if preview { model.previews.insert(url) } else { model.previews.remove(url) }
                }
            )) {
                Label("File", systemImage: "doc.text").tag(false)
                Label("Preview", systemImage: "eye").tag(true)
            }
            .pickerStyle(.segmented)
            .frame(width: 84)
        }
        if let url = entry?.url, model.buffers[url]?.isEdited == true {
            Button("Save", systemImage: "square.and.arrow.down") { model.save(url) }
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

/// An empty slot: a dashed outline with the project's entries to open here.
private struct BlankPane: View {
    @EnvironmentObject private var model: IPadModel
    let pane: MainAreaLayout.PaneID?
    var isFocused: Bool = false

    var body: some View {
        VStack(spacing: 12) {
            if let pane {
                HStack {
                    Spacer()
                    LayoutMenu(pane: pane)
                    if model.area.layout.slots.count > 1 {
                        Button("Close Split", systemImage: "xmark") { model.close(pane, collapseSlot: true) }
                    }
                }
                .labelStyle(.iconOnly)
                .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            let entries = Array(model.sidebar.visibleEntries.prefix(6))
            ForEach(entries) { entry in
                Button {
                    if let pane { model.focus(pane) }
                    model.open(entry)
                } label: {
                    SmartEntryLabel(entry: model.decorated(entry), selected: false, emphasized: false)
                        .frame(maxWidth: 280)
                }
                .buttonStyle(.bordered)
                .foregroundStyle(.primary)
            }
            Spacer(minLength: 0)
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            RoundedRectangle(cornerRadius: PopupMetrics.cornerRadius, style: .continuous)
                .fill(Color.secondary.opacity(isFocused ? 0.08 : 0.04))
        )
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
            case .mainFolder, .folder:
                if let url = entry.url { ExplorerView(root: url, inPopup: inPopup).id(url) }
            case .file:
                if let url = entry.url { FileContent(url: url, pane: pane).id(url) }
            case .find:
                ProjectFind(inPopup: inPopup)
            case .changes:
                IPadChangesView(inPopup: inPopup)
            case .diff, .commit:
                IPadGitDiffView(entry: entry)
            case .settings:
                WorkspaceSettings()
            case .help:
                GuideView(library: model.guide)
            default:
                ContentUnavailableView("Not Available on iPad Yet", systemImage: entry.kind.symbolName)
            }
        } else {
            ContentUnavailableView("This Item Is No Longer Available", systemImage: "questionmark.folder")
        }
    }
}
#endif
