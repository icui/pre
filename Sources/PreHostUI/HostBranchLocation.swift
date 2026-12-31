import EditorCore
import PreCore
import PreHostClient
import PreWorkspaceUI
import SwiftUI

/// The title bar button naming where this window's tasks, terminals and new chats run: This Mac or a host. The branch is always the
/// one checked out here.
public struct HostBranchLocationButton<Choices: View>: View {
    @ObservedObject var sync: HostBranchSync
    /// nil on this device.
    let host: ExecutionHostProfile?
    /// What this device is called, or nil when it can't run work itself.
    let local: String?
    let problem: String?
    let showsName: Bool
    let choices: Choices
    /// Set once something has taken a second, so quick checks don't flicker.
    @State private var showsActivity = false

    public init(sync: HostBranchSync, host: ExecutionHostProfile?, problem: String? = nil, showsName: Bool, @ViewBuilder choices: () -> Choices) {
        self.sync = sync
        self.host = host
        local = sync.hosts.localTarget
        self.problem = problem
        self.showsName = showsName
        self.choices = choices()
    }

    private var name: String? { host?.name ?? local }

    public var body: some View {
        let activity = showsActivity ? host.flatMap { sync.activity[$0.id] } : nil
        Menu { choices } label: {
            HStack(spacing: 4) {
                Image(systemName: problem != nil ? "exclamationmark.triangle" : host == nil && local != nil ? "desktopcomputer" : "server.rack")
                    .font(.titlebarSymbol(11, weight: .medium))
                    .overlay(alignment: .topTrailing) {
                        if activity != nil, problem == nil {
                            Image(systemName: "arrow.up.circle.fill")
                                .font(.system(size: 8, weight: .bold))
                                .symbolRenderingMode(.palette)
                                .foregroundStyle(.white, Color.accentColor)
                                .offset(x: 5, y: -4)
                        }
                    }
                if showsName {
                    Text(name ?? "Choose Host").font(.titlebarText()).lineLimit(1).truncationMode(.middle).frame(maxWidth: 120, alignment: .leading)
                }
            }
            .foregroundStyle(tint)
        }
        .titlebarMenu(hasText: true)
        .help((problem ?? name.map { "Tasks, terminals and new chats run on \($0)." } ?? "Choose where tasks, terminals and new chats run.") + (activity.map { " " + $0 } ?? ""))
        .accessibilityLabel(name.map { "Run On \($0)" } ?? "Run On, Choose Host")
        .accessibilityValue(activity ?? "")
        .accessibilityIdentifier("PreHostBranchLocationButton")
        .task(id: sync.activity.isEmpty) {
            showsActivity = false
            guard !sync.activity.isEmpty, (try? await Task.sleep(for: .seconds(1))) != nil else { return }
            showsActivity = true
        }
    }

    private var tint: AnyShapeStyle {
        if problem != nil { return AnyShapeStyle(.orange) }
        #if os(macOS)
        // A host stands out from This Mac. `.primary` keeps the button style's own color.
        return host == nil ? AnyShapeStyle(.primary) : AnyShapeStyle(Color.accentColor)
        #else
        return AnyShapeStyle(.primary)
        #endif
    }
}

/// Where work runs, and what can be done with the branch's worktree on the chosen host. In the location button and the Workspace menu.
public struct HostBranchLocationMenu: View {
    @ObservedObject var hosts: HostsModel
    @ObservedObject var sync: HostBranchSync
    let context: HostBranchContext
    let host: ExecutionHostProfile?
    /// The branch checked out here.
    let branch: String?
    let problem: String?
    let choose: (ExecutionHostProfile?) -> Void
    let addHost: () -> Void
    let manageHosts: () -> Void

    /// `host` is nil on this device, or with a `problem` saying why the host chosen before can't be used.
    public init(sync: HostBranchSync, context: HostBranchContext, host: ExecutionHostProfile?, branch: String?, problem: String? = nil,
                choose: @escaping (ExecutionHostProfile?) -> Void, addHost: @escaping () -> Void, manageHosts: @escaping () -> Void) {
        hosts = sync.hosts
        self.sync = sync
        self.context = context
        self.host = host
        self.branch = branch
        self.problem = problem
        self.choose = choose
        self.addHost = addHost
        self.manageHosts = manageHosts
    }

    public var body: some View {
        // The Mac leaves menu icons out unless asked.
        content.labelStyle(.titleAndIcon)
    }

