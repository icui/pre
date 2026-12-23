import AppKit
import EditorCore
import PreHostUI
import SwiftUI

/// This Mac's Run on and Isolation choice for each workspace (step 37). App-wide so every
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
            var preference = newValue
            // Remote runs always use a worktree.
            if preference.host != .thisMac { preference.isolation = .worktree }
            RunDestinations.shared.set(preference, for: mainFolder)
            objectWillChange.send()
        }
    }

    var linkedRemoteFolder: RemoteWorkspaceFolder? {
        mainFolder.flatMap { RunDestinations.shared.remoteFolder(for: $0) }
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

    /// Preview and send this workspace's repository to a host (step 31).
    func showHostTransfer(to hostID: UUID? = nil, opensTerminal: Bool = false,
                          splitting edge: MainAreaLayout.Edge? = nil, asPopup: Bool? = nil) {
        guard let mainFolder else { NSSound.beep(); return }
        hostTransfer = HostTransferController(window: self, folder: mainFolder, hostID: hostID,
                                              opensTerminal: opensTerminal, splitting: edge, asPopup: asPopup)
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

/// Run with Options: one run's task, host and isolation, without changing the workspace's choice.
@MainActor
final class RunOptionsController: ObservableObject, Identifiable {
    enum Isolation: Hashable {
        case current, newWorktree, join(RunWorktree), joinRemote(id: String, path: String, label: String)
    }

    weak var window: WorkspaceWindowModel?
    @Published var taskLabel: String
    @Published var host: TaskHost {
        didSet {
            if host != .thisMac {
                if case .current = isolation { isolation = .newWorktree }
                if case .join = isolation { isolation = .newWorktree }
            } else {
                if case .joinRemote = isolation { isolation = .newWorktree }
            }
            refreshRemoteWorktrees()
            refreshDetails()
        }
    }
    @Published var isolation: Isolation { didSet { refreshDetails() } }
    @Published var includeDrafts = true { didSet { refreshDetails() } }
    @Published var selectedUntracked: Set<String> = [] { didSet { refreshDetails() } }
    @Published private(set) var worktrees: [RunWorktree]
    @Published private(set) var remoteWorktrees: [ManagedWorktreeStatus] = []
    @Published private(set) var loadingRemoteWorktrees = false
    @Published private(set) var inputs: String?
    @Published private(set) var changedInputs: [String]?
    @Published private(set) var draftPaths: [String] = []
    @Published private(set) var untrackedPaths: [String] = []
    private var details: Task<Void, Never>?
    private var remoteFetch: Task<Void, Never>?

    init(window: WorkspaceWindowModel, task: TaskDefinition) {
        self.window = window
        taskLabel = task.label
        let preference = window.runDestinationPreference
        host = preference.host
        isolation = preference.isolation == .worktree ? .newWorktree : .current
        worktrees = window.runWorktrees
        refreshRemoteWorktrees()
        refreshDetails()
    }

    var tasks: [TaskDefinition] { window?.tasksCatalog.tasks ?? [] }

    var destination: RunDestination {
        switch isolation {
        case .current: RunDestination(host: host, folder: .current)
        case .newWorktree: RunDestination(host: host, folder: .newWorktree)
        case .join(let record): RunDestination(host: host, folder: .join(record))
        case .joinRemote(let id, let path, let label): RunDestination(host: host, folder: .joinRemote(id: id, path: path, label: label))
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
        let untracked: [String]? = host == .thisMac ? nil : untrackedPaths.filter(selectedUntracked.contains)
        window.runTask(task, destination: destination, includeDrafts: includeDrafts, includeUntracked: untracked)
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
        let chosenUntracked = selectedUntracked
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
                if let snap = try? await GitSnapshot.inputs(root: root, drafts: drafts.keys.sorted()), !Task.isCancelled {
                    untrackedPaths = snap.untracked
                    let pruned = selectedUntracked.intersection(snap.untracked)
                    if pruned != selectedUntracked { selectedUntracked = pruned }
                    if isRemote {
                        // Remote snapshots only send untracked files explicitly opted in.
                        let included = SnapshotInputs(staged: snap.staged, unstaged: snap.unstaged,
                                                      untracked: snap.untracked.filter(chosenUntracked.contains),
                                                      drafts: snap.drafts)
                        inputs = included.summary
                    } else {
                        inputs = snap.summary
                    }
                } else if !Task.isCancelled {
                    inputs = "Couldn’t read the repository."
                }
            case .join(let record):
                let changed = (try? await RunWorktrees.changedInputs(since: record, mainCheckout: root, drafts: drafts)) ?? []
                if !Task.isCancelled { changedInputs = changed }
            case .joinRemote:
                return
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
              let main = window?.mainCheckoutFolder,
              let project = try? HostProjectIDs.identity(for: main) else { return }
        loadingRemoteWorktrees = true
        remoteFetch = Task { [weak self] in
            defer { self?.loadingRemoteWorktrees = false }
            let session = ExecutionHostsModel.shared.session(profile)
            guard let connection = try? await session.backend.open(profile, workspace: project, progress: { _ in }) else { return }
            defer { connection.close() }
            if let list = try? await connection.worktrees(), !Task.isCancelled {
                self?.remoteWorktrees = list.filter { $0.problem == nil }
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
                      "Isolation", folders: folders, folder: $options.isolation)
            }
            .formStyle(.columns)
            details
            HStack {
                Text("This run only. Workspace › Tasks › Run on and Isolation set the default.")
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

    private typealias Picks = DestinationPicker<TaskHost, RunOptionsController.Isolation>

    private var folders: [[Picks.Choice<RunOptionsController.Isolation>]] {
        var fresh: [Picks.Choice<RunOptionsController.Isolation>] = []
        if options.host == .thisMac {
            fresh.append(.init("Current Workspace", .current))
            if options.window?.git != nil { fresh.append(.init("New Worktree", .newWorktree)) }
            return [fresh, options.worktrees.map { record in
                .init("Join \(record.id) · \(record.label)\(record.awaitingReview ? " · awaiting review" : "")", .join(record))
            }]
        } else {
            if options.window?.git != nil { fresh.append(.init("Clean Snapshot", .newWorktree)) }
            return [fresh, options.remoteWorktrees.map { status in
                .init("Build in \(status.id.prefix(8)) · \(status.label) (\(status.summary))",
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
                switch options.isolation {
                case .current:
                    Text("Runs directly in the workspace folder and can change its files.")
                        .foregroundStyle(.secondary)
                case .newWorktree:
                    if options.host == .thisMac {
                        Text("Copies HEAD with \(options.inputs ?? "…") into a separate detached checkout. "
                             + "Your index, branches and files stay as they are.")
                            .foregroundStyle(.secondary)
                    } else {
                        Text("Sends a verified clean snapshot (HEAD with \(options.inputs ?? "…")) to \(options.host.displayName). "
                             + "Reuses an idle clean build worktree and its caches when safe; generated files stay remote.")
                            .foregroundStyle(.secondary)
                    }
                    if !options.draftPaths.isEmpty {
                        Toggle("Include unsaved changes in \(options.draftPaths.count == 1 ? "1 file" : "\(options.draftPaths.count) files")",
                               isOn: $options.includeDrafts)
                            .toggleStyle(.switch)
                            .controlSize(.small)
                            .help(options.draftPaths.joined(separator: "\n"))
                    }
                    if options.host != .thisMac, !options.untrackedPaths.isEmpty {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Untracked files (not sent unless checked):")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            ScrollView {
                                VStack(alignment: .leading, spacing: 3) {
                                    ForEach(options.untrackedPaths, id: \.self) { path in
                                        HStack(spacing: 6) {
                                            Toggle(path, isOn: Binding(
                                                get: { options.selectedUntracked.contains(path) },
                                                set: { on in
                                                    if on { options.selectedUntracked.insert(path) }
                                                    else { options.selectedUntracked.remove(path) }
                                                }
                                            ))
                                            .controlSize(.small)
                                            if GitTransfer.looksSecret(path) {
                                                Label("may hold a secret", systemImage: "key")
                                                    .font(.caption2)
                                                    .foregroundStyle(.orange)
                                            }
                                        }
                                    }
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .frame(maxHeight: 96)
                        }
                    }
                case .join:
                    joinDetails
                case .joinRemote(let id, _, _):
                    Text("Inputs are live in worktree \(id.prefix(8)) on \(options.host.displayName). "
                         + "Pre captures its starting revision and never cleans or resets its files.")
                        .foregroundStyle(.secondary)
                }
            }
        }
        .font(.callout)
        .fixedSize(horizontal: false, vertical: true)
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
    @ObservedObject private var destinations = RunDestinations.shared
    @ObservedObject private var hosts = ExecutionHostsModel.shared

    var body: some View {
        if let window, window.mainFolder != nil {
            let preference = window.runDestinationPreference
            Picker("Run on", selection: Binding(get: { preference.host }, set: { window.runDestinationPreference.host = $0 })) {
                ForEach(window.runHosts, id: \.self) { Text($0.displayName).tag($0) }
            }
        }
    }
}

/// The Tasks menu's Isolation and run options for the workspace on this Mac.
struct RunDestinationMenus: View {
    let window: WorkspaceWindowModel?
    @ObservedObject private var destinations = RunDestinations.shared

    var body: some View {
        if let window, window.mainFolder != nil {
            let preference = window.runDestinationPreference
            Picker("Isolation", selection: Binding(get: { preference.isolation }, set: { window.runDestinationPreference.isolation = $0 })) {
                // Only choices that can run: remote runs need a worktree, worktrees need Git.
                if preference.host == .thisMac {
                    Text(RunIsolation.currentWorkspace.title).tag(RunIsolation.currentWorkspace)
                }
                if window.git != nil || preference.isolation == .worktree {
                    Text(RunIsolation.worktree.title).tag(RunIsolation.worktree)
                }
            }
            switch window.checkRunDestination(preference.destination) {
            case .ready(let text): Text("Runs on \(text)")
            case .unavailable(let reason): Text(reason)
            }
            Button("Run Task with Options…") { window.showRunOptions() }
                .disabled(window.tasksCatalog.tasks.isEmpty)
            Button("Send to Host…") { window.showHostTransfer() }
        }
    }
}
