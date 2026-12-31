import EditorCore
import Foundation
import PreCore

extension HostGit {
    /// The iPad's Git, off the main thread. `signature` says who commits are by.
    public static func embedded(signature: @escaping EmbeddedGitService.Signature) -> HostGit { HostGit(
        ignored: { paths, root in
            try await work {
                let repository = try GitRepository.open(at: root)
                return try paths.filter { try repository.isIgnored($0) }
            }
        },
        identity: { root in
            try await work {
                let author = try signature(try GitRepository.open(at: root))
                return GitIdentity(name: author.name, email: author.email)
            }
        },
        transfers: .embedded)
    }

    private static func work<T: Sendable>(_ body: @escaping @Sendable () throws -> T) async throws -> T {
        try await Task.detached(operation: body).value
    }
}
