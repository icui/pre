import AppKit
import EditorCore
import PreHostUI
import PreWorkspaceUI
import SwiftUI

/// Where each workspace's tasks, terminals and new chats run, chosen on this Mac. App-wide so every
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

    func startWorktree(at folder: URL, from mainCheckout: URL) {
        store.startWorktree(at: folder, from: mainCheckout)
        try? store.save()
    }
}

extension WorkspaceWindowModel {
    var runDestinationPreference: RunDestinationPreference {
        get { mainFolder.map { RunDestinations.shared.preference(for: $0) } ?? RunDestinationPreference() }
        set {
            guard let mainFolder else { return }
            RunDestinations.shared.set(newValue, for: mainFolder)
            objectWillChange.send()
        }
    }

    /// Run this workspace's tasks, terminals and new chats on `host` (nil: This Mac) from now on.
    func chooseRunHost(_ host: ExecutionHostProfile?) {
        runDestinationPreference = RunDestinationPreference(host: host.map { .remote(id: $0.id, name: $0.name) } ?? .thisMac)
    }

    /// The places a run can name: This Mac and each host.
    var runPlaces: [RunDestinationPreference] {
        [RunDestinationPreference()] + ExecutionHostsModel.shared.list.hosts.map { RunDestinationPreference(host: .remote(id: $0.id, name: $0.name)) }
    }

    // MARK: Branches on hosts

    /// What work on a host needs to know about the repository here. Throws outside a Git repository.
    func hostBranchContext() async throws -> HostBranchContext {
        if let git { return hostBranchContext(git.root) }
        guard let mainFolder else { throw CancellationError() }
        return hostBranchContext(try await GitTransfer.repositoryRoot(mainFolder))
    }

    func hostBranchContext(_ root: URL) -> HostBranchContext {
        HostBranchContext(root: root, service: hostGit(at: root), defaultBranch: configuredDefaultBranch,
                          mergeBaseBranch: git?.baseRelation?.base, gitHost: runDestinationPreference.host.hostID,
                          drafting: HostCommitDrafting(provider: intelligenceProvider, isAutomatic: autoGenerateCommitMessageEnabled, sessions: chats.sessions),
                          drafts: { [weak self] in Set(self?.unsavedDrafts(in: root).keys.map { $0 } ?? []) },
                          isBusy: { [weak self] in
            guard let self, git?.root == root else { return false }
            return chats.sessions.contains { ($0.isRunning || !self.backgroundTasks($0).isEmpty) && $0.place?.hostBranch == nil }
                || taskRuns.running.contains { $0.host.hostID == nil } || !busyTerminals.isEmpty
        },
                          holder: { [weak self] in self?.checkout(holding: $0) },
                          changeCheckout: { [weak self] write in
            guard let self else { throw CancellationError() }
            defer { refreshGit(immediate: true) }
            try await write(hostGit(at: root))
            await markCommittedChatReviews(in: root, amendedFrom: nil)
        })
    }

    /// Another checkout on this Mac that has `branch`: a workspace of this project, or any other worktree.
    private func checkout(holding branch: String) -> HostBranchContext? {
        if let model = workspaces?.all.first(where: { $0 !== self && $0.git?.checkedOutBranch == branch }), let root = model.git?.root {
            return model.hostBranchContext(root)
        }
        guard let git, git.isCheckedOutElsewhere(branch), let worktree = git.worktrees.first(where: { $0.branch == branch }) else { return nil }
        let folder = URL(fileURLWithPath: worktree.path, isDirectory: true), path = folder.resolvingSymlinksInPath().path
        // Its own window knows what's running and unsaved there.
        if let model = WorkspaceRegistry.shared.windows.first(where: { $0 !== self && $0.git?.root.resolvingSymlinksInPath().path == path }), let root = model.git?.root {
            return model.hostBranchContext(root)
        }
        return hostBranchContext(folder)
    }

    /// Commits made in a branch's worktree on a host cover its chats' runs.
    func connectHostBranches() {
        hostBranches.openChat = { [weak self] place, prompt in
            guard let self, let host = ExecutionHostsModel.shared.list.hosts.first(where: { $0.id == place.host }) else { return }
            newChat(prompt: prompt, attachments: [], place: ChatPlace(host: .remote(id: host.id, name: host.name), branch: place.branch, isFixed: true))
        }
        hostBranches.onCommit = { [weak self] in self?.chats.markReviewed(committedIn: $0.branch, on: $0.host) }
    }

    /// Checks the chosen host's worktrees again.
    func refreshChosenHost() {
        guard let git, let host = ExecutionHostsModel.shared.list.hosts.first(where: { $0.id == runDestinationPreference.host.hostID }) else { return }
        let context = hostBranchContext(git.root)
        Task { await hostBranches.refresh(context, on: host) }
    }

