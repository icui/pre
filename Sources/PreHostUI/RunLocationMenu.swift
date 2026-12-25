import EditorCore
import PreHostClient
import SwiftUI

/// Where a workspace's tasks and terminals run: its hosts, changed files to retrieve, the chosen
/// host's synced copy, and adding or managing hosts. In the location button and the Workspace menu.
public struct RunLocationMenu: View {
    public struct Actions {
        let choose: (ExecutionHostProfile) -> Void
        let syncNow: (ExecutionHostProfile, _ showingChanges: Bool) -> Void
        let reviewFiles: (ExecutionHostProfile) -> Void
        let addHost: () -> Void
        let manageHosts: () -> Void

        public init(choose: @escaping (ExecutionHostProfile) -> Void, syncNow: @escaping (ExecutionHostProfile, Bool) -> Void,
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
    let isHeaded: Bool
    let actions: Actions

    /// `isHeaded` is false inside a submenu whose title already says what is chosen.
    public init(hosts: HostsModel, sync: HostSync, root: URL, chosen: ExecutionHostProfile?, isHeaded: Bool = true, actions: Actions) {
        self.hosts = hosts
        self.sync = sync
        self.root = root
        self.chosen = chosen
        self.isHeaded = isHeaded
        self.actions = actions
    }

    public var body: some View {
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
        ForEach(hosts.list.hosts) { host in
            Toggle(isOn: Binding(get: { chosen?.id == host.id }, set: { _ in actions.choose(host) })) {
                Text(host.name)
                Text("In a synced copy")
            }
        }
        if hosts.localTarget == nil, chosen == nil {
            Text("Tasks and terminals need a host. Your files stay on this iPad.")
        }
    }
}
