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
    /// `-PreiPadHosts YES` (simulator checks only, see docs/TEMPORARY.md) opens Hosts at launch.
    @State private var isShowingHosts = UserDefaults.standard.bool(forKey: "PreiPadHosts")
    @State private var isNaming = false
    @State private var newName = ""
    @State private var isPicking = false
    /// `-PreiPadClone YES` (simulator checks only, see docs/TEMPORARY.md) opens Clone Repository at launch.
    @State private var isCloning = UserDefaults.standard.bool(forKey: "PreiPadClone")
    /// The project being pointed at a newly chosen folder, nil when adding a new one.
    @State private var reconnecting: Identity<Workspace>?
    /// The sidebar shows the open project's entries; Back returns to the project list.
    @State private var sidebarPath: [Identity<Workspace>] = []

    var body: some View {
        NavigationSplitView {
            NavigationStack(path: $sidebarPath) {
                ProjectList(chooseFolder: chooseFolder, open: openProject)
                    .toolbar {
                        Menu {
                            Button("New Project…", systemImage: "folder.badge.plus") {
                                newName = ""
                                isNaming = true
                            }
                            Button("Open Folder from Files…", systemImage: "folder") { chooseFolder(nil) }
                            Button("Clone Repository…", systemImage: "arrow.down.doc") { isCloning = true }
                        } label: {
                            Label("Add", systemImage: "plus")
                        }
                        Button("Hosts", systemImage: "server.rack") { isShowingHosts = true }
                            .accessibilityIdentifier("PreHostsButton")
                    }
                    .navigationDestination(for: Identity<Workspace>.self) { _ in
                        EntrySidebar(chooseFolder: chooseFolder)
                    }
            }
        } detail: {
            MainAreaView()
        }
        .overlay { SidebarPopupMotion(popupMotion: model.popupMotion) }
        .onAppear {
            if let id = model.selectedProject, sidebarPath.isEmpty { sidebarPath = [id] }
        }
        .onChange(of: sidebarPath) { _, path in
            if path.isEmpty { model.select(nil) }
        }
        .alert("New Project", isPresented: $isNaming) {
            TextField("Name", text: $newName)
                .textInputAutocapitalization(.never)
            Button("Cancel", role: .cancel) {}
            Button("Create") {
                model.createProject(named: newName)
                if let id = model.selectedProject { sidebarPath = [id] }
            }
        } message: {
            Text("Creates a folder in On My iPad › Pre.")
        }
        .fileImporter(isPresented: $isPicking, allowedContentTypes: [.folder]) { result in
            switch result {
            case .success(let url):
                model.addFolder(url, reconnecting: reconnecting)
                if let id = model.selectedProject { sidebarPath = [id] }
            case .failure(let error): model.message = error.localizedDescription
            }
        }
        .alert("Pre", isPresented: Binding(get: { model.message != nil }, set: { if !$0 { model.message = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.message ?? "")
        }
        .modifier(IPadTaskPromptModifier())
        .sheet(isPresented: $isCloning) {
            CloneRepositoryView { id in sidebarPath = [id] }
        }
        .sheet(isPresented: $isShowingHosts) {
            HostsView(model: hosts)
                .presentationSizing(.page)
        }
        .onChange(of: scenePhase) { _, phase in
            // Folders may have been added, renamed or deleted in Files meanwhile.
            if phase == .active { model.refreshProjects() }
            // Back in the foreground: retry a host connection now instead of after its backoff.
            if phase == .active { hosts.noteWake() }
            if phase == .active { model.resumeHostTerminals() }
            if phase == .background { model.suspendHostTerminals() }
        }
    }

    private func openProject(_ id: Identity<Workspace>) {
        model.select(id)
        sidebarPath = [id]
    }

    private func chooseFolder(_ project: Identity<Workspace>?) {
        reconnecting = project
        isPicking = true
    }
}

private struct ProjectList: View {
    @EnvironmentObject private var model: IPadModel
    let chooseFolder: (Identity<Workspace>?) -> Void
    let open: (Identity<Workspace>) -> Void

    var body: some View {
        let local = model.library.projects.filter(\.isAppManaged)
        let external = model.library.projects.filter { !$0.isAppManaged }
        List {
            Section("On This iPad") {
                ForEach(local) { project in
                    Button { open(project.id) } label: {
                        Label(project.name, systemImage: "folder")
                    }
                    .foregroundStyle(.primary)
                    .listRowBackground(PaneColors.cardBackground)
                }
                if local.isEmpty {
                    Text("Use + to create a project.").foregroundStyle(.paneSecondary)
                        .listRowBackground(PaneColors.cardBackground)
                }
            }
            if !external.isEmpty {
                Section("From Files") {
                    ForEach(external) { project in
                        Button { open(project.id) } label: {
                            Label(project.name, systemImage: "folder.badge.person.crop")
                        }
                        .foregroundStyle(.primary)
                        .listRowBackground(PaneColors.cardBackground)
                        .contextMenu {
                            Button("Choose Folder Again…", systemImage: "folder") { chooseFolder(project.id) }
                            Button("Remove from List", systemImage: "minus.circle", role: .destructive) {
                                model.remove(project.id)
                            }
                        }
                    }
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(PaneColors.canvasBackground)
        .navigationTitle("Projects")
    }
}

/// The open project's smart entries: its folder pinned on top, then what was opened here,
/// most recent first. Rows use the same label as the Mac sidebar.
private struct EntrySidebar: View {
    @EnvironmentObject private var model: IPadModel
    let chooseFolder: (Identity<Workspace>?) -> Void

    var body: some View {
        Group {
            if let error = model.projectError, let id = model.selectedProject {
                ContentUnavailableView {
                    Label(model.library.project(id)?.name ?? "Project", systemImage: "folder.badge.questionmark")
                } description: {
                    Text(error.localizedDescription)
                } actions: {
                    if case .accessLost = error {
                        Button("Choose Folder Again…") { chooseFolder(id) }
                            .buttonStyle(.borderedProminent)
                    }
                    Button("Try Again") { model.select(id) }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(PaneColors.canvasBackground)
            } else {
                let list = model.sidebar
                List {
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
                .background(PaneColors.canvasBackground)
                .environment(\.defaultMinListRowHeight, 8)
            }
        }
        .navigationTitle(model.selectedProject.flatMap { model.library.project($0)?.name } ?? "Project")
        .navigationBarTitleDisplayMode(.inline)
        .background(SidebarNavigationHost())
    }

    private func row(_ entry: SmartEntry) -> some View {
        SidebarEntryRow(entry: entry)
    }
}

private struct SidebarEntryRow: View {
    private static let cornerRadius: CGFloat = 12
    private static let shape = RoundedRectangle(cornerRadius: cornerRadius)

    private struct RowStyle: ButtonStyle {
        let selected: Bool

        func makeBody(configuration: Configuration) -> some View {
            configuration.label
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .contentShape(Rectangle())
                // The menu lifts the button without the list row background. Keep the
                // lifted surface opaque so its shadow stays outside the rounded edge.
                .background {
                    shape.fill(PaneColors.canvasBackground)
                    shape.fill(Color.secondary.opacity(configuration.isPressed ? 0.22 : selected ? 0.16 : 0))
                }
                .contentShape([.contextMenuPreview, .dragPreview], shape)
        }
    }

    @Environment(\.self) private var environment
    @EnvironmentObject private var model: IPadModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let entry: SmartEntry
    @State private var nudgeX: CGFloat = 0

    var body: some View {
        let decorated = model.decorated(entry)
        let selected = model.area.activeEntry == entry.id
        let isInPane = model.area.layout.pane(containing: entry.id) != nil
        Button {
            model.open(decorated, fromSidebar: true)
        } label: {
            SmartEntryLabel(entry: decorated, selected: selected, emphasized: false,
                            isInPane: isInPane,
                            modeSymbol: entry.url.map { model.previews.contains($0) } == true ? "eye" : nil)
                .frame(minHeight: 36)
                .offset(x: reduceMotion ? 0 : nudgeX)
                .accessibilityElement(children: .combine)
                .accessibilityLabel(decorated.accessibilityLabel(modeLabel: nil, outsideLocation: nil, rankingReason: nil))
        }
        .buttonStyle(RowStyle(selected: selected))
        .listRowInsets(EdgeInsets())
        .background {
            SidebarRightSwipeRecognizer(
                entryID: entry.id, rows: model.sidebarRows,
                canPeek: model.area.popup?.entry != entry.id,
                onNudge: { offset in nudgeX = offset },
                onEndNudge: {
                    withAnimation(reduceMotion ? nil : Motion.spring) { nudgeX = 0 }
                },
                onPeek: { model.showPopup(decorated, fromSidebar: true) }
            )
            IPadEntryDragSource(
                entryID: entry.id,
                sidebarPreview: { cell in
                    // The context menu can hide the live cell before UIKit snapshots it.
                    let preview = HStack(spacing: 5) {
                        SmartEntryIcon(entry: decorated, isInPane: isInPane, emphasized: false)
                        Text(decorated.title)
                            .font(.callout)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .frame(maxWidth: min(240, cell.bounds.width))
                    .foregroundStyle(.primary)
                    .environment(\.colorScheme, environment.colorScheme)
                    .environment(\.dynamicTypeSize, environment.dynamicTypeSize)
                    .environment(\.iconPack, environment.iconPack)
                    let renderer = ImageRenderer(content: preview)
                    renderer.scale = environment.displayScale
                    guard let image = renderer.uiImage else { return nil }
                    let parameters = UIDragPreviewParameters()
                    parameters.visiblePath = UIBezierPath(roundedRect: CGRect(origin: .zero, size: image.size),
                                                          cornerRadius: Self.cornerRadius)
                    return UIDragPreview(view: UIImageView(image: image), parameters: parameters)
                },
                onBeginDrag: { model.beginDrag(entry.id, isPopup: false) },
                onEndDrag: { model.endDrag() }
            )
        }
        .listRowBackground(Color.clear)
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            if let url = entry.url, model.buffers[url]?.isEdited == true {
                Button("Save", systemImage: "square.and.arrow.down") { model.save(url) }
            } else if !decorated.isPersistent || entry.kind == .terminal {
                Button("Close", systemImage: "xmark") { model.closeEntry(entry.id) }
            }
            if entry.kind != .mainFolder && entry.kind != .changes && entry.kind != .terminal {
                pinAction(decorated).tint(.orange)
            }
        }
        .foregroundStyle(.primary)
        .contextMenu {
            Button(EditorCommand.peekEntry.descriptor.title, systemImage: "rectangle.on.rectangle") {
                model.showPopup(decorated, fromSidebar: true)
            }
            if entry.kind == .file, let url = entry.url, let diff = model.gitDiffEntry(for: url) {
                Button("Peek Changes", systemImage: "plusminus") {
                    model.showPopup(diff, fromSidebar: true)
                }
            }
            if entry.kind == .commit {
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
                            Button("Rerun", systemImage: "arrow.clockwise") { model.rerunTask(entry.id) }
                                .disabled(model.startingRemoteReruns.contains(entry.id))
                        }
                        if run.problemCount > 0 {
                            Button("Show Problems", systemImage: "exclamationmark.triangle") { model.showProblems() }
                        }
                    } else if let task = configuredTask {
                        Button("Run", systemImage: "play.fill") { model.runTask(task) }
                    }
                    if let task = configuredTask, task.source == .workspace, let root = model.workspace?.root {
                        let tasksURL = TasksFile.workspaceURL(mainFolder: root)
                        if FileManager.default.fileExists(atPath: tasksURL.path) {
                            Button("Edit tasks.json", systemImage: "doc.text") {
                                model.open(model.entry(for: tasksURL, isDirectory: false))
                            }
                        }
                    }
                }
            }

            if entry.kind == .terminal, let remote = model.hostTerminal(entry.id)?.remote {
                Divider()
                let remotePath = remote.terminal?.directory ?? remote.record.path
                let newTitle = remote.record.place == .hostFolder
                    ? "New Terminal Here"
                    : "New Terminal on \(remote.record.hostName)"
                Button(newTitle, systemImage: "terminal") {
                    model.newHostTerminal(like: remote.record, remotePath: remotePath)
                }
                Button("Copy Remote Path", systemImage: "doc.on.doc") {
                    model.copyToPasteboard(remotePath)
                }
            }

            if entry.kind == .file, let url = entry.url {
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
                Button(EditorCommand.openContainingFolder.descriptor.title, systemImage: "folder") {
                    model.openContainingFolder(url)
                }
                .disabled(!model.canOpenContainingFolder(url))
            } else if entry.kind.showsExplorer, let url = entry.url {
                Divider()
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

            if !decorated.isPersistent || entry.kind == .terminal
                || (entry.kind == .build && !SmartEntry.isConfiguredTaskID(entry.id)) {
                Divider()
                Button(ContextMenuLabels.sidebarCloseTitle(for: decorated), systemImage: "xmark", role: .destructive) {
                    model.closeEntry(entry.id)
                }
            }
        }
    }

    private func pinAction(_ entry: SmartEntry) -> some View {
        Button(ContextMenuLabels.sidebarPinTitle(isPersistent: entry.isPersistent),
               systemImage: ContextMenuLabels.sidebarPinSymbol(isPersistent: entry.isPersistent)) {
            model.togglePin(entry)
        }
    }
}

/// Configures the sidebar's `UINavigationController` and list clipping:
/// 1. Disables `UINavigationController`'s edge and full-content interactive pop gestures so
///    swiping right on sidebar entries peeks them as popups instead of popping to Projects.
/// 2. Unclips the sidebar `UICollectionView`, hosting view, and navigation container while
///    settled so a long-pressed row's context-menu lift shadow isn't cropped at the sidebar
///    boundary during the lift animation, while re-enabling clipping during push/pop transitions.
private struct SidebarNavigationHost: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> Controller { Controller() }
    func updateUIViewController(_ controller: Controller, context: Context) {
        controller.configure(allowOverflow: controller.isSettled)
    }

    final class Controller: UIViewController {
        private(set) var isSettled = false
        private weak var lastNavigationController: UINavigationController?

        override func loadView() {
            let v = UIView()
            v.isUserInteractionEnabled = false
            v.backgroundColor = .clear
            view = v
        }

        override func viewWillAppear(_ animated: Bool) {
            super.viewWillAppear(animated)
            disableInteractivePop()
            if let coordinator = transitionCoordinator {
                isSettled = false
                configure(allowOverflow: false)
                coordinator.animate(alongsideTransition: nil) { [weak self] context in
                    guard let self, !context.isCancelled else { return }
                    self.isSettled = true
                    self.configure(allowOverflow: true)
                }
            }
        }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            isSettled = true
            configure(allowOverflow: true)
            DispatchQueue.main.async { [weak self] in
                guard let self, self.isSettled else { return }
                self.configure(allowOverflow: true)
            }
        }

        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            isSettled = false
            configure(allowOverflow: false)
            if let coordinator = transitionCoordinator {
                coordinator.animate(alongsideTransition: nil) { [weak self] context in
                    guard let self, context.isCancelled else { return }
                    self.isSettled = true
                    self.configure(allowOverflow: true)
                }
            }
        }

        override func viewDidDisappear(_ animated: Bool) {
            super.viewDidDisappear(animated)
            isSettled = false
            configure(allowOverflow: false)
        }

        func configure(allowOverflow: Bool) {
            disableInteractivePop()
            let clips = !allowOverflow
            let nav = navigationController ?? lastNavigationController
            nav?.view.clipsToBounds = clips
            if let host = hostingView {
                host.clipsToBounds = clips
                if let collectionView = findCollectionView(in: host) {
                    collectionView.clipsToBounds = clips
                }
            }
        }

        private func disableInteractivePop() {
            guard let nav = navigationController else { return }
            lastNavigationController = nav
            nav.interactivePopGestureRecognizer?.isEnabled = false
            nav.interactiveContentPopGestureRecognizer?.isEnabled = false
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
