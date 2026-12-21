#if os(iOS)
import EditorCore
import PreWorkspaceUI
import SwiftUI

/// The main area: panes in the shared split layout, draggable dividers, and the popup card on
/// top. Frames come from `SplitGeometry`, so a pane keeps its view when the tree changes.
struct MainAreaView: View {
    @EnvironmentObject private var model: IPadModel

    var body: some View {
        if model.workspace == nil {
            ContentUnavailableView("No Project Open", systemImage: "folder",
                                   description: Text("Choose a project, or use + to add one."))
        } else {
            GeometryReader { proxy in
                let layout = model.area.layout
                let geometry = SplitGeometry(root: layout.root, size: proxy.size, fractions: layout.splitFractionsCGFloat)
                ZStack(alignment: .topLeading) {
                    if geometry.panes.isEmpty {
                        BlankPane(pane: nil)
                            .dropDestination(for: PaneDrag.self) { items, point in
                                guard let item = items.first else { return false }
                                return model.drop(item.id, on: nil, at: point, size: proxy.size)
                            }
                    }
                    ForEach(geometry.panes) { pane in
                        PaneView(pane: pane.id, entryID: pane.entry, showsFocus: geometry.panes.count > 1)
                            .frame(width: pane.frame.width, height: pane.frame.height)
                            .dropDestination(for: PaneDrag.self) { items, point in
                                guard let item = items.first else { return false }
                                return model.drop(item.id, on: pane.id, at: point, size: pane.frame.size)
                            }
                            .offset(x: pane.frame.minX, y: pane.frame.minY)
                    }
                    ForEach(geometry.dividers) { divider in
                        DividerHandle(divider: divider)
                    }
                }
                .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
                .coordinateSpace(.named(MainAreaView.space))
                .overlay {
                    if let popup = model.area.popup {
                        PopupCard(entryID: popup.entry, size: proxy.size)
                            .transition(.scale(scale: 0.96).combined(with: .opacity))
                    }
                }
                .animation(.snappy(duration: 0.2), value: model.area.popups.map(\.entry))
            }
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

/// The gap between two panes. Dragging resizes; a double tap resets to half.
private struct DividerHandle: View {
    @EnvironmentObject private var model: IPadModel
    let divider: SplitGeometry.Divider

    var body: some View {
        Color.clear
            .contentShape(Rectangle())
            .frame(width: divider.horizontal ? max(divider.frame.width, 20) : divider.frame.width,
                   height: divider.horizontal ? divider.frame.height : max(divider.frame.height, 20))
            .offset(x: divider.frame.midX - (divider.horizontal ? max(divider.frame.width, 20) : divider.frame.width) / 2,
                    y: divider.frame.midY - (divider.horizontal ? divider.frame.height : max(divider.frame.height, 20)) / 2)
            .gesture(divider.resizeGesture(in: MainAreaView.space, minimumDistance: 2) { fraction, _ in
                model.setSplitFraction(Double(fraction), for: divider.id)
            })
            .onTapGesture(count: 2) { model.resetSplitFraction(for: divider.id) }
            .hoverEffect(.highlight)
            .accessibilityLabel(divider.horizontal ? "Vertical split divider" : "Horizontal split divider")
            .accessibilityHint("Drag to resize. Double-tap to reset.")
    }
}

/// One pane: a header with the entry's icon and title, history, layout menu and close, above
/// the entry's content. Tapping anywhere in it focuses it.
private struct PaneView: View {
    @EnvironmentObject private var model: IPadModel
    let pane: MainAreaLayout.PaneID
    let entryID: String?
    let showsFocus: Bool

    var body: some View {
        let focused = model.area.layout.focusedPane == pane
        VStack(spacing: 0) {
            if let entryID {
                let entry = model.entry(id: entryID)
                PaneHeader(entry: entry, pane: pane) {
                    LayoutMenu(pane: pane)
                    Button("Close Pane", systemImage: "xmark") { model.close(pane) }
                }
                Divider()
                EntryContent(entryID: entryID, pane: pane, inPopup: false)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                BlankPane(pane: pane)
            }
        }
        .background(Color(uiColor: .systemBackground))
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(focused && showsFocus ? Color.accentColor.opacity(0.6) : Color(uiColor: .separator),
                              lineWidth: focused && showsFocus ? 1.5 : 0.5)
        }
        .padding(4)
        .modifier(MinimizePinch { if let entryID, model.area.layout.entry(in: pane) == entryID { model.close(pane) } })
        .simultaneousGesture(TapGesture().onEnded { model.focus(pane) })
        .accessibilityElement(children: .contain)
        .accessibilityLabel(focused ? "Focused pane" : "Pane")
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
        .padding(.horizontal, 10)
        .frame(height: 44)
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
        .overlay {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(style: StrokeStyle(lineWidth: 1, dash: [5, 4]))
                .foregroundStyle(.tertiary)
        }
        .accessibilityLabel("Empty pane")
    }
}

/// The top popup, floating over the panes. Tapping outside dismisses it; Expand moves it into a pane.
private struct PopupCard: View {
    @EnvironmentObject private var model: IPadModel
    let entryID: String
    let size: CGSize

    var body: some View {
        let entry = model.entry(id: entryID)
        ZStack {
            Color.black.opacity(0.12)
                .ignoresSafeArea()
                .onTapGesture { model.closePopup() }
                .accessibilityLabel("Dismiss popup")
                .accessibilityAddTraits(.isButton)
            VStack(spacing: 0) {
                PaneHeader(entry: entry, pane: nil) {
                    Button("Expand to Pane", systemImage: "arrow.up.left.and.arrow.down.right") { model.expandPopup() }
                    Button("Close", systemImage: "xmark") { model.closePopup() }
                        .keyboardShortcut(.cancelAction)
                }
                Divider()
                EntryContent(entryID: entryID, pane: nil, inPopup: true)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .frame(width: min(size.width - 48, max(size.width * 0.72, 520)),
                   height: min(size.height - 48, max(size.height * 0.78, 420)))
            .background(Color(uiColor: .systemBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(Color(uiColor: .separator), lineWidth: 0.5)
            }
            .shadow(color: .black.opacity(0.18), radius: 24, y: 8)
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Popup")
            .modifier(MinimizePinch { if model.area.popup?.entry == entryID { model.closePopup() } })
        }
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
