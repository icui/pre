import AppKit
import EditorCore
import PreHostUI
import SwiftUI

/// This Mac's Run on choice for each workspace (step 37). App-wide so every
/// window of a workspace and the Tasks menu agree.
@MainActor
final class RunDestinations: ObservableObject {
    static let shared = RunDestinations()
    @Published private(set) var store = RunDestinationStore.load()

    func preference(for workspace: URL) -> RunDestinationPreference {
        store.preference(for: workspace)
    }

    func set(_ preference: RunDestinationPreference, for workspace: URL) {
        store.set(preference, for: workspace)
        try? store.save()
    }

    func setWorktreeParent(_ parent: URL?, for mainCheckout: URL) {
        store.setWorktreeParent(parent, for: mainCheckout)
        try? store.save()
    }

    func remoteFolder(for workspace: URL) -> RemoteWorkspaceFolder? {
        store.remoteFolder(for: FileNode.canonical(workspace).path)
    }

    func chosenHostFolder(for workspace: URL) -> RemoteWorkspaceFolder? {
        guard case .remote(let id, _) = preference(for: workspace).host else { return nil }
        return store.chosenHostFolder(for: FileNode.canonical(workspace).path, on: id)
    }

    func startWorktree(at folder: URL, from mainCheckout: URL) {
        store.startWorktree(at: folder, from: mainCheckout)
        try? store.save()
    }

    func setRemoteFolder(_ folder: RemoteWorkspaceFolder?, for workspace: URL) {
        store.setRemoteFolder(folder, for: FileNode.canonical(workspace).path)
        try? store.save()
    }
}

extension WorkspaceWindowModel {
    var runDestinationPreference: RunDestinationPreference {
        get { mainFolder.map { RunDestinations.shared.preference(for: $0) } ?? RunDestinationPreference() }
        set {
            guard let mainFolder else { return }
            let previous = RunDestinations.shared.preference(for: mainFolder)
            if case .remote(let oldID, _) = previous.host, previous.host != newValue.host {
                hostSync.cancelPendingSave(for: git?.root ?? mainFolder, on: oldID)
            }
            RunDestinations.shared.set(newValue, for: mainFolder)
            objectWillChange.send()
        }
    }

    var linkedRemoteFolder: RemoteWorkspaceFolder? {
        mainFolder.flatMap { RunDestinations.shared.remoteFolder(for: $0) }
    }

    /// The host's own folder this workspace works in, when that's chosen over the synced folder.
    var chosenHostFolder: RemoteWorkspaceFolder? {
        mainFolder.flatMap { RunDestinations.shared.chosenHostFolder(for: $0) }
    }

    /// Switch between the synced folder and the host's own.
    func useHostFolder(_ use: Bool) {
        guard let mainFolder, var folder = linkedRemoteFolder else { return }
        folder.isChosen = use
        RunDestinations.shared.setRemoteFolder(folder, for: mainFolder)
        objectWillChange.send()
        if use {
            hostSync.cancelPendingSave(for: git?.root ?? mainFolder, on: folder.hostID)
            refreshHostBranch()
        }
    }

    func refreshHostBranch() {
        guard let mainFolder, let folder = chosenHostFolder else { return }
        Task { await hostSync.refreshBranch(of: folder, for: mainFolder) }
    }

    /// Where `task`, or a terminal, goes unless a run says otherwise.
    func runDestination(for task: TaskDefinition? = nil) -> RunDestination {
        runDestinationPreference.destination(for: task, hostFolder: chosenHostFolder)
    }

    func runInNewWorktree(_ task: TaskDefinition) {
        runTask(task, destination: RunDestination(host: runDestinationPreference.host, folder: .newWorktree))
    }

    /// The host this workspace's tasks and terminals run on, or nil for This Mac.
    var remoteHostName: String? {
        guard case .remote(_, let name) = runDestinationPreference.host else { return nil }
        return name
    }

    /// The hosts a run can name: This Mac and Settings › Hosts.
    var runHosts: [TaskHost] {
        [.thisMac] + ExecutionHostsModel.shared.list.hosts.map { .remote(id: $0.id, name: $0.name) }
    }

