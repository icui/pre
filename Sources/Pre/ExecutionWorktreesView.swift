import AppKit
import Combine
import EditorCore
import PreHostUI
import SwiftUI

/// This Mac's managed worktrees for one window's repository.
@MainActor
private final class LocalWorktreeSource: ManagedWorktreeSource {
    private weak var window: WorkspaceWindowModel?

    init(window: WorkspaceWindowModel) { self.window = window }

    var place: String { "This Mac" }
    var isRemote: Bool { false }

    private func manager() throws -> ManagedWorktrees {
        guard let manager = window?.worktreeManager else { throw GitSnapshot.Failure.refused("This folder isn’t a Git repository.") }
        return manager
    }

    func changes(_ id: String, run: ProcessRunID?) async throws -> WorktreeChanges {
        try await manager().changes(id, run: run)
    }

    func list() async throws -> [ManagedWorktreeStatus] {
        try await manager().statuses().map { status in
            var status = status
            if !WorkspaceRegistry.shared.worktreeUsers(of: URL(filePath: status.path, directoryHint: .isDirectory)).isEmpty { status.inUse = true }
            return status
        }
    }

    func keep(_ id: String, _ keep: Bool) async throws {
        try manager().update(id) { record in
            record.kept = keep
            if !keep { record.openedOutside = false }
        }
    }

    func remove(_ id: String, discardingChanges: Bool) async throws {
        let manager = try manager()
        try checkUnused(id, manager)
        try await manager.remove(id, discardingChanges: discardingChanges)
    }

    func promote(_ id: String, branch: String, base: CommitID?) async throws -> String {
        let manager = try manager()
        try checkUnused(id, manager)
        return try await manager.promote(id, branch: branch, base: base)
    }

    /// Windows and terminals on it aren't leases, but would lose their folder all the same.
    private func checkUnused(_ id: String, _ manager: ManagedWorktrees) throws {
        guard let record = manager.record(id) else { throw ManagedWorktreeError.unknown(id) }
        let users = WorkspaceRegistry.shared.worktreeUsers(of: record.folder)
        guard users.isEmpty else {
            throw GitSnapshot.Failure.refused("Worktree \(id) is in use. Stop or close \(users.joined(separator: ", ")) first.")
        }
    }
}

/// Whether the section is open, and its lists: this Mac's, and one per host.
@MainActor
final class ExecutionWorktreesState: ObservableObject {
    @Published var isExpanded = false
    private(set) var local: ManagedWorktreesModel?
    private var hosts: [UUID: (profile: ExecutionHostProfile, model: ManagedWorktreesModel)] = [:]

    func localModel(for window: WorkspaceWindowModel) -> ManagedWorktreesModel {
        if let local { return local }
        let model = ManagedWorktreesModel(source: LocalWorktreeSource(window: window)) { [weak window] in
            window?.refreshRelatedRepoWindows(mainWorktreePath: window?.git?.mainWorktree?.path)
        }
        local = model
        return model
    }

    /// Sent copies belong to the repository folder they were sent from.
    func hostModel(_ host: ExecutionHostProfile, for window: WorkspaceWindowModel) -> ManagedWorktreesModel {
        if let known = hosts[host.id], known.profile == host { return known.model }
        let source = HostWorktreeSource(host: host, backend: ExecutionHostsModel.shared.backend) { [weak window] in
            guard let root = window?.git?.root else { throw GitSnapshot.Failure.refused("This folder isn’t a Git repository.") }
            return try HostProjectIDs.identity(for: root)
        }
        let model = ManagedWorktreesModel(source: source)
        hosts[host.id] = (host, model)
        return model
    }
}

/// Copies Pre made to run things in, apart from the person's own worktrees and collapsed at first.
struct ExecutionWorktreesSection: View {
    @ObservedObject var state: ExecutionWorktreesState
    let window: WorkspaceWindowModel
    let repo: GitWorkspace
    let openWindow: OpenWindowAction
    @ObservedObject private var hosts = ExecutionHostsModel.shared
    @ObservedObject private var leases = RunWorktreeLeases.shared
    @ObservedObject private var destinations = RunDestinations.shared

    init(state: ExecutionWorktreesState, window: WorkspaceWindowModel, repo: GitWorkspace, openWindow: OpenWindowAction) {
        self.state = state
        self.window = window
        self.repo = repo
        self.openWindow = openWindow
    }

    private func drafts() -> [String: Data] {
        WorkspaceRegistry.shared.windows.reduce(into: [:]) { drafts, window in
            drafts.merge(window.unsavedDrafts(in: repo.root)) { first, _ in first }
        }
    }

