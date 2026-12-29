import EditorCore
import Foundation
import PreCore

extension HostGit {
    /// The iPad's Git, off the main thread.
    public static let embedded = HostGit(
        repositoryRoot: { folder in try await work { try EmbeddedGitTransfer.repositoryRoot(folder) } },
        initialize: { folder in try await work { try EmbeddedGitTransfer.initialize(folder) } },
        preview: { workspace, drafts in try await work { try EmbeddedGitTransfer.preview(workspace: workspace, drafts: drafts) } },
        summary: { preview in try await work { try EmbeddedGitTransfer.summary(of: preview) } },
        capture: { preview, untracked, drafts in
            try await work { try EmbeddedGitTransfer.capture(preview, untracked: untracked, drafts: drafts) }
        },
        blob: { path, snapshot, root in
            try await work {
                guard let data = EmbeddedGitTransfer.blob(at: path, in: snapshot, root: root) else {
                    throw GitSnapshot.Failure.refused("Can’t read the uploaded draft of \(path) from the last synced snapshot.")
                }
                return data
            }
        },
        blobs: { hashes, root in try await work { try EmbeddedGitTransfer.blobs(hashes, root: root) } },
        ignored: { paths, root in
            try await work {
                let repository = try GitRepository.open(at: root)
                return try paths.filter { try repository.isIgnored($0) }
            }
        },
        bundle: { baseline, haves, root in try await work { try EmbeddedGitTransfer.bundle(baseline, excluding: haves, root: root) } },
        release: { baseline, root in try? await work { EmbeddedGitTransfer.release(baseline, root: root) } },
        commitPreview: { workspace in try await work { try EmbeddedGitTransfer.commitPreview(workspace: workspace) } },
        commitBundle: { commit, haves, root in try await work { try EmbeddedGitTransfer.bundle(commit: commit, excluding: haves, root: root) } },
        identity: { root in
            try await work {
                let repository = try GitRepository.open(at: root)
                guard let name = try repository.configString("user.name"), !name.isEmpty,
                      let email = try repository.configString("user.email"), !email.isEmpty else {
                    throw GitSnapshot.Failure.refused("Set your name and email for commits first.")
                }
                return GitIdentity(name: name, email: email)
            }
        })

    private static func work<T: Sendable>(_ body: @escaping @Sendable () throws -> T) async throws -> T {
        try await Task.detached(operation: body).value
    }
}