    /// Why `host` can't take a task from this window, if it can't.
    func runHostProblem(_ host: TaskHost) -> String? {
        guard case .remote(let id, _) = host else { return nil }
        guard ExecutionHostsModel.shared.list.hosts.contains(where: { $0.id == id }) else {
            return "\(host.displayName) is no longer in Settings › Hosts."
        }
        return nil
    }

    func checkRunDestination(_ destination: RunDestination) -> RunDestination.Check {
        destination.check(workspaceName: mainFolder?.lastPathComponent ?? "This window",
                          isGitRepository: git != nil, hostProblem: runHostProblem(destination.host))
    }

    /// The repository's main checkout, which every window of the repository shares.
    var mainCheckoutFolder: URL? { git.map { $0.mainWorktree?.url ?? $0.root } }

    /// The managed worktrees of this window's repository on this Mac.
    var worktreeManager: ManagedWorktrees? {
        guard let main = mainCheckoutFolder, let project = try? HostProjectIDs.identity(for: main) else { return nil }
        return RunWorktrees.manager(project: project.value, mainCheckout: main,
                                    parents: RunDestinations.shared.store.worktreeParents(for: main))
    }

    /// Existing run worktrees of this window's repository, newest first.
    var runWorktrees: [RunWorktree] { worktreeManager?.records() ?? [] }

    /// Unsaved text of files inside the repository, by repository-relative path, as it would be saved.
    func unsavedDrafts(in root: URL) -> [String: Data] {
        let prefix = FileNode.canonical(root).path + "/"
        var drafts: [String: Data] = [:]
        for buffer in unsavedBuffers where buffer.untitledID == nil && buffer.url.path.hasPrefix(prefix) {
            let path = String(buffer.url.path.dropFirst(prefix.count))
            // `.pre/` never goes into a worktree, so its unsaved files aren't inputs.
            if !GitSnapshot.isPrivate(path), let data = try? TextFile.encode(buffer.storage.string, format: buffer.format) {
                drafts[path] = data
            }
        }
        return drafts
    }

    /// `unsavedDrafts(in:)` without ignored files, which no worktree or transfer holds.
    func sendableDrafts(in root: URL) async -> [String: Data] {
        let drafts = unsavedDrafts(in: root)
        let sendable = Set(await GitSnapshot.sendableDrafts(Array(drafts.keys), root: root))
        return drafts.filter { sendable.contains($0.key) }
    }

