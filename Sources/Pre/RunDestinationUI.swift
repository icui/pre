import AppKit
import EditorCore
import PreHostUI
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
            let previous = RunDestinations.shared.preference(for: mainFolder)
            if case .remote(let oldID, _) = previous.host, previous.host != newValue.host {
                hostSync.cancelPendingSave(for: git?.root ?? mainFolder, on: oldID)
            }
            RunDestinations.shared.set(newValue, for: mainFolder)
            objectWillChange.send()
            // Files saved while work ran elsewhere weren't sent. Shells still open there need them.
            if previous.host != newValue.host, case .remote(let id, _) = newValue.host,
               let host = ExecutionHostsModel.shared.list.hosts.first(where: { $0.id == id }) {
                hostSync.noteSaved(in: mainFolder, root: git?.root ?? mainFolder, savedPaths: [], on: host)
            }
        }
    }

    /// Run this workspace's tasks, terminals and new chats on `host` (nil: This Mac) from now on, in
    /// `worktree` or its synced copy.
    func chooseRunHost(_ host: ExecutionHostProfile?, worktree: ChosenWorktree? = nil) {
        runDestinationPreference = RunDestinationPreference(host: host.map { .remote(id: $0.id, name: $0.name) } ?? .thisMac, worktree: worktree)
    }

    /// New Worktree under Run On: runs go there from now on.
    func newHostWorktree(on host: ExecutionHostProfile, asksForName: Bool) {
        guard let mainFolder else { return }
        let hasUnsavedEdits = !unsavedDrafts(in: git?.root ?? mainFolder).isEmpty
        Task { await hostSync.newWorktree(for: mainFolder, on: host, asksForName: asksForName, hasUnsavedEdits: hasUnsavedEdits) { chooseRunHost(host, worktree: $0) } }
    }

    /// Runs go to the synced copy once the worktree they used is gone.
    func leaveWorktrees(_ gone: [ManagedWorktreeStatus], on host: ExecutionHostProfile) {
        if gone.contains(where: { $0.id == branchChangesState.worktree }) { branchChangesState.worktree = nil }
        let place = runDestinationPreference
        guard place.host.hostID == host.id, let worktree = place.worktree, gone.contains(where: { $0.id == worktree.id }) else { return }
        chooseRunHost(host)
        hostSync.tellSwitched(from: worktree, on: host.name)
    }

    /// The places a run can name: This Mac, and each host's synced copy and worktrees.
    var runPlaces: [RunDestinationPreference] {
        let root = git?.root ?? mainFolder
        return [RunDestinationPreference()] + ExecutionHostsModel.shared.list.hosts.flatMap { profile in
            let host = TaskHost.remote(id: profile.id, name: profile.name)
            let worktrees = root.map { hostSync.worktrees(root: $0, host: profile.id) } ?? []
            return [RunDestinationPreference(host: host)] + worktrees.map {
                RunDestinationPreference(host: host, worktree: ChosenWorktree(id: $0.id, branch: $0.branch?.name ?? $0.label))
            }
        }
    }

    /// How to replace a workspace's host that was removed, for alerts.
    static let chooseRunHostHint = "Choose another place under Workspace › Run On."

    /// Why `host` can't take a task from this window, if it can't.
    func runHostProblem(_ host: TaskHost) -> String? {
        guard case .remote(let id, _) = host else { return nil }
        guard ExecutionHostsModel.shared.list.hosts.contains(where: { $0.id == id }) else {
            return "\(host.displayName) is no longer in Settings › Hosts."
        }
        return nil
    }

    /// Why nothing can start in `place`: its host is gone, or its worktree.
    func runProblem(_ place: RunDestinationPreference) -> String? {
        runHostProblem(place.host) ?? (git?.root ?? mainFolder).flatMap { hostSync.worktreeProblem(place, root: $0) }
    }

    /// "nuc · Synced copy": where runs in `place` work.
    func runPlace(_ place: RunDestinationPreference) -> String {
        if let worktree = place.worktree { return "\(place.host.displayName) · Worktree \(worktree.branch)" }
        return "\(place.host.displayName) · \(place.host == .thisMac ? mainFolder?.lastPathComponent ?? "This window" : "Synced copy")"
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

    /// `unsavedDrafts(in:)` without ignored files, which no transfer holds.
    func sendableDrafts(in root: URL) async -> [String: Data] {
        let drafts = unsavedDrafts(in: root)
        let sendable = Set(await GitSnapshot.sendableDrafts(Array(drafts.keys), root: root))
        return drafts.filter { sendable.contains($0.key) }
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
        guard case .remote(let hostID, _) = runDestinationPreference.host,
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

    /// A task or terminal command finished, so files where it ran may have changed.
    func noteHostWorkEnded(on host: UUID, in worktree: ChosenWorktree?) {
        if worktree == nil { hostSync.noteWorkEnded(on: host) } else { hostSync.noteWorktreeWorkEnded(root: git?.root ?? mainFolder, on: host) }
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
    @Published var includeDrafts = true
    @Published private(set) var draftPaths: [String] = []

    init(window: WorkspaceWindowModel, task: TaskDefinition) {
        self.window = window
        taskLabel = task.label
        place = window.runDestinationPreference
        guard let root = window.git?.root else { return }
        Task { [weak self] in
            // Ignored files' unsaved edits are never sent, so they aren't offered or counted.
            guard let drafts = await self?.window?.sendableDrafts(in: root) else { return }
            self?.draftPaths = drafts.keys.sorted()
        }
    }

    var tasks: [TaskDefinition] { window?.tasksCatalog.tasks ?? [] }

    var problem: String? {
        guard let window else { return "The window closed." }
        return window.runProblem(place)
    }

    func run() {
        guard let window, let task = tasks.first(where: { $0.label == taskLabel }) else { return }
        window.runOptions = nil
        window.runTask(task, on: place, includeDrafts: draftPaths.isEmpty ? nil : includeDrafts)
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
                     : options.place.worktree.map { "Uses the files of the branch \($0.branch) there, not your files here. Nothing is sent." }
                     ?? "Your files on \(options.place.host.displayName), updated before the task starts. Terminals and chats there share it, and build caches stay.")
                    .foregroundStyle(.secondary)
                if options.place.host != .thisMac, options.place.worktree == nil, !options.draftPaths.isEmpty {
                    Toggle("Include unsaved changes in \(options.draftPaths.count == 1 ? "1 file" : "\(options.draftPaths.count) files")",
                           isOn: $options.includeDrafts)
                        .toggleStyle(.switch)
                        .controlSize(.small)
                        .help(options.draftPaths.joined(separator: "\n"))
                }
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
                Menu("Run On") { MacRunLocationMenu(window: window, isHeaded: false) }
            }
        }
    }
}

