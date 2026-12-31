import EditorCore
import Foundation
import PreCore
import PreHostClient

/// Manage Host Worktrees while it's open: every worktree of one project on its hosts.
@MainActor
public final class HostWorktreeManagement: ObservableObject, Identifiable {
    /// One host's worktrees.
    public struct Section: Identifiable {
        public let host: ExecutionHostProfile
        public internal(set) var entries: [HostWorktreeEntry]?
        /// False until sizes were read.
        public internal(set) var isMeasured = false
        public internal(set) var problem: String?
        /// Where new worktrees go.
        public internal(set) var folder: String?
        public var id: UUID { host.id }
    }

    /// A worktree and its host.
    typealias Item = (host: ExecutionHostProfile, entry: HostWorktreeEntry)

    let context: HostBranchContext
    @Published public internal(set) var sections: [Section]
    @Published public internal(set) var isLoading = false

    init(_ context: HostBranchContext, hosts: [ExecutionHostProfile]) {
        self.context = context
        sections = hosts.map { Section(host: $0) }
    }

    private func items(where matches: (HostWorktreeEntry) -> Bool) -> [Item] {
        sections.flatMap { section in (section.entries ?? []).filter(matches).map { (section.host, $0) } }
    }

    /// For Clean Inactive Build Caches: those that have any.
    var inactive: [Item] { items { $0.isInactive && ($0.status.ignoredSize ?? 0) > 0 } }
    var unused: [Item] { items(where: \.isUnused) }
    var isMeasured: Bool { sections.allSatisfy { $0.isMeasured || $0.problem != nil } }

    nonisolated static func bytes(_ count: Int64) -> String { count.formatted(.byteCount(style: .file)) }
}

extension HostBranchSync {
    /// "3 worktrees", for the location menu.
    func worktreeCount(root: URL, host: UUID) -> String? {
        let count = worktrees(root: root, host: host).count
        guard count > 0 else { return nil }
        return count == 1 ? "1 worktree" : "\(count) worktrees"
    }

    /// "3 worktrees · 1.2 GB", as far as it's known.
    func worktreeSummary(root: URL, host: UUID) -> String? {
        guard let count = worktreeCount(root: root, host: host) else { return nil }
        return [count, sizes[Key(root: root, host: host)].map(HostWorktreeManagement.bytes)].compactMap { $0 }.joined(separator: " · ")
    }

    /// Open Manage Host Worktrees.
    public func manage(_ context: HostBranchContext) async {
        do { management = HostWorktreeManagement(context, hosts: try approvedHosts(root: context.root)) } catch {
            await tell("Couldn’t List Worktrees", error.localizedDescription)
        }
    }

    /// List every host's worktrees, then measure them. A host that can't be reached doesn't hold up the others.
    func load(_ management: HostWorktreeManagement) async {
        guard !management.isLoading else { return }
        management.isLoading = true
        defer { management.isLoading = false }
        await withTaskGroup(of: Void.self) { group in
            for host in management.sections.map(\.host) { group.addTask { await self.load(host, management) } }
        }
    }

    private func load(_ host: ExecutionHostProfile, _ management: HostWorktreeManagement) async {
        let root = management.context.root
        func show(_ change: (inout HostWorktreeManagement.Section) -> Void) {
            if let index = management.sections.firstIndex(where: { $0.id == host.id }) { change(&management.sections[index]) }
        }
        do {
            try await connected(root, host) { connection in
                let project = try project(root, host), folder = try await connection.worktreePlaces().projects.first { $0.id == project }?.folder
                show { $0.folder = folder }
                for measuring in [false, true] {
                    let entries = try await entries(try await list(root, host, over: connection, measuringSize: measuring), management.context)
                    // Sizes read before stay until there are new ones.
                    show { section in if measuring || !section.isMeasured { (section.entries, section.isMeasured, section.problem) = (entries, measuring, nil) } }
                }
            }
        } catch { show { $0.problem = error.localizedDescription } }
    }

    private func entries(_ list: [BranchWorktreeStatus], _ context: HostBranchContext) async throws -> [HostWorktreeEntry] {
        let root = context.root, active = try await context.branch()
        var bases = Set([active].compactMap { $0 })
        for name in [context.defaultBranch, "main", "master"].compactMap({ $0 }) where try await git.transfers.tip(name, root) != nil {
            bases.insert(name)
            break
        }
        var entries: [HostWorktreeEntry] = []
        for status in list {
            let holders = if let head = status.head { try await git.transfers.holders(head, root) } else { [String]() }
            entries.append(HostWorktreeEntry(status, active: active, isOnThisDevice: try await git.transfers.tip(status.branch, root) != nil, holders: holders, bases: bases))
        }
        return entries
    }

    /// Put this project's new worktrees on `host` in `folder`. Those there stay where they are.
    func changeFolder(_ folder: String, _ management: HostWorktreeManagement, on host: ExecutionHostProfile) async {
        await act("Couldn’t Change the Project Folder", on: host) { [self] in
            try await connected(management.context.root, host, "Changing the project folder…") { try await $0.setProjectFolder(folder) }
        }
        await load(management)
    }

    // MARK: All at once

    func cleanInactive(_ management: HostWorktreeManagement) async {
        let items = management.inactive, size = items.reduce(0) { $0 + ($1.entry.status.ignoredSize ?? 0) }
        guard !items.isEmpty else { return }
        await all(items, management, title: "Clean Inactive Build Caches?",
                  message: "This frees \(HostWorktreeManagement.bytes(size)). Every file Git ignores in these worktrees is deleted, such as build output, dependencies and .env files. Changes and commits stay. Another device may be using these branches.",
                  button: "Clean Ignored Files", failure: "Some Worktrees Weren’t Cleaned") { [self] host, branch in
            try await connected(management.context.root, host, "Cleaning “\(branch)”…") { try await $0.cleanBranchWorktree(branch) }
        }
    }

    func deleteUnused(_ management: HostWorktreeManagement) async {
        let items = management.unused, size = items.reduce(0) { $0 + ($1.entry.status.size ?? 0) }
        guard !items.isEmpty else { return }
        await all(items, management, title: "Delete Clean Unused Worktrees?",
                  message: "This frees \(HostWorktreeManagement.bytes(size)). Their folders and branches are deleted from the host, with ignored files such as build output and .env files. All their commits are on this device. Another device may still use these branches.",
                  button: "Delete Worktrees", failure: "Some Worktrees Weren’t Deleted") { [self] host, branch in
            // The host checks again, and refuses one that's in use or has any work by now.
            try await deleteNow(branch, management.context.root, host, discardingWork: false)
        }
    }

    private func all(_ items: [HostWorktreeManagement.Item], _ management: HostWorktreeManagement, title: String, message: String, button: String, failure: String,
                     _ body: @escaping (ExecutionHostProfile, String) async throws -> Void) async {
        guard let first = items.first else { return }
        await act(failure, on: first.host) { [self] in
            defer { for item in items { activity[item.host.id] = nil } }
            let several = management.sections.count > 1
            guard await ask(title, Self.names(items.map { $0.entry.status.branch + (several ? " on " + $0.host.name : "") }) + "\n\n" + message, button: button, isDestructive: true) == .accepted else { return }
            var failures: [String] = []
            for item in items {
                do { try await body(item.host, item.entry.status.branch) } catch { failures.append("“\(item.entry.status.branch)”: \(error.localizedDescription)") }
            }
            guard failures.isEmpty else { throw refused(failures.joined(separator: "\n\n")) }
        }
        await load(management)
    }
}