    /// The workspace folder inside a copy of the repository at `worktree`.
    func runWorkspaceFolder(in worktree: RunWorktree) -> URL? {
        guard let mainFolder, let root = git?.root else { return nil }
        let rootPath = FileNode.canonical(root).path
        let folder = FileNode.canonical(mainFolder).path
        guard folder == rootPath || folder.hasPrefix(rootPath + "/") else { return nil }
        let relative = String(folder.dropFirst(rootPath.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        return relative.isEmpty ? worktree.folder : worktree.folder.appending(path: relative, directoryHint: .isDirectory)
    }

    func showRunOptions(for task: TaskDefinition? = nil) {
        let tasks = tasksCatalog.tasks
        guard mainFolder != nil, let first = task ?? tasks.first(where: { $0.label == selectedTitlebarTaskLabel }) ?? tasks.first else {
            NSSound.beep()
            return
        }
        runOptions = RunOptionsController(window: self, task: first)
    }

    /// Schedules a background sync when files inside this workspace are saved and its remote
    /// host is using the synced folder. Always clears remembered uploaded drafts for saved files,
    /// even when another destination is currently selected.
    func noteFilesSaved(_ urls: [URL]) {
        guard let mainFolder else { return }
        let root = git?.root ?? mainFolder
        let prefix = FileNode.canonical(root).path + "/"
        let paths = urls.compactMap { url -> String? in
            let path = FileNode.canonical(url).path
            guard path.hasPrefix(prefix) else { return nil }
            let relative = String(path.dropFirst(prefix.count))
            return GitSnapshot.isPrivate(relative) ? nil : relative
        }
        guard !paths.isEmpty else { return }
        hostSync.clearUploadedDrafts(in: root, savedPaths: paths)
        guard chosenHostFolder == nil,
              case .remote(let hostID, _) = runDestinationPreference.host,
              let host = ExecutionHostsModel.shared.list.hosts.first(where: { $0.id == hostID }) else { return }
        hostSync.noteSaved(in: mainFolder, root: root, savedPaths: paths, on: host)
    }

    /// Bring the synced folder on `host` up to date, for shells already open in it.
    func syncNow(on host: ExecutionHostProfile, showingChanges: Bool = false) {
        guard let mainFolder else { return }
        Task { [weak self] in
            guard let self else { return }
            let problem = await hostSync.syncNow(mainFolder, on: host, showingChanges: showingChanges)
            if git == nil { refreshGit(immediate: true) }
            if let problem { presentRunError(title: "Couldn’t Sync to \(host.name)", message: problem) }
        }
    }

    /// Choose which held files go to `host`, then send them.
    func reviewFilesNotSent(to host: ExecutionHostProfile) {
        guard let mainFolder else { return }
        Task { [weak self] in
            guard let self else { return }
            do {
                if try await hostSync.reviewHeldFiles(mainFolder, on: host) { syncNow(on: host) }
            } catch {
                presentRunError(title: "Couldn’t Read the Files", message: error.localizedDescription)
            }
        }
    }

    /// Shows the worktree in Finder. Other apps can change it from there and never say when they're
    /// done, so it's held until it's released or removed on purpose.
    func revealRunWorktree(_ record: RunWorktree) {
        _ = try? worktreeManager?.update(record.id) { $0.openedOutside = true }
        NSWorkspace.shared.activateFileViewerSelecting([record.folder])
    }

    func openRunWorktree(_ record: RunWorktree) {
        if let openWindowHandler { openWindowHandler(record.folder) } else { NSSound.beep() }
    }

    /// Asks, then removes the worktree and everything in it. The workspace isn't touched.
    func discardRunWorktree(_ record: RunWorktree) {
        guard let manager = worktreeManager else { return }
        let users = WorkspaceRegistry.shared.worktreeUsers(of: record.folder)
        guard users.isEmpty else {
            presentRunError(title: "Worktree \(record.id) Is in Use",
                            message: "Stop or close \(users.joined(separator: ", ")) before discarding it.")
            return
        }
        let edits = taskWorktreeEdits.first { taskRuns.run($0.key)?.worktree?.id == record.id }?.value.count
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Discard worktree \(record.id)?"
        alert.informativeText = (edits.map { $0 == 1 ? "Its 1 edited file is" : "Its \($0) edited files are" } ?? "Its files are")
            + " deleted with the folder \(TerminalSession.abbreviate(record.folder)). Chats saved in it are deleted too. Your workspace isn’t changed."
        alert.addButton(withTitle: "Discard").hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
        let perform = { [weak self] in
            Task { @MainActor in
                do {
                    let users = WorkspaceRegistry.shared.worktreeUsers(of: record.folder)
                    guard users.isEmpty else { throw ManagedWorktreeError.inUse(record.id) }
                    try manager.update(record.id) { $0.openedOutside = false }
                    try await manager.remove(record.id, discardingChanges: true)
                    self?.refreshRelatedRepoWindows(mainWorktreePath: self?.git?.mainWorktree?.path)
                } catch {
                    self?.presentRunError(title: "Couldn’t Discard Worktree \(record.id)", message: error.localizedDescription)
                }
            }
        }
        if let window {
            alert.beginSheetModal(for: window) { if $0 == .alertFirstButtonReturn { perform() } }
        } else if alert.runModal() == .alertFirstButtonReturn {
            perform()
        }
    }

    func presentRunError(title: String, message: String) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: "OK")
        if let window { alert.beginSheetModal(for: window) } else { alert.runModal() }
    }
}

/// Run with Options: one run's task, host and folder, without changing the workspace's choice.
@MainActor
final class RunOptionsController: ObservableObject, Identifiable {
    enum Folder: Hashable {
        /// The workspace's folder, or its synced folder on a host.
        case current, newWorktree, join(RunWorktree), joinRemote(id: String, path: String, label: String), hostFolder(path: String)
    }