/// `RunLocationMenu` for the window's workspace.
struct MacRunLocationMenu: View {
    @ObservedObject var window: WorkspaceWindowModel
    @ObservedObject private var destinations = RunDestinations.shared
    @ObservedObject private var hosts = ExecutionHostsModel.shared
    var isHeaded = true

    init(window: WorkspaceWindowModel, isHeaded: Bool = true) {
        self.window = window
        self.isHeaded = isHeaded
    }

    var body: some View {
        if let root = window.git?.root ?? window.mainFolder {
            let place = window.runDestinationPreference, host = place.host
            RunLocationMenu(hosts: hosts, sync: window.hostSync, root: root, chosen: hosts.list.hosts.first { $0.id == host.hostID },
                            worktree: place.worktree, worktreeProblem: GitTransfer.worktreeProblem(window.git?.status), problem: window.runHostProblem(host), isHeaded: isHeaded, actions: .init(
                choose: { window.chooseRunHost($0, worktree: $1) },
                newWorktree: { window.newHostWorktree(on: $0, asksForName: $1) },
                syncNow: { window.syncNow(on: $0, showingChanges: $1) },
                reviewFiles: { window.reviewFilesNotSent(to: $0) },
                bringCommits: { window.bringCommits(from: $0) },
                addHost: { window.isAddingRunHost = true },
                manageHosts: { window.showHostSettings() }))
        }
    }
}

/// `ChatLocationButton` for a chat in the window.
struct MacChatLocationButton: View {
    @ObservedObject var window: WorkspaceWindowModel
    @ObservedObject private var destinations = RunDestinations.shared
    @ObservedObject private var hosts = ExecutionHostsModel.shared
    let session: ChatSession
    let showsName: Bool

    init(window: WorkspaceWindowModel, session: ChatSession, showsName: Bool) {
        self.window = window
        self.session = session
        self.showsName = showsName
    }

    var body: some View {
        let chat = window.chatPlace(session)
        let place = RunDestinationPreference(host: chat.host, worktree: chat.worktree)
        ChatLocationButton(
            sync: window.hostSync, root: window.git?.root ?? window.mainFolder, place: place, runOn: window.runDestinationPreference,
            isStarted: session.place != nil, problem: window.runProblem(place), localChanges: window.git?.status.changes.count,
            showsName: showsName,
            runNewWorkHere: { window.chooseRunHost(hosts.list.hosts.first { $0.id == place.host.hostID }, worktree: place.worktree) },
            showChanges: window.git == nil ? nil : { window.showChanges(of: session) }
        ) { MacRunLocationMenu(window: window) }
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
            Text(window.runProblem(place) ?? "Runs on \(window.runPlace(place))")
            Button("Run Task with Options…") { window.showRunOptions() }
                .disabled(window.tasksCatalog.tasks.isEmpty)
        }
    }
}
