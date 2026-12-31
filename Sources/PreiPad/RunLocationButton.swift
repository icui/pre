#if os(iOS)
import EditorCore
import PreHostUI
import SwiftUI

/// `HostBranchLocationMenu` for the open project.
struct IPadRunLocationMenu: View {
    @EnvironmentObject private var model: IPadModel
    @EnvironmentObject private var hosts: HostsModel

    var body: some View {
        if let root = model.git?.root ?? model.workspace?.root, let sync = model.hostBranches, let context = model.hostBranchContext(root) {
            HostBranchLocationMenu(sync: sync, context: context, host: model.runHost, branch: model.git?.checkedOutBranch,
                                   choose: { if let host = $0 { model.chooseRunHost(host.id) } },
                                   showChanges: { model.showWorkingChanges() },
                                   addHost: { model.addRunHost() },
                                   manageHosts: { model.showHosts() })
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
        if model.workspace != nil, let sync = model.hostBranches {
            HostBranchLocationButton(sync: sync, host: model.runHost, showsName: showsName) { IPadRunLocationMenu() }
        }
    }
}

/// `HostBranchChatBadge` for a chat in the open project. Hidden until a host is chosen.
struct IPadChatHostBadge: View {
    @EnvironmentObject private var model: IPadModel
    @EnvironmentObject private var hosts: HostsModel
    let session: ChatSession
    let showsName: Bool

    var body: some View {
        if let host = model.chatHost(session)?.name ?? session.place?.host.displayName, let branch = model.chatBranch(session) {
            HostBranchChatBadge(host: host, branch: branch, current: model.git?.checkedOutBranch, showsName: showsName) { model.switchBranch($0) }
        }
    }
}
#endif