    /// A task, terminal command or chat reply finished there, so files and commits may have changed.
    func noteHostWorkEnded(on hostID: UUID) {
        guard let root = git?.root, let host = ExecutionHostsModel.shared.list.hosts.first(where: { $0.id == hostID }) else { return }
        let context = hostBranchContext(root)
        Task { await hostBranches.noteWorkEnded(context, on: host) }
    }

    /// `branch` is gone here. Hosts may still have a worktree of it.
    func offerHostDeletion(ofDeleted branch: String) async {
        guard let root = git?.root else { return }
        await hostBranches.offerDeletion(ofDeleted: branch, hostBranchContext(root))
    }

    /// How to replace a workspace's host that was removed, for alerts.
    static let chooseRunHostHint = "Choose another place under Workspace › Run On."

    var mergeHostStatus: GitMergeHostStatus? {
        guard let git, let host = runDestinationPreference.host.hostID else { return nil }
        return hostBranches.mergeHostStatus(in: git, on: host)
    }

    /// The host where this workspace's branches are merged and deleted, or nil for This Mac. One that was removed is never replaced by this Mac.
    func gitHost() throws -> ExecutionHostProfile? {
        let chosen = runDestinationPreference.host
        guard let id = chosen.hostID else { return nil }
        guard let host = ExecutionHostsModel.shared.list.hosts.first(where: { $0.id == id }) else {
            throw GitServiceError.refused("\(chosen.displayName) is no longer in Settings › Hosts. \(Self.chooseRunHostHint)")
        }
        return host
    }

    /// Runs `body` with the chosen host, if this workspace's branch changes there. False when it changes here, also to finish a merge,
    /// rebase or cherry-pick stopped here.
    func onGitHost(_ body: @escaping @MainActor (ExecutionHostProfile, HostBranchContext) async -> Void) -> Bool {
        guard let git, git.operation == nil else { return false }
        do {
            guard let host = try gitHost() else { return false }
            gitActionError = nil
            let context = hostBranchContext(git.root)
            Task { await body(host, context) }
        } catch { gitActionError = error.localizedDescription }
        return true
    }

    /// Whether commits are made on the chosen host now, and then says so. A merge, rebase or cherry-pick stopped here is finished here.
    func commitsOnHost() -> Bool {
        guard git?.operation == nil, runDestinationPreference.host != .thisMac else { return false }
        gitActionError = GitCommitHost.explanation(runDestinationPreference.host.displayName)
        return true
    }

    /// For the Changes list, while a host is chosen.
    func commitHost(_ repo: GitWorkspace) -> GitCommitHost? {
        let chosen = runDestinationPreference.host
        guard let id = chosen.hostID else { return nil }
        return GitCommitHost(name: chosen.displayName, isBusy: hostBranches.activity[id] != nil) { [weak self] changes in
            guard let self else { return }
            do {
                guard let host = try gitHost() else { return }
                let context = hostBranchContext(repo.root)
                Task { await self.hostBranches.moveEdits(changes, to: host, context) }
            } catch { gitActionError = error.localizedDescription }
        }
    }

    /// Why `host` can't take a task from this window, if it can't.
    func runHostProblem(_ host: TaskHost) -> String? {
        guard case .remote(let id, _) = host else { return nil }
        guard ExecutionHostsModel.shared.list.hosts.contains(where: { $0.id == id }) else {
            return "\(host.displayName) is no longer in Settings › Hosts."
        }
        return nil
    }

    /// "nuc · main": where runs in `place` work.
    func runPlace(_ place: RunDestinationPreference) -> String {
        guard let detail = place.host == .thisMac ? projectName : git?.checkedOutBranch else { return place.title }
        return "\(place.title) · \(detail)"
    }

    /// Unsaved text of files inside the repository, by repository-relative path, as it would be saved.
    func unsavedDrafts(in root: URL) -> [String: Data] {
        let prefix = FileNode.canonical(root).path + "/"
        var drafts: [String: Data] = [:]
        for buffer in unsavedBuffers where buffer.untitledID == nil && buffer.url.path.hasPrefix(prefix) {
            let path = String(buffer.url.path.dropFirst(prefix.count))
            // `.pre/` never goes to a host, so its unsaved files aren't inputs.
            if !GitSnapshot.isPrivate(path), let data = try? TextFile.encode(buffer.storage.string, format: buffer.format) {
                drafts[path] = data
            }
        }
        return drafts
    }

