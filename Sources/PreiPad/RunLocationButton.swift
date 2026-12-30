#if os(iOS)
import EditorCore
import PreHostUI
import SwiftUI

/// `RunLocationMenu` for the open project.
struct IPadRunLocationMenu: View {
    @EnvironmentObject private var model: IPadModel
    @EnvironmentObject private var hosts: HostsModel
    var isHeaded = true

    var body: some View {
        if let root = model.workspace?.root, let sync = model.hostSync {
            RunLocationMenu(hosts: hosts, sync: sync, root: root, chosen: model.runHost, worktree: model.runWorktree,
                            worktreeProblem: GitTransfer.worktreeProblem(model.git?.status), isHeaded: isHeaded, actions: .init(
                choose: { if let host = $0 { model.chooseRunHost(host.id, worktree: $1) } },
                newWorktree: { model.newHostWorktree(on: $0, asksForName: $1) },
                syncNow: { model.syncNow(on: $0, showingChanges: $1) },
                reviewFiles: { model.reviewFilesNotSent(to: $0) },
                bringCommits: { model.bringCommits(from: $0) },
                addHost: { model.addRunHost() },
                manageHosts: { model.showHosts() }))
        }
    }
}

/// The toolbar button naming the host this project's work runs on.
struct RunLocationButton: View {
    @EnvironmentObject private var model: IPadModel
    /// Observed for the names of its hosts.
    @EnvironmentObject private var hosts: HostsModel
    let showsName: Bool

    var body: some View {
        if let root = model.workspace?.root, let sync = model.hostSync {
            RunLocationControl(sync: sync, root: root, name: model.runPlace?.title, isWorktree: model.runWorktree != nil, showsName: showsName) { IPadRunLocationMenu() }
        }
    }
}

/// `ChatLocationButton` for a chat in the open project. Hidden until a host is chosen.
struct IPadChatLocationButton: View {
    @EnvironmentObject private var model: IPadModel
    @EnvironmentObject private var hosts: HostsModel
    let session: ChatSession
    let showsName: Bool

    var body: some View {
        if let sync = model.hostSync, let place = session.place.map({ RunDestinationPreference(host: $0.host, worktree: $0.worktree) }) ?? model.runPlace {
            let host = hosts.list.hosts.first { $0.id == place.host.hostID }
            ChatLocationButton(
                sync: sync, root: model.git?.root ?? model.workspace?.root, place: place, runOn: model.runPlace,
                isStarted: session.place != nil,
                problem: host == nil ? "\(place.host.displayName) is no longer in Settings › Hosts." : model.runProblem(place),
                localChanges: nil, showsName: showsName,
                runNewWorkHere: { if let host { model.chooseRunHost(host.id, worktree: place.worktree) } },
                showChanges: model.git == nil ? nil : { model.showChanges(of: session) }
            ) { IPadRunLocationMenu() }
        }
    }
}
#endif