    @ViewBuilder private var content: some View {
        Section("Run On") {
            if let problem { Text(problem) }
            if let local = hosts.localTarget {
                Toggle(isOn: Binding(get: { host == nil && problem == nil }, set: { _ in choose(nil) })) { Text(local) }
            }
            ForEach(hosts.list.hosts) { each in
                Toggle(isOn: Binding(get: { host?.id == each.id }, set: { _ in choose(each) })) {
                    Text(each.name)
                    #if os(iOS)
                    // iPadOS indents only titles with an icon.
                    Image(systemName: "server.rack")
                    #endif
                }
            }
            if hosts.localTarget == nil, host == nil { Text("Tasks, terminals and chats need a host. Your files stay on this iPad.") }
        }
        if let host, let branch {
            Section("“\(branch)” on \(host.name)") {
                if let status = sync.status(of: branch, root: context.root, host: host.id) {
                    HostBranchActions(sync: sync, context: context, host: host, status: status, groupsDestructive: true)
                } else { Text("Its worktree is made at the first run.") }
            }
        }
        // It lists every host's worktrees, so it doesn't need one chosen.
        if host != nil || (try? sync.approvedHosts(root: context.root))?.isEmpty == false {
            Section {
                Button { Task { await sync.manage(context) } } label: {
                    Text("Manage Host Worktrees…")
                    if let host, let count = sync.worktreeCount(root: context.root, host: host.id) { Text(count) }
                    Image(systemName: "square.stack.3d.up")
                }
            }
        }
        Section {
            if hosts.list.hosts.isEmpty {
                Button("Add Host…", systemImage: "plus", action: addHost)
            } else {
                Button("Manage Hosts…", systemImage: "server.rack", action: manageHosts)
            }
        }
    }
}

/// What can be done with a branch's worktree, in the location menu and its section in Changes.
struct HostBranchActions: View {
    @ObservedObject var sync: HostBranchSync
    let context: HostBranchContext
    let host: ExecutionHostProfile
    let status: BranchWorktreeStatus
    /// Puts those that delete something in a submenu.
    var groupsDestructive = false

    var body: some View {
        let relation = sync.standing(of: status.branch, root: context.root, host: host.id)?.relation
        Group {
            if status.problem == nil, relation == .remoteAhead {
                Button("Bring Commits Here", systemImage: "arrow.down.circle") { Task { await sync.pull(status.branch, context, on: host) } }
            }
            if groupsDestructive {
                Menu("Reset or Clean Up", systemImage: "ellipsis.circle") { destructive }
            } else { destructive }
        }
        .disabled(sync.activity[host.id] != nil || sync.isCommitting(status.branch, on: host.id) || status.isCommitting)
    }

    @ViewBuilder private var destructive: some View {
        if status.problem == nil {
            Button("Reset Host to Local…", systemImage: "arrow.uturn.backward", role: .destructive) { Task { await sync.resolve(.resetHost, status.branch, context, on: host) } }
            Button("Clean Ignored Files…", systemImage: "paintbrush", role: .destructive) { Task { await sync.clean(status.branch, context, on: host) } }
        }
        Button("Delete Worktree…", systemImage: "trash", role: .destructive) { Task { await sync.delete(status.branch, context, on: host) } }
    }
}

/// In a chat's header: the host it runs on, with its branch when another one is checked out here. Then a click switches to it.
public struct HostBranchChatBadge: View {
    let host: String
    let branch: String
    let current: String?
    let showsName: Bool
    let switchBranch: (String) -> Void

    public init(host: String, branch: String, current: String?, showsName: Bool = true, switchBranch: @escaping (String) -> Void) {
        self.host = host
        self.branch = branch
        self.current = current
        self.showsName = showsName
        self.switchBranch = switchBranch
    }

    public var body: some View {
        Group {
            if branch == current {
                label(host).foregroundStyle(PaneColors.secondary)
                    .padding(.horizontal, 6)
                    .help("This chat runs on \(host).")
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Runs on \(host)")
            } else {
                Button { switchBranch(branch) } label: { label("\(host) · \(branch)").foregroundStyle(Color.accentColor) }
                    .buttonStyle(FlatToolbarButtonStyle(flexibleWidth: true))
                    .help("This chat runs on “\(branch)” on \(host). Click to switch to that branch here.")
                    .accessibilityLabel("Switch to \(branch), where this chat runs on \(host)")
            }
        }
        .font(PopupMetrics.headerControlFont)
        .fixedSize()
        .accessibilityIdentifier("PreHostBranchChatBadge")
    }

    private func label(_ text: String) -> some View {
        HStack(spacing: 4) {
            Image(systemName: "server.rack")
            if showsName { Text(text).lineLimit(1).truncationMode(.middle).frame(maxWidth: 220) }
        }
    }
}