    func showRunOptions(for task: TaskDefinition? = nil) {
        let tasks = tasksCatalog.tasks
        guard mainFolder != nil, let first = task ?? tasks.first(where: { $0.label == selectedTitlebarTaskLabel }) ?? tasks.first else {
            NSSound.beep()
            return
        }
        runOptions = RunOptionsController(window: self, task: first)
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

/// Run with Options: one run's task and place, without changing the workspace's choice.
@MainActor
final class RunOptionsController: ObservableObject, Identifiable {
    weak var window: WorkspaceWindowModel?
    @Published var taskLabel: String
    @Published var place: RunDestinationPreference

    init(window: WorkspaceWindowModel, task: TaskDefinition) {
        self.window = window
        taskLabel = task.label
        place = window.runDestinationPreference
    }

    var tasks: [TaskDefinition] { window?.tasksCatalog.tasks ?? [] }

    var problem: String? {
        guard let window else { return "The window closed." }
        return window.runHostProblem(place.host)
    }

    func run() {
        guard let window, let task = tasks.first(where: { $0.label == taskLabel }) else { return }
        window.runOptions = nil
        window.runTask(task, on: place)
    }
}

struct RunOptionsSheet: View {
    @ObservedObject var options: RunOptionsController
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
                Picker("Run task on", selection: $options.place) {
                    ForEach(options.window?.runPlaces ?? [.init()], id: \.self) { Text($0.title).tag($0) }
                }
            }
            .formStyle(.columns)
            details
            HStack {
                Text("This run only. Workspace › Run On sets the default.")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(options.place.title("Run")) { options.run() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(options.problem != nil)
            }
        }
        .padding(20)
        .frame(width: 520)
        .accessibilityIdentifier("PreRunOptionsSheet")
    }

    @ViewBuilder private var details: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let problem = options.problem {
                Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(.red)
                    .accessibilityIdentifier("PreRunDestination")
            } else {
                Label(options.window?.runPlace(options.place) ?? "", systemImage: "arrow.right.circle")
                    .accessibilityIdentifier("PreRunDestination")
                Text(options.place.host == .thisMac ? "Runs directly in the workspace folder and can change its files."
                     : "Runs in this branch’s own folder on \(options.place.host.displayName). New commits are sent first; edits you haven’t committed stay here.")
                    .foregroundStyle(.secondary)
            }
        }
        .font(.callout)
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// Run On, in the Workspace menu and the Terminal entry's menu.
struct RunLocationSubmenu: View {
    let window: WorkspaceWindowModel?

    // The items observe the window: in the menu bar, the same window reference before and after
    // a folder opens would otherwise leave them out.
    var body: some View {
        if let window { Items(window: window) }
    }

    private struct Items: View {
        @ObservedObject var window: WorkspaceWindowModel

        var body: some View {
            if window.mainFolder != nil {
                Menu("Run On") { MacRunLocationMenu(window: window) }
            }
        }
    }
}

/// `HostBranchLocationMenu` for the window's workspace.
struct MacRunLocationMenu: View {
    @ObservedObject var window: WorkspaceWindowModel
    @ObservedObject private var destinations = RunDestinations.shared
    @ObservedObject private var hosts = ExecutionHostsModel.shared

    init(window: WorkspaceWindowModel) { self.window = window }

    var body: some View {
        if let root = window.git?.root ?? window.mainFolder {
            let host = window.runDestinationPreference.host
            HostBranchLocationMenu(sync: window.hostBranches, context: window.hostBranchContext(root), host: hosts.list.hosts.first { $0.id == host.hostID },
                                   problem: window.runHostProblem(host),
                                   choose: { window.chooseRunHost($0) },
                                   addHost: { window.isAddingRunHost = true },
                                   manageHosts: { window.showHostSettings() })
        }
    }
}

/// `HostBranchChatBadge` for a chat in the window. Nothing for one on this Mac.
struct MacChatHostBadge: View {
    @ObservedObject var window: WorkspaceWindowModel
    @ObservedObject private var destinations = RunDestinations.shared
    let session: ChatSession
    let showsName: Bool

    init(window: WorkspaceWindowModel, session: ChatSession, showsName: Bool) {
        self.window = window
        self.session = session
        self.showsName = showsName
    }

    var body: some View {
        let place = window.chatPlace(session)
        if place.host != .thisMac, let branch = place.branch {
            HostBranchChatBadge(host: place.host.displayName, branch: branch, current: window.git?.checkedOutBranch, showsName: showsName) { window.switchBranch($0) }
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
            let place = window.runDestinationPreference
            Text(window.runHostProblem(place.host) ?? "Runs on \(window.runPlace(place))")
            Button("Run Task with Options…") { window.showRunOptions() }
                .disabled(window.tasksCatalog.tasks.isEmpty)
        }
    }
}