    weak var window: WorkspaceWindowModel?
    @Published var taskLabel: String
    @Published var host: TaskHost {
        didSet {
            // A worktree to join is on the host chosen before.
            if folder != .newWorktree { folder = defaultFolder }
            refreshRemoteWorktrees()
            refreshDetails()
        }
    }
    @Published var folder: Folder = .current { didSet { refreshDetails() } }
    @Published var includeDrafts = true { didSet { refreshDetails() } }
    @Published private(set) var worktrees: [RunWorktree]
    @Published private(set) var remoteWorktrees: [ManagedWorktreeStatus] = []
    @Published private(set) var loadingRemoteWorktrees = false
    @Published private(set) var inputs: String?
    @Published private(set) var changedInputs: [String]?
    @Published private(set) var draftPaths: [String] = []
    private var details: Task<Void, Never>?
    private var remoteFetch: Task<Void, Never>?

    init(window: WorkspaceWindowModel, task: TaskDefinition) {
        self.window = window
        taskLabel = task.label
        host = window.runDestinationPreference.host
        worktrees = window.runWorktrees
        folder = task.runsInNewWorktree ? .newWorktree : defaultFolder
        refreshRemoteWorktrees()
        refreshDetails()
    }

    /// The host's own folder, where one is linked on the chosen host.
    var hostFolder: RemoteWorkspaceFolder? {
        guard case .remote(let id, _) = host, let linked = window?.linkedRemoteFolder, linked.hostID == id else { return nil }
        return linked
    }

    private var defaultFolder: Folder {
        hostFolder.flatMap { $0.isChosen ? .hostFolder(path: $0.path) : nil } ?? .current
    }

    /// The host folder's branch, once known.
    var hostBranch: String? { hostFolder.flatMap { window?.hostSync.branch(of: $0) } }

    var tasks: [TaskDefinition] { window?.tasksCatalog.tasks ?? [] }

    var destination: RunDestination {
        switch folder {
        case .current: RunDestination(host: host, folder: .current)
        case .newWorktree: RunDestination(host: host, folder: .newWorktree)
        case .join(let record): RunDestination(host: host, folder: .join(record))
        case .joinRemote(let id, let path, let label): RunDestination(host: host, folder: .joinRemote(id: id, path: path, label: label))
        case .hostFolder(let path): RunDestination(host: host, folder: .hostFolder(path: path))
        }
    }

    var check: RunDestination.Check {
        window?.checkRunDestination(destination) ?? .unavailable("The window closed.")
    }

    var joinProblem: String? {
        guard case .join(let record) = destination.folder else { return nil }
        return RunWorktrees.joinProblem(record, label: taskLabel)
    }

    func users(of record: RunWorktree) -> [String] {
        RunWorktreeLeases.shared.users(of: record.folder).map(\.label)
    }

    func run() {
        guard let window, let task = tasks.first(where: { $0.label == taskLabel }) else { return }
        window.runOptions = nil
        window.runTask(task, destination: destination, includeDrafts: draftPaths.isEmpty ? nil : includeDrafts)
    }

    /// Inputs for a new worktree, or what changed in the workspace since a joined one's baseline.
    private func refreshDetails() {
        details?.cancel()
        inputs = nil
        changedInputs = nil
        guard let root = window?.git?.root else { return }
        let include = includeDrafts
        let folder = destination.folder
        let isRemote = host != .thisMac
        details = Task { [weak self] in
            // Ignored files' unsaved edits are never copied, so they aren't offered or counted.
            let sendable = await self?.window?.sendableDrafts(in: root) ?? [:]
            guard !Task.isCancelled, let self else { return }
            draftPaths = sendable.keys.sorted()
            let drafts = include ? sendable : [:]
            switch folder {
            case .current:
                return
            case .newWorktree:
                if isRemote { return }
                if let snap = try? await GitSnapshot.inputs(root: root, drafts: drafts.keys.sorted()), !Task.isCancelled {
                    inputs = snap.summary
                } else if !Task.isCancelled {
                    inputs = "Couldn’t read the repository."
                }
            case .join(let record):
                let changed = (try? await RunWorktrees.changedInputs(since: record, mainCheckout: root, drafts: drafts)) ?? []
                if !Task.isCancelled { changedInputs = changed }
            case .joinRemote:
                return
            case .hostFolder:
                guard let window, let mainFolder = window.mainFolder, let linked = hostFolder else { return }
                await window.hostSync.refreshBranch(of: linked, for: mainFolder)
                objectWillChange.send()
            }
        }
    }

