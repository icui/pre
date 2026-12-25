import AppKit
import EditorCore
import PreHostUI
import SwiftUI

/// Where each workspace's tasks and terminals run, chosen on this Mac. App-wide so every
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

    /// Run this workspace's tasks and terminals on `host` (nil: This Mac) from now on.
    func chooseRunHost(_ host: ExecutionHostProfile?) {
        runDestinationPreference.host = host.map { .remote(id: $0.id, name: $0.name) } ?? .thisMac
    }

    /// The hosts a run can name: This Mac and Settings › Hosts.
    var runHosts: [TaskHost] {
        [.thisMac] + ExecutionHostsModel.shared.list.hosts.map { .remote(id: $0.id, name: $0.name) }
    }

    /// How to replace a workspace's host that was removed, for alerts.
    static let chooseRunHostHint = "Choose another place under Workspace › Run Tasks and Terminals On."

    /// Why `host` can't take a task from this window, if it can't.
    func runHostProblem(_ host: TaskHost) -> String? {
        guard case .remote(let id, _) = host else { return nil }
        guard ExecutionHostsModel.shared.list.hosts.contains(where: { $0.id == id }) else {
            return "\(host.displayName) is no longer in Settings › Hosts."
        }
        return nil
    }

    /// "nuc · Synced copy": where runs on `host` work.
    func runPlace(on host: TaskHost) -> String {
        "\(host.displayName) · \(host == .thisMac ? mainFolder?.lastPathComponent ?? "This window" : "Synced copy")"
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

    func presentRunError(title: String, message: String) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: "OK")
        if let window { alert.beginSheetModal(for: window) } else { alert.runModal() }
    }
}

/// Run with Options: one run's task and host, without changing the workspace's choice.
@MainActor
final class RunOptionsController: ObservableObject, Identifiable {
    weak var window: WorkspaceWindowModel?
    @Published var taskLabel: String
    @Published var host: TaskHost
    @Published var includeDrafts = true
    @Published private(set) var draftPaths: [String] = []

    init(window: WorkspaceWindowModel, task: TaskDefinition) {
        self.window = window
        taskLabel = task.label
        host = window.runDestinationPreference.host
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
        return window.runHostProblem(host)
    }

    func run() {
        guard let window, let task = tasks.first(where: { $0.label == taskLabel }) else { return }
        window.runOptions = nil
        window.runTask(task, host: host, includeDrafts: draftPaths.isEmpty ? nil : includeDrafts)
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
                Picker("Run task on", selection: $options.host) {
                    ForEach(options.window?.runHosts ?? [.thisMac], id: \.self) { Text($0.displayName).tag($0) }
                }
            }
            .formStyle(.columns)
            details
            HStack {
                Text("This run only. Workspace › Run Tasks and Terminals On sets the default.")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(options.host.title("Run")) { options.run() }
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
                Label(options.window?.runPlace(on: options.host) ?? "", systemImage: "arrow.right.circle")
                    .accessibilityIdentifier("PreRunDestination")
                Text(options.host == .thisMac ? "Runs directly in the workspace folder and can change its files."
                     : "Your files on \(options.host.displayName), updated before the task starts. Terminals there share it, and build caches stay.")
                    .foregroundStyle(.secondary)
                if options.host != .thisMac, !options.draftPaths.isEmpty {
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

/// Run Tasks and Terminals On, in the Workspace menu and the Terminal entry's menu.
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
                Menu("Run Tasks and Terminals On") { MacRunLocationMenu(window: window, isHeaded: false) }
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
            let host = window.runDestinationPreference.host
            RunLocationMenu(hosts: hosts, sync: window.hostSync, root: root, chosen: hosts.list.hosts.first { $0.id == host.hostID },
                            problem: window.runHostProblem(host), isHeaded: isHeaded, actions: .init(
                choose: { window.chooseRunHost($0) },
                syncNow: { window.syncNow(on: $0, showingChanges: $1) },
                reviewFiles: { window.reviewFilesNotSent(to: $0) },
                addHost: { window.isAddingRunHost = true },
                manageHosts: { window.showHostSettings() }))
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
            let host = window.runDestinationPreference.host
            Text(window.runHostProblem(host) ?? "Runs on \(window.runPlace(on: host))")
            Button("Run Task with Options…") { window.showRunOptions() }
                .disabled(window.tasksCatalog.tasks.isEmpty)
        }
    }
}
