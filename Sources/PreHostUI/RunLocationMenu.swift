import EditorCore
import PreHostClient
import SwiftUI

/// Where a workspace's tasks and terminals run: this Mac (on the Mac), its hosts, changed files to retrieve, the chosen
/// host's synced copy, and adding or managing hosts. In the location button and the Workspace menu.
public struct RunLocationMenu: View {
    public struct Actions {
        /// nil is this device (`HostsModel.localTarget`).
        let choose: (ExecutionHostProfile?) -> Void
        let syncNow: (ExecutionHostProfile, _ showingChanges: Bool) -> Void
        let reviewFiles: (ExecutionHostProfile) -> Void
        let addHost: () -> Void
        let manageHosts: () -> Void

        public init(choose: @escaping (ExecutionHostProfile?) -> Void, syncNow: @escaping (ExecutionHostProfile, Bool) -> Void,
                    reviewFiles: @escaping (ExecutionHostProfile) -> Void, addHost: @escaping () -> Void, manageHosts: @escaping () -> Void) {
            self.choose = choose
            self.syncNow = syncNow
            self.reviewFiles = reviewFiles
            self.addHost = addHost
            self.manageHosts = manageHosts
        }
    }

    @ObservedObject var hosts: HostsModel
    @ObservedObject var sync: HostSync
    let root: URL
    let chosen: ExecutionHostProfile?
    let problem: String?
    let isHeaded: Bool
    let actions: Actions

    /// `chosen` is nil on this device, or with a `problem` saying why the host chosen before can't be used.
    /// `isHeaded` is false inside a submenu whose title already says what is chosen.
    public init(hosts: HostsModel, sync: HostSync, root: URL, chosen: ExecutionHostProfile?, problem: String? = nil, isHeaded: Bool = true, actions: Actions) {
        self.hosts = hosts
        self.sync = sync
        self.root = root
        self.chosen = chosen
        self.problem = problem
        self.isHeaded = isHeaded
        self.actions = actions
    }

    public var body: some View {
        // The Mac leaves menu icons out unless asked.
        content.labelStyle(.titleAndIcon)
    }

    @ViewBuilder private var content: some View {
        if isHeaded {
            Section("Run tasks and terminals on") { locations }
        } else {
            Section { locations }
        }
        let changed = sync.hostsWithChanges(root: root)
        if !changed.isEmpty {
            Section {
                ForEach(changed) { host in
                    Button(HostSyncMenu.retrieveTitle(sync.record(root: root, host: host.id), from: host.name), systemImage: "arrow.down.doc") {
                        Task { await sync.retrieve(root, from: host) { actions.syncNow(host, true) } }
                    }
                    .disabled(sync.activity[host.id] != nil)
                }
            }
        }
        if let chosen {
            Section {
                Menu("Synced Copy on \(chosen.name)", systemImage: "arrow.triangle.2.circlepath") {
                    HostSyncMenu(sync: sync, root: root, host: chosen, omitsKnownChanges: true,
                                 syncNow: { actions.syncNow(chosen, false) }, showChanges: { actions.syncNow(chosen, true) },
                                 reviewFiles: { actions.reviewFiles(chosen) })
                }
                #if os(iOS)
                let record = sync.record(root: root, host: chosen.id)
                if record.approved {
                    Toggle("Pause Syncing", systemImage: "pause.circle",
                           isOn: Binding(get: { record.pausesSaves == true }, set: { sync.setPaused($0, for: root, on: chosen) }))
                }
                #endif
            }
        }
        Section {
            Button("Add Host…", systemImage: "plus", action: actions.addHost)
            Button("Manage Hosts…", systemImage: "server.rack", action: actions.manageHosts)
        }
    }

    @ViewBuilder private var locations: some View {
        if let problem { Text(problem) }
        if let local = hosts.localTarget {
            Toggle(isOn: Binding(get: { chosen == nil && problem == nil }, set: { _ in actions.choose(nil) })) {
                Text(local)
                Text("In your folder")
            }
        }
        ForEach(hosts.list.hosts) { host in
            Toggle(isOn: Binding(get: { chosen?.id == host.id }, set: { _ in actions.choose(host) })) {
                Text(host.name)
                Text("In a synced copy")
                #if os(iOS)
                // iPadOS indents only titles with an icon, so without one hosts sit left of the other items.
                Image(systemName: "server.rack")
                #endif
            }
        }
        if hosts.localTarget == nil, chosen == nil {
            Text("Tasks and terminals need a host. Your files stay on this iPad.")
        }
    }
}