    /// Fetches existing managed worktrees on the chosen remote host so the user can explicitly
    /// build inside an existing agent or terminal worktree without cleaning or resetting it.
    private func refreshRemoteWorktrees() {
        remoteFetch?.cancel()
        remoteWorktrees = []
        loadingRemoteWorktrees = false
        guard case .remote(let hostID, _) = host,
              let profile = ExecutionHostsModel.shared.list.hosts.first(where: { $0.id == hostID }),
              let root = window?.git?.root,
              let project = try? HostProjectIDs.identity(for: root) else { return }
        loadingRemoteWorktrees = true
        remoteFetch = Task { [weak self] in
            defer { self?.loadingRemoteWorktrees = false }
            let session = ExecutionHostsModel.shared.session(profile)
            guard let connection = try? await session.backend.open(profile, workspace: project, progress: { _ in }) else { return }
            defer { connection.close() }
            if let list = try? await connection.worktrees(), !Task.isCancelled {
                self?.remoteWorktrees = list.filter { $0.problem == nil && !$0.isSyncedFolder }
            }
        }
    }
}

struct RunOptionsSheet: View {
    @ObservedObject var options: RunOptionsController
    @ObservedObject private var leases = RunWorktreeLeases.shared
    @Environment(\.dismiss) private var dismiss

    init(options: RunOptionsController) {
        self.options = options
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Run Task").font(.headline)
            Form {
                Picker("Task", selection: $options.taskLabel) {
                    ForEach(options.tasks, id: \.label) { Text($0.label).tag($0.label) }
                }
                Picks("Run on", places: (options.window?.runHosts ?? [.thisMac]).map { .init($0.displayName, $0) }, place: $options.host,
                      "Folder", folders: folders, folder: $options.folder)
            }
            .formStyle(.columns)
            details
            HStack {
                Text("This run only. Workspace › Run on sets the default host.")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Run") { options.run() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(options.check.problem != nil || options.joinProblem != nil)
            }
        }
        .padding(20)
        .frame(width: 520)
        .accessibilityIdentifier("PreRunOptionsSheet")
    }

    private typealias Picks = DestinationPicker<TaskHost, RunOptionsController.Folder>

    private var folders: [[Picks.Choice<RunOptionsController.Folder>]] {
        var fresh: [Picks.Choice<RunOptionsController.Folder>] = []
        if options.host == .thisMac {
            fresh.append(.init("Current Workspace", .current))
            if options.window?.git != nil { fresh.append(.init("New Worktree", .newWorktree)) }
            return [fresh, options.worktrees.map { record in
                .init("Join \(record.id) · \(record.label)\(record.awaitingReview ? " · awaiting review" : "")", .join(record))
            }]
        } else {
            fresh.append(.init("Synced Folder", .current))
            if let folder = options.hostFolder { fresh.append(.init("Host Folder", .hostFolder(path: folder.path))) }
            if options.window?.git != nil { fresh.append(.init("New Worktree", .newWorktree)) }
            return [fresh, options.remoteWorktrees.map { status in
                .init("Join \(status.id.prefix(8)) · \(status.label) (\(status.summary))",
                      .joinRemote(id: status.id, path: status.path, label: status.label))
            }]
        }
    }

    @ViewBuilder private var details: some View {
        VStack(alignment: .leading, spacing: 6) {
            switch options.check {
            case .ready(let text): Label(text, systemImage: "arrow.right.circle").accessibilityIdentifier("PreRunDestination")
            case .unavailable(let reason):
                Label(reason, systemImage: "exclamationmark.triangle").foregroundStyle(.red)
                    .accessibilityIdentifier("PreRunDestination")
            }
            if options.check.problem == nil {
                switch options.folder {
                case .current:
                    Text(options.host == .thisMac ? "Runs directly in the workspace folder and can change its files."
                         : "Your files on \(options.host.displayName), updated before the task starts. Terminals there share it, and build caches stay.")
                        .foregroundStyle(.secondary)
                    if options.host != .thisMac { draftsSwitch }
                case .newWorktree:
                    if options.host == .thisMac {
                        Text("Copies HEAD with \(options.inputs ?? "…") into a separate detached checkout. "
                             + "Your index, branches and files stay as they are.")
                            .foregroundStyle(.secondary)
                    } else {
                        Text("A separate copy on \(options.host.displayName) of the files as they are now. It starts without build caches.")
                            .foregroundStyle(.secondary)
                    }
                    draftsSwitch
                case .join:
                    joinDetails
                case .joinRemote(let id, _, _):
                    Text("Runs in worktree \(id.prefix(8)) on \(options.host.displayName) as it is, without your latest edits.")
                        .foregroundStyle(.secondary)
                case .hostFolder:
                    Text("Runs in the host’s own files\(options.hostBranch.map { ", now on \($0)" } ?? ""). Local edits aren’t sent to it.")
                        .foregroundStyle(.secondary)
                }
            }
        }
        .font(.callout)
        .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private var draftsSwitch: some View {
        if !options.draftPaths.isEmpty {
            Toggle("Include unsaved changes in \(options.draftPaths.count == 1 ? "1 file" : "\(options.draftPaths.count) files")",
                   isOn: $options.includeDrafts)
                .toggleStyle(.switch)
                .controlSize(.small)
                .help(options.draftPaths.joined(separator: "\n"))
        }
    }

    @ViewBuilder private var joinDetails: some View {
        if case .join(let record) = options.destination.folder {
            let users = options.users(of: record)
            Text(users.isEmpty ? "Nothing is running in it now." : "In use by \(users.map { "“\($0)”" }.joined(separator: ", ")).")
                .foregroundStyle(.secondary)
            if let changed = options.changedInputs {
                Text(changed.isEmpty
                     ? "The workspace matches its baseline."
                     : "Joining doesn’t refresh it: \(changed.count == 1 ? "1 workspace file differs" : "\(changed.count) workspace files differ") from its baseline (\(changed.prefix(4).joined(separator: ", "))\(changed.count > 4 ? ", …" : "")).")
                    .foregroundStyle(.secondary)
            }
            if let problem = options.joinProblem {
                Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(.red)
            }
        }
    }
}

