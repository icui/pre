#if os(iOS)
import EditorCore
import PreHostUI
import PreWorkspaceUI
import SwiftUI
import UniformTypeIdentifiers

extension UTType {
    static let paneEntry = UTType(exportedAs: "dev.ccui.pre.pane-entry", conformingTo: .data)
}

struct PaneDrag: Codable, Transferable {
    let id: String
    static var transferRepresentation: some TransferRepresentation {
        CodableRepresentation(contentType: .paneEntry)
            .visibility(.ownProcess)
    }

    static func itemProvider(for entryID: SmartEntry.ID) -> NSItemProvider {
        let provider = NSItemProvider()
        let payload = (try? JSONEncoder().encode(PaneDrag(id: entryID))) ?? Data(entryID.utf8)
        provider.registerDataRepresentation(forTypeIdentifier: UTType.paneEntry.identifier, visibility: .ownProcess) { completion in
            completion(payload, nil)
            return nil
        }
        return provider
    }

    static func decodeEntryID(from data: Data) -> SmartEntry.ID? {
        if let drag = try? JSONDecoder().decode(PaneDrag.self, from: data) {
            return drag.id
        }
        return String(data: data, encoding: .utf8)
    }
}

struct RootView: View {
    @EnvironmentObject private var model: IPadModel
    @EnvironmentObject private var hosts: HostsModel
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.undoManager) private var undoManager
    @State private var addedRunHost = false
    @State private var isWide = false
    private var window: CardWindow { model.cards.window }

    var body: some View {
        NavigationSplitView(columnVisibility: $model.columnVisibility) {
            EntrySidebar()
        } detail: {
            MainAreaView()
        }
        .onGeometryChange(for: Bool.self) { $0.size.width > $0.size.height } action: { isWide = $0 }
        .onChange(of: model.columnVisibility) { _, visibility in
            // In a tall window the system hides the sidebar itself, which isn't the person's choice.
            // Wait for a rotation to finish before checking.
            Task {
                try? await Task.sleep(for: .seconds(0.5))
                guard isWide, model.columnVisibility == visibility else { return }
                SidebarVisibility.save(visibility, project: model.selectedProject?.value.uuidString)
            }
        }
        .onChange(of: undoManager, initial: true) { model.undoManager = undoManager }
        .onChange(of: ObjectIdentifier(model)) { model.undoManager = undoManager }
        .overlay { CardOverlay(presenter: model.cards, window: window).id(ObjectIdentifier(model)).allowsHitTesting(false).accessibilityHidden(true) }
        .environment(window)
        .alert("New Project", isPresented: $model.isNamingNewProject) {
            TextField("Name", text: $model.newProjectName)
                .textInputAutocapitalization(.never)
            Button("Cancel", role: .cancel) {}
            Button("Create") {
                model.createProject(named: model.newProjectName)
            }
        } message: {
            Text("Creates a folder in On My iPad › Pre.")
        }
        .fileImporter(isPresented: $model.isPickingFolder, allowedContentTypes: [.folder]) { result in
            switch result {
            case .success(let url):
                model.addFolder(url, reconnecting: model.reconnectingProject)
                model.reconnectingProject = nil
            case .failure(let error):
                model.reconnectingProject = nil
                model.message = error.localizedDescription
            }
        }
        .alert("Pre", isPresented: Binding(get: { model.message != nil }, set: { if !$0 { model.message = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.message ?? "")
        }
        .modifier(IPadTaskPromptModifier())
        .modifier(IPadCloseUnsavedModifier())
        .modifier(IPadCloseChatModifier())
        .modifier(IPadClosePanesModifier())
        .modifier(IPadDeleteHistoryModifier())
        .background { ShortcutsOutsideMenus() }
        .background { PlanDialogs(plan: model.plan).id(ObjectIdentifier(model)) }
        .background { if let group = model.workspaces { WorkspaceDialogs(group) } }
        .sheet(isPresented: $model.isCloning) {
            CloneRepositoryView()
        }
        .sheet(isPresented: $model.isAddingHost, onDismiss: {
            // Not while the sheet is up: a popup opening in the same update keeps it from closing.
            if addedRunHost { model.showHosts() }
            addedRunHost = false
            model.isAddingRunHost = false
        }) {
            AddHostSheet { host in
                hosts.add(host)
                if model.isAddingRunHost {
                    model.chooseRunHost(host.id)
                    addedRunHost = true
                }
            }
        }
        .onChange(of: scenePhase) { _, phase in
            // Folders may have been added, renamed or deleted in Files meanwhile.
            if phase == .active { model.refreshProjects() }
            // Back in the foreground: retry a host connection now instead of after its backoff.
            if phase == .active { hosts.noteWake() }
            model.scenePhaseChanged(phase)
        }
    }
}

/// The sidebar holds only smart entries, identical to the Mac: Home when no project is open,
/// otherwise the project's folder and persistent entries above the divider, and recent entries
/// below.
private struct EntrySidebar: View {
    @EnvironmentObject private var model: IPadModel
    /// Observed for the names of its hosts (shown on the Terminal launcher row).
    @EnvironmentObject private var hosts: HostsModel
    @Environment(CardWindow.self) private var window

    var body: some View {
        entries
            .safeAreaBar(edge: .top) {
                if let group = model.workspaces, group.showsPicker(for: model) {
                    WorkspacePicker(group)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 8)
                        // The blur extends only behind a bar with something SwiftUI draws, and the pills are layers.
                        .background { Text(" ").accessibilityHidden(true) }
                }
            }
            // As on the Mac: a window shows the system's translucent sidebar material, which
            // the split view draws behind this list, and full screen a solid color close to panes.
            .background {
                if window.isFullScreen { PaneColors.sidebarBackground.ignoresSafeArea() }
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { SidebarBranchItem(model: model) }
    }

    private var entries: some View {
        let list = model.sidebar
        return List {
            ForEach(list.visiblePersistent) { row($0) }
            if !list.recent.isEmpty {
                Rectangle()
                    .fill(.separator)
                    .frame(height: 1)
                    .listRowInsets(EdgeInsets(top: 0, leading: 12, bottom: 0, trailing: 12))
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
                    .accessibilityHidden(true)
                ForEach(list.recent) { row($0) }
            }
        }
        .listStyle(.sidebar)
        .scrollContentBackground(.hidden)
        .environment(\.defaultMinListRowHeight, 8)
        .background(SidebarListHost(workspace: ObjectIdentifier(model)))
        .onHover { model.holdSidebarOrder($0) }
        .onDisappear { model.holdSidebarOrder(false) }
    }

    private func row(_ entry: SmartEntry) -> some View {
        SidebarEntryRow(entry: entry)
    }
}

private struct SidebarEntryRow: View {
    private static let cornerRadius = CardWindow.sidebarRowRadius
    private static let shape = RoundedRectangle(cornerRadius: cornerRadius)

    private struct RowStyle: ButtonStyle {
        let selected: Bool
        let isFullScreen: Bool

        func makeBody(configuration: Configuration) -> some View {
            configuration.label
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .contentShape(Rectangle())
                // The menu lifts the button without the list row background. Keep the
                // lifted surface opaque so its shadow stays outside the rounded edge. In a
                // window that would cover the translucent sidebar.
                .background {
                    if isFullScreen { shape.fill(PaneColors.sidebarBackground) }
                    shape.fill(Color.secondary.opacity(selected ? 0.16 : 0))
                }
                .contentShape([.contextMenuPreview, .dragPreview], shape)
        }
    }

    @EnvironmentObject private var model: IPadModel
    @Environment(CardWindow.self) private var window
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let entry: SmartEntry
    @State private var nudgeX: CGFloat = 0
    /// Width of the button at a row's trailing edge (Run or Stop, or a file's Git status).
    private static let trailingButtonWidth: CGFloat = 44

    var body: some View {
        let decorated = model.decorated(entry)
        let selected = model.area.activeEntry == entry.id
        let isInPane = model.area.layout.pane(containing: entry.id) != nil
        let isConfiguredTask = entry.kind == .build && SmartEntry.isConfiguredTaskID(entry.id)
        let swipeActions = model.swipeActions(decorated)
        Button {
            model.open(decorated, fromSidebar: true)
        } label: {
            SmartEntryLabel(entry: decorated, selected: selected, emphasized: false,
                            modeSymbol: entry.url.map { model.previews.contains($0) } == true ? "eye" : nil) {
                SmartEntryIcon(entry: decorated, isInPane: isInPane, emphasized: false)
            } trailing: {
                if entry.kind == .changes, case .count(let count) = decorated.badge {
                    Text(count, format: .number)
                        .font(.subheadline.monospacedDigit())
                        .fixedSize()
                } else {
                    SmartEntryBadgeSlot(badge: decorated.badge, emphasized: false)
                }
                // Room for the Run or Stop button drawn over the row.
                if isConfiguredTask { Color.clear.frame(width: Self.trailingButtonWidth - 12, height: 1) }
            }
                .frame(minHeight: 36)
                .offset(x: reduceMotion ? 0 : nudgeX)
                .accessibilityElement(children: .combine)
                .accessibilityLabel(decorated.accessibilityLabel(modeLabel: nil, outsideLocation: nil, rankingReason: entry.isPersistent ? nil : model.rankingReasons[entry.id]))
        }
        .buttonStyle(RowStyle(selected: selected, isFullScreen: window.isFullScreen))
        .overlay(alignment: .trailing) { trailingButton(decorated) }
        .listRowInsets(EdgeInsets())
        .background {
            SidebarRightSwipeRecognizer(
                entryID: entry.id, rows: window.sidebarRows,
                canPeek: model.area.popup?.entry != entry.id,
                onNudge: { offset in nudgeX = offset },
                onEndNudge: {
                    withAnimation(reduceMotion ? nil : Motion.spring) { nudgeX = 0 }
                },
                onPeek: { model.showPopup(decorated, fromSidebar: true) }
            )
            IPadEntryDragSource(
                entry: decorated, isInPane: isInPane, inList: true,
                onBeginDrag: { model.beginDrag(entry.id, isPopup: false) },
                onEndDrag: { model.endDrag() }
            )
        }
        .listRowBackground(Color.clear)
        // A full swipe closes only what the Mac closes without asking.
        .swipeActions(edge: .trailing, allowsFullSwipe: swipeActions == nil) {
            // False only for Home while no project is open: it stays.
            if model.canTogglePin(decorated) {
                switch swipeActions {
                case .saveOrDiscard:
                    if let url = entry.url {
                        Button("Save", systemImage: "square.and.arrow.down") { model.save(url) }
                        Button("Discard", systemImage: "trash", role: .destructive) { model.discardAndClose(decorated) }
                    }
                case .confirm where model.keepsInSidebar(decorated):
                    // Unpin, below.
                    EmptyView()
                case .confirm(let title):
                    if model.chats.session(entry.id) != nil {
                        // The swipe has already confirmed: it stops the reply and closes the chat.
                        Button(title, systemImage: "stop.fill") { model.closeEntry(entry.id, confirmed: true) }
                    } else {
                        Button(title, systemImage: decorated.isPersistent && title == "Hide" ? "eye.slash" : "xmark") {
                            model.closeEntry(entry.id)
                        }
                    }
                case nil:
                    Button(ContextMenuLabels.sidebarCloseTitle(for: decorated), systemImage: "xmark") { model.closeEntry(entry.id) }
                }
                pinAction(decorated).tint(.orange)
            }
        }
        .foregroundStyle(.primary)
        .contextMenu {
            if model.opensAsPopup(decorated) {
                Button("Open in Pane", systemImage: "rectangle.inset.filled") {
                    model.open(decorated, fromSidebar: true, asPopup: false, provisional: false)
                }
            } else {
                Button(EditorCommand.peekEntry.descriptor.title, systemImage: "rectangle.on.rectangle") {
                    model.showPopup(decorated, fromSidebar: true)
                }
            }
            if entry.kind == .file, let url = entry.url, let diff = model.gitDiffEntry(for: url) {
                Button("Peek Changes", systemImage: "plusminus") {
                    model.showPopup(diff, fromSidebar: true)
                }
            }
            if let segment = model.historySegment(for: entry) {
                Button("Show All in History", systemImage: "clock") {
                    model.showHistory(segment)
                }
            } else if entry.kind == .commit {
                Button("Show Commit History in Changes", systemImage: "clock") {
                    model.showCommitHistory()
                }
            }
            Menu("Open in Split", systemImage: "rectangle.split.2x1") {
                OpenInSplitMenuItems { edge in
                    model.open(decorated, splitting: edge)
                }
            }
            if model.canTogglePin(decorated) {
                pinAction(decorated)
            }

            if entry.kind == .build {
                let run = model.taskRuns.run(entry.id)
                let configuredTask = model.configuredTask(for: entry.id)
                if run != nil || configuredTask != nil {
                    Divider()
                    if let run {
                        if run.isRunning {
                            Button("Stop", systemImage: "stop.fill") { model.stopTask(entry.id) }
                        } else {
                            Button(run.place.title("Rerun"), systemImage: "arrow.clockwise") { model.rerunTask(entry.id) }
                                .disabled(model.startingRemoteReruns.contains(entry.id))
                        }
                        if run.problemCount > 0 {
                            Button("Show Problems", systemImage: "exclamationmark.triangle") { model.showProblems() }
                        }
                    } else if let task = configuredTask {
                        Button(model.taskPlace?.title("Run") ?? "Run", systemImage: "play.fill") { model.runTask(task) }
                    }
                    if let task = configuredTask, task.source == .workspace, let root = model.projectRoot {
                        let tasksURL = TasksFile.workspaceURL(mainFolder: root)
                        if FileManager.default.fileExists(atPath: tasksURL.path) {
                            Button("Edit tasks.json", systemImage: "doc.text") {
                                model.editWorkspaceTasks()
                            }
                        }
                    }
                }
            }

            if let chat = model.chats.session(entry.id), !chat.isFinished {
                Divider()
                if chat.isRunning {
                    Button("Stop", systemImage: "stop.fill") { model.stopChat(entry.id) }
                }
                Button("Finish Chat", systemImage: "checkmark") { model.confirmFinishChat(entry.id) }
            }

            if entry.id == SmartEntry.terminalLauncherID {
                Divider()
                Menu("Run On", systemImage: "server.rack") {
                    IPadRunLocationMenu()
                }
                Button("New Terminal with Options…", systemImage: "terminal") {
                    model.showTerminalOptions()
                }
            }

            if entry.kind == .terminal, let remote = model.hostTerminal(entry.id)?.remote {
                Divider()
                let remotePath = remote.terminal?.directory ?? remote.record.path
                let newTitle = remote.record.branch == nil
                    ? "New Terminal Here"
                    : "New Terminal on \(remote.record.placeTitle)"
                Button(newTitle, systemImage: "terminal") {
                    model.newHostTerminal(like: remote.record, remotePath: remotePath)
                }
                Button("Copy Remote Path", systemImage: "doc.on.doc") {
                    model.copyToPasteboard(remotePath)
                }
            }

            if entry.kind == .file, let url = entry.url {
                Divider()
                IPadAddToContextButton(url: url)
                Divider()
                if model.canMutateFileItem(url) {
                    Button(EditorCommand.renameFile.descriptor.title, systemImage: "pencil") {
                        model.begin(.rename, at: url)
                    }
                    Button(EditorCommand.duplicateFile.descriptor.title, systemImage: "plus.square.on.square") {
                        model.begin(.duplicate, at: url)
                    }
                    Button(EditorCommand.moveToTrash.descriptor.title, systemImage: "trash", role: .destructive) {
                        model.begin(.trash, at: url)
                    }
                }
                Button("New Chat with File", systemImage: "bubble.left") { model.newChat(with: url) }
                Button(EditorCommand.openContainingFolder.descriptor.title, systemImage: "folder") {
                    model.openContainingFolder(url)
                }
                .disabled(!model.canOpenContainingFolder(url))
            } else if entry.kind.showsExplorer, let url = entry.url {
                Divider()
                let isPinned = model.isFolderPinnedToEmptyPane(url)
                Button(ContextMenuLabels.emptyPanePinTitle(isPinned: isPinned),
                       systemImage: ContextMenuLabels.sidebarPinSymbol(isPersistent: isPinned)) {
                    model.toggleEmptyPanePinnedFolder(url)
                }
                Button("New File…", systemImage: "doc.badge.plus") {
                    model.begin(.file, at: url)
                }
                Button(EditorCommand.newFolder.descriptor.title, systemImage: "folder.badge.plus") {
                    model.begin(.folder, at: url)
                }
                Button("Open Enclosing Folder", systemImage: "folder") {
                    model.openEnclosingFolder(url)
                }
                .disabled(!model.canOpenEnclosingFolder(url))
                if entry.kind == .mainFolder {
                    Button("Open .pre Folder", systemImage: "folder") {
                        model.openPreFolder(main: url)
                    }
                    .disabled(!model.canOpenPreFolder(main: url))
                }
            }

            // One the person pinned has only Unpin, above.
            let canClose = model.canTogglePin(decorated) && !model.keepsInSidebar(decorated)
            if canClose { Divider() }
            if decorated.isPersistent, model.workspace != nil {
                Button(ContextMenuLabels.editPinnedEntries, systemImage: "list.bullet") { model.showPinnedEntrySettings() }
            }
            if canClose {
                Button(ContextMenuLabels.sidebarCloseTitle(for: decorated), systemImage: "xmark", role: .destructive) {
                    model.closeEntry(entry.id)
                }
            }
        }
    }

    /// A button beside the row's own, over its trailing edge: Run or Stop on a workspace task, and a changed
    /// file's Git status, which opens its changes.
    @ViewBuilder
    private func trailingButton(_ decorated: SmartEntry) -> some View {
        if entry.kind == .build, SmartEntry.isConfiguredTaskID(entry.id) {
            let run = model.taskRuns.run(entry.id)
            let isRunning = run?.isRunning == true
            let place = run?.place ?? model.taskPlace
            Button { model.stopOrRunConfiguredTask(entry.id) } label: {
                Image(systemName: isRunning ? "stop.fill" : "play.fill")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: Self.trailingButtonWidth)
                    .frame(maxHeight: .infinity)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .disabled(model.startingRemoteReruns.contains(entry.id))
            .accessibilityLabel(isRunning ? "Stop \(entry.title)" : place?.title("Run \(entry.title)") ?? "Run \(entry.title)")
        } else if case .git? = decorated.badge, let url = entry.url, let diff = model.gitDiffEntry(for: url) {
            Button { model.open(diff) } label: {
                Color.clear
                    .frame(width: Self.trailingButtonWidth)
                    .frame(maxHeight: .infinity)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("Show Changes for \(entry.title)")
        }
    }

    private func pinAction(_ entry: SmartEntry) -> some View {
        Button(ContextMenuLabels.sidebarPinTitle(isPersistent: entry.isPersistent),
               systemImage: ContextMenuLabels.sidebarPinSymbol(isPersistent: entry.isPersistent)) {
            model.togglePin(entry)
        }
    }
}

/// Add to Context: pins the file's text to the chat in view. With several in view, or none, it asks which.
private struct IPadAddToContextButton: View {
    @EnvironmentObject private var model: IPadModel
    let url: URL

    var body: some View {
        let shown = model.chats.active.filter { model.area.shownEntries.contains($0.id) }
        let choices = shown.isEmpty ? model.chats.active : shown
        if shown.count == 1, let chat = shown.first {
            Button("Add to Context", systemImage: "paperclip") { model.addToContext(url, of: chat.id) }
        } else if choices.isEmpty {
            Button("Add to Context", systemImage: "paperclip") { model.newChat(with: url) }
        } else {
            Menu("Add to Context", systemImage: "paperclip") {
                ForEach(choices, id: \.id) { chat in
                    Button(chat.title) { model.addToContext(url, of: chat.id) }
                }
                Divider()
                Button("New Chat") { model.newChat(with: url) }
            }
        }
    }
}

/// Unclips the sidebar `UICollectionView` and its hosting container so a long-pressed row's
/// context-menu lift shadow isn't cropped at the sidebar boundary during the lift animation.
/// Also crossfades the rows when the workspace changes.
private struct SidebarListHost: UIViewControllerRepresentable {
    let workspace: ObjectIdentifier

    func makeUIViewController(context: Context) -> Controller { Controller() }
    func updateUIViewController(_ controller: Controller, context: Context) {
        controller.configure()
        controller.show(workspace, animated: !context.environment.accessibilityReduceMotion)
    }

    final class Controller: UIViewController {
        private var workspace: ObjectIdentifier?

        /// One list serves every workspace, so a switch changes its rows in place. The system crossfades from
        /// what's on screen: rows both workspaces have look still, and building the new panes can't interrupt it.
        /// SwiftUI's own row animations start only sometimes here.
        func show(_ workspace: ObjectIdentifier, animated: Bool) {
            defer { self.workspace = workspace }
            guard animated, let previous = self.workspace, previous != workspace,
                  let list = hostingView.flatMap(findCollectionView) else { return }
            let fade = CATransition()
            fade.type = .fade
            fade.duration = Motion.workspaceDuration
            fade.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            list.layer.add(fade, forKey: kCATransition)
        }

        override func loadView() {
            let v = UIView()
            v.isUserInteractionEnabled = false
            v.backgroundColor = .clear
            view = v
        }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            configure()
            DispatchQueue.main.async { [weak self] in
                self?.configure()
            }
        }

        func configure() {
            navigationController?.view.clipsToBounds = false
            if let host = hostingView {
                host.clipsToBounds = false
                if let collectionView = findCollectionView(in: host) {
                    collectionView.clipsToBounds = false
                }
            }
        }

        private var hostingView: UIView? {
            if let parentView = parent?.view { return parentView }
            return view.superview?.superview
        }

        private func findCollectionView(in root: UIView) -> UICollectionView? {
            if let cv = root as? UICollectionView { return cv }
            for sub in root.subviews {
                if let cv = findCollectionView(in: sub) { return cv }
            }
            return nil
        }
    }
}

/// Attaches a rightward-only `UIPanGestureRecognizer` (touch + continuous trackpad scroll)
/// to the enclosing `List` cell so swiping right on a sidebar entry immediately peeks it as
/// a popup via `EditorCore.SwipeTracker`, matching Mac without fighting vertical scrolling,
/// trailing swipe actions, or drag-to-split.
private struct SidebarRightSwipeRecognizer: UIViewRepresentable {
    let entryID: SmartEntry.ID
    let rows: NSMapTable<NSString, UIView>
    let canPeek: Bool
    let onNudge: (CGFloat) -> Void
    let onEndNudge: () -> Void
    let onPeek: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    func makeUIView(context: Context) -> AnchorView {
        let view = AnchorView()
        view.onAttach = { [weak coordinator = context.coordinator] host in
            coordinator?.attach(to: host)
        }
        return view
    }

    func updateUIView(_ uiView: AnchorView, context: Context) {
        if context.coordinator.parent.entryID != entryID {
            rows.removeObject(forKey: context.coordinator.parent.entryID as NSString)
        }
        rows.setObject(uiView, forKey: entryID as NSString)
        context.coordinator.parent = self
        uiView.onAttach = { [weak coordinator = context.coordinator] host in
            coordinator?.attach(to: host)
        }
        if let host = uiView.enclosingCell {
            context.coordinator.attach(to: host)
        }
    }

    static func dismantleUIView(_ uiView: AnchorView, coordinator: Coordinator) {
        coordinator.detach()
    }

    final class AnchorView: UIView {
        var onAttach: ((UIView) -> Void)?

        override init(frame: CGRect) {
            super.init(frame: frame)
            isUserInteractionEnabled = false
            backgroundColor = .clear
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError() }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window != nil, let host = enclosingCell {
                onAttach?(host)
            }
        }
    }

    // Only an immediate finger swipe can peek. Once the finger rests, leave the
    // touch to UIKit's menu and drag interactions, even when it moves right.
    private final class PeekPan: UIPanGestureRecognizer {
        private var fingerDown: TimeInterval?

        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
            if let touch = touches.first, touch.type == .direct {
                fingerDown = touch.timestamp
            }
            super.touchesBegan(touches, with: event)
        }

        override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
            if state == .possible, let fingerDown, event.timestamp - fingerDown >= 0.35 {
                state = .failed
                return
            }
            super.touchesMoved(touches, with: event)
        }

        override func reset() {
            fingerDown = nil
            super.reset()
        }
    }

    @MainActor
    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var parent: SidebarRightSwipeRecognizer
        private weak var attachedView: UIView?
        private lazy var pan: UIPanGestureRecognizer = {
            let recognizer = PeekPan(target: self, action: #selector(handlePan(_:)))
            recognizer.delegate = self
            recognizer.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
            recognizer.allowedScrollTypesMask = .continuous
            recognizer.cancelsTouchesInView = true
            recognizer.delaysTouchesBegan = false
            recognizer.delaysTouchesEnded = false
            return recognizer
        }()
        private var tracker = SwipeTracker()
        private var lastTranslation: CGPoint = .zero
        private var fired = false
        private let haptic = UIImpactFeedbackGenerator(style: .light)

        private static let maxNudge: CGFloat = 8

        init(parent: SidebarRightSwipeRecognizer) {
            self.parent = parent
        }

        func attach(to view: UIView) {
            guard attachedView !== view else { return }
            detach()
            view.addGestureRecognizer(pan)
            attachedView = view
        }

        func detach() {
            if let attachedView {
                attachedView.removeGestureRecognizer(pan)
            }
            attachedView = nil
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard gestureRecognizer === pan, parent.canPeek, let view = attachedView else { return false }
            // While trailing swipe actions are revealed, let a rightward swipe close them
            // instead of opening a popup.
            if let cell = view as? UICollectionViewCell, cell.contentView.frame.minX < -1 { return false }
            if let cell = view as? UITableViewCell, cell.contentView.frame.minX < -1 { return false }
            let velocity = pan.velocity(in: view)
            let bias = SwipeTracker.Configuration().horizontalBias
            return velocity.x > 0 && abs(velocity.x) >= abs(velocity.y) * bias
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
            false
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldBeRequiredToFailBy otherGestureRecognizer: UIGestureRecognizer) -> Bool {
            gestureRecognizer === pan
                && (otherGestureRecognizer.view as? UIScrollView)?.panGestureRecognizer === otherGestureRecognizer
        }

        @objc private func handlePan(_ recognizer: UIPanGestureRecognizer) {
            guard let view = attachedView else { return }
            let translation = recognizer.translation(in: view)
            switch recognizer.state {
            case .began:
                tracker = SwipeTracker()
                lastTranslation = .zero
                fired = false
                haptic.prepare()
                feedDelta(to: translation)
            case .changed:
                guard !fired else { return }
                feedDelta(to: translation)
            case .ended:
                if !fired, tracker.end() == .openPopup {
                    triggerPeek()
                } else {
                    parent.onEndNudge()
                }
            case .cancelled, .failed:
                parent.onEndNudge()
            default:
                break
            }
        }

        private func feedDelta(to translation: CGPoint) {
            let dx = Double(translation.x - lastTranslation.x)
            let dy = Double(translation.y - lastTranslation.y)
            lastTranslation = translation
            tracker.move(dx: dx, dy: dy)
            if tracker.isPastRightTrigger {
                triggerPeek()
            } else {
                let damped = min(max(CGFloat(tracker.travelX), 0) * 0.25, Self.maxNudge)
                parent.onNudge(damped)
            }
        }

        private func triggerPeek() {
            fired = true
            haptic.impactOccurred()
            parent.onEndNudge()
            parent.onPeek()
        }
    }
}
#endif
