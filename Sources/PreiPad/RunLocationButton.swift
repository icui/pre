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
            RunLocationMenu(hosts: hosts, sync: sync, root: root, chosen: model.runHost, isHeaded: isHeaded, actions: .init(
                choose: { if let host = $0 { model.chooseRunHost(host.id) } },
                syncNow: { model.syncNow(on: $0, showingChanges: $1) },
                reviewFiles: { model.reviewFilesNotSent(to: $0) },
                addHost: { model.showHosts(adding: true) },
                manageHosts: { model.showHosts() }))
        }
    }
}

/// The toolbar button naming the host this project's tasks and terminals run on. A dot marks
/// files changed on any of its hosts. Its icon stays when the main area is narrow.
struct RunLocationButton: View {
    @EnvironmentObject private var model: IPadModel
    /// Observed for the names of its hosts.
    @EnvironmentObject private var hosts: HostsModel

    var body: some View {
        if let root = model.workspace?.root, let sync = model.hostSync {
            Content(sync: sync, root: root, name: model.runHost?.name, showsName: model.canvasFrame.width >= 700)
        }
    }

    private struct Content: View {
        @EnvironmentObject private var model: IPadModel
        @ObservedObject var sync: HostSync
        let root: URL
        let name: String?
        let showsName: Bool

        var body: some View {
            let hasChanges = !sync.hostsWithChanges(root: root).isEmpty
            Menu {
                IPadRunLocationMenu()
                // Touch and hold opens the same menu as a tap: iPadOS gives a menu button no other.
                Section {
                    Button("Hide from Toolbar", systemImage: "eye.slash") { model.setShowsRunLocationButton(false) }
                }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "server.rack")
                        .overlay(alignment: .topTrailing) {
                            if hasChanges { Circle().fill(.orange).frame(width: 8, height: 8).offset(x: 4, y: -4) }
                        }
                    if showsName {
                        Text(name ?? "Choose Host")
                            .font(.subheadline.weight(.medium))
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .frame(maxWidth: 140)
                    }
                }
            }
            .accessibilityLabel(name.map { "Run tasks and terminals on \($0)" } ?? "Choose Host")
            .accessibilityValue(hasChanges ? "Changed files to retrieve" : "")
            .accessibilityIdentifier("PreRunLocationButton")
        }
    }
}
#endif