/// Workspace › Run on: chooses where this workspace's tasks and terminals run on this Mac.
struct RunOnMenu: View {
    let window: WorkspaceWindowModel?

    // The items observe the window: in the menu bar, the same window reference before and after
    // a folder opens would otherwise leave them out.
    var body: some View {
        if let window { RunOnMenuItems(window: window) }
    }
}

private struct RunOnMenuItems: View {
    @ObservedObject var window: WorkspaceWindowModel
    @ObservedObject private var destinations = RunDestinations.shared
    @ObservedObject private var hosts = ExecutionHostsModel.shared

    var body: some View {
        if window.mainFolder != nil {
            let preference = window.runDestinationPreference
            Picker("Run on", selection: Binding(get: { preference.host }, set: { window.runDestinationPreference.host = $0 })) {
                ForEach(window.runHosts, id: \.self) { Text($0.displayName).tag($0) }
            }
            // Only for a workspace cloned from this host.
            if case .remote(let id, _) = preference.host, let folder = window.linkedRemoteFolder, folder.hostID == id {
                Picker("Folder", selection: Binding(get: { folder.isChosen }, set: { window.useHostFolder($0) })) {
                    Text("Synced Folder").tag(false)
                    Text("Host Folder").tag(true)
                }
            }
        }
    }
}

/// The Tasks menu's run options for the workspace on this Mac.
struct RunDestinationMenus: View {
    let window: WorkspaceWindowModel?

    // The items observe the window: in the menu bar, the same window reference before and after
    // a folder opens would otherwise leave them out.
    var body: some View {
        if let window { RunDestinationMenusItems(window: window) }
    }
}

private struct RunDestinationMenusItems: View {
    @ObservedObject var window: WorkspaceWindowModel
    @ObservedObject private var destinations = RunDestinations.shared

    var body: some View {
        if window.mainFolder != nil {
            switch window.checkRunDestination(window.runDestination()) {
            case .ready(let text): Text("Runs on \(text)")
            case .unavailable(let reason): Text(reason)
            }
            if window.git != nil, !window.tasksCatalog.tasks.isEmpty {
                Menu("Run in New Worktree") {
                    ForEach(window.tasksCatalog.tasks, id: \.label) { task in
                        Button(task.label) { window.runInNewWorktree(task) }
                    }
                }
            }
            Button("Run Task with Options…") { window.showRunOptions() }
                .disabled(window.tasksCatalog.tasks.isEmpty)
        }
    }
}
