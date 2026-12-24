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
    let root: URL
    let models: [(id: UUID, model: ManagedWorktreesModel)]

    init(folder: URL, hosts: HostsModel) {
        #if canImport(PreGit)
        root = (try? EmbeddedGitTransfer.repositoryRoot(folder)) ?? folder
        #else
        root = folder
        #endif
        models = hosts.list.hosts.map { host in
            (host.id, ManagedWorktreesModel(source: HostWorktreeSource(host: host, backend: hosts.backend) {
                #if canImport(PreGit)
                // The identity this repository is sent under.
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
    @EnvironmentObject private var model: IPadModel
    let worktrees: IPadHostWorktrees
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                if worktrees.models.isEmpty {
                    Text("Add and verify a host in Hosts first.").foregroundStyle(.secondary)
                }
                ForEach(worktrees.models, id: \.id) { entry in
                    Section {
                        ManagedWorktreesList(model: entry.model, root: worktrees.root, drafts: { model.unsavedDrafts(in: worktrees.root) },
                                             onApply: { worktree, files in
                                                 model.refreshContents()
                                                 guard worktree.isSyncedFolder, let host = model.hosts?.list.hosts.first(where: { $0.id == entry.id }) else { return }
                                                 Task { await model.hostSync?.noteRetrieved(files, for: worktrees.root, from: host) }
                                             }) { worktree in
                            if worktree.problem == nil {
                                Button("Open Terminal Here…") {
                                    dismiss()
                                    Task { @MainActor in
                                        try? await Task.sleep(for: .milliseconds(500))
                                        model.showTerminalOptions(hostID: entry.id, joining: worktree.id)
                                    }
                                }
                            }
                        }
                    }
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
