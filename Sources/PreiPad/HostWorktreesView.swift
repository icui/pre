#if os(iOS)
import EditorCore
import PreCore
import PreHostClient
import PreHostUI
import SwiftUI
#if canImport(PreGit)
import PreGit
#endif

/// Workspace › Host Worktrees… on iPad: the copies this project has on each execution host.
@MainActor
final class IPadHostWorktrees: ObservableObject, Identifiable {
    let models: [(id: UUID, model: ManagedWorktreesModel)]

    init(folder: URL, hosts: HostsModel) {
        models = hosts.list.hosts.map { host in
            (host.id, ManagedWorktreesModel(source: HostWorktreeSource(host: host, backend: hosts.backend) {
                #if canImport(PreGit)
                // The identity Send to Host used for this repository.
                return try HostProjectIDs.identity(for: EmbeddedGitTransfer.repositoryRoot(folder))
                #else
                throw GitSnapshot.Failure.refused("Embedded Git isn’t available in this build.")
                #endif
            }))
        }
        // The host this iPad runs on is the likely question; the others wait for Show.
        if let selected = hosts.selected?.id { models.first { $0.id == selected }?.model.reload() }
    }
}

struct IPadHostWorktreesSheet: View {
    let worktrees: IPadHostWorktrees
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                if worktrees.models.isEmpty {
                    Text("Add and verify a host in Hosts first.").foregroundStyle(.secondary)
                }
                ForEach(worktrees.models, id: \.id) { entry in
                    Section { ManagedWorktreesList(model: entry.model) }
                }
            }
            .navigationTitle("Host Worktrees")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .accessibilityIdentifier("PreHostWorktreesSheet")
    }
}
#endif