    /// Git lists them and Pre locked them, but no readable record says whose they are.
    private var unaccounted: [GitWorktree] {
        repo.worktrees.filter { worktree in
            repo.managedWorktreePaths.contains(worktree.path) && !worktree.matches(folder: repo.root)
                && ManagedWorktrees.record(at: worktree.path)?.project != window.worktreeManager?.project
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Button {
                    state.isExpanded.toggle()
                    if state.isExpanded { reloadLocal() }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: state.isExpanded ? "chevron.down" : "chevron.right").font(.caption2.weight(.semibold)).frame(width: 12)
                        Text("Execution Worktrees").font(.callout.weight(.medium))
                        if !repo.managedWorktreePaths.isEmpty {
                            Text("\(repo.managedWorktreePaths.count)").font(.caption.monospacedDigit())
                        }
                        Spacer(minLength: 0)
                    }
                    .foregroundStyle(.paneSecondary)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Copies Pre made to run tasks in, here and on your hosts")
                .accessibilityIdentifier("PreExecutionWorktreesToggle")
                .accessibilityValue(state.isExpanded ? "Expanded" : "Collapsed")
                if state.isExpanded { locationMenu }
            }
            if state.isExpanded {
                ManagedWorktreesList(model: state.localModel(for: window), root: repo.root, drafts: drafts) { localActions($0) }
                ForEach(unaccounted) { worktree in
                    WorktreeRow(worktree: worktree, repo: repo, model: window, isCurrent: false,
                                isOpenWindow: WorkspaceRegistry.shared.isOpenResolvedPath(worktree.path),
                                isRemoving: false, changeCount: 0, openWindow: openWindow)
                        .help("Pre has no record of this copy for this project, so it never cleans it up.")
                }
                ForEach(hosts.list.hosts) { host in
                    Divider()
                    ManagedWorktreesList(model: state.hostModel(host, for: window), root: repo.root, drafts: drafts,
                                         onApply: { worktree, files in
                                             guard worktree.isSyncedFolder else { return }
                                             Task { await window.hostSync.noteRetrieved(files, for: repo.root, from: host) }
                                         }) { worktree in
                        if worktree.problem == nil {
                            Button("Open Terminal Here…") { window.showTerminalOptions(hostID: host.id, joining: worktree.id) }
                        }
                    }
                }
            }
        }
        .padding(.horizontal, 10)
        // Changes while the pane was hidden don't reach `onChange`.
        .onAppear { if state.isExpanded { reloadLocal() } }
        .onChange(of: repo.managedWorktreePaths) { if state.isExpanded { reloadLocal() } }
        .onChange(of: leases.users) { if state.isExpanded { reloadLocal() } }
    }

    private func reloadLocal() { state.localModel(for: window).reload() }

    @ViewBuilder private func localActions(_ worktree: ManagedWorktreeStatus) -> some View {
        let folder = URL(filePath: worktree.path, directoryHint: .isDirectory)
        Button("Open in New Window") { WorkspaceRegistry.shared.open(folder, from: window, openWindow: openWindow) }
        Button("Reveal in Finder") {
            if let record = window.worktreeManager?.record(worktree.id) { window.revealRunWorktree(record) }
            reloadLocal()
        }
        Button("Open Terminal Here") {
            if let record = window.worktreeManager?.record(worktree.id) { window.newTerminal(inWorktree: record) }
            reloadLocal()
        }
    }

    /// Where new copies go. Existing ones stay where they are.
    private var locationMenu: some View {
        Menu {
            Button("Choose Folder for New Worktrees…") { chooseParent() }
            Button("Put New Worktrees Next to the Project") { setParent(nil) }
        } label: {
            Image(systemName: "folder.badge.gearshape")
        }
        .menuStyle(.button)
        .buttonStyle(.borderless)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("New worktrees go in " + TerminalSession.abbreviate(URL(filePath: window.worktreeManager?.containers.first ?? "", directoryHint: .isDirectory)))
        .accessibilityLabel("Location for New Worktrees")
    }

    private func setParent(_ parent: URL?) {
        guard let main = window.mainCheckoutFolder else { return }
        RunDestinations.shared.setWorktreeParent(parent, for: main)
        reloadLocal()
    }

    private func chooseParent() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Choose"
        panel.message = "Pre makes its own “\(window.mainCheckoutFolder?.lastPathComponent ?? "project")-worktrees” folder inside the one you choose."
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        // Inside the repository, copies would show up as its own untracked files.
        let root = FileNode.canonical(repo.root).path, chosen = FileNode.canonical(folder).path
        guard chosen != root, !chosen.hasPrefix(root + "/") else {
            window.presentRunError(title: "Choose a Folder Outside the Project", message: "Copies inside the repository would show up as its own files.")
            return
        }
        setParent(folder)
    }
}
