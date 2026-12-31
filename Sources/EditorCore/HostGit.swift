import Foundation
import PreCore

/// The Git each app brings to work on hosts: the Mac's `git`, or the iPad's embedded one.
public struct HostGit: Sendable {
    /// The files among `paths` that aren't tracked because an ignore rule covers them. No commit has them.
    public let ignored: @Sendable (_ paths: Set<String>, _ root: URL) async throws -> Set<String>
    /// Who commits made on a host are by.
    public let identity: @Sendable (_ root: URL) async throws -> GitIdentity
    public let transfers: BranchTransferGit

    public init(ignored: @escaping @Sendable (Set<String>, URL) async throws -> Set<String>,
                identity: @escaping @Sendable (URL) async throws -> GitIdentity,
                transfers: BranchTransferGit) {
        self.ignored = ignored
        self.identity = identity
        self.transfers = transfers
    }

    #if os(macOS)
    public static let system = system { nil }

    /// `environment` is what commits made on this Mac run in, or nil for the app's own.
    public static func system(environment: @escaping @Sendable () async -> [String: String]?) -> HostGit {
        HostGit(
            ignored: { paths, root in
                guard !paths.isEmpty else { return [] }
                let output = try await GitSnapshot.runner.data(["ls-files", "-z", "--others", "--ignored", "--exclude-standard", "--"] + paths.sorted(), in: root.path)
                return Set(output.split(separator: 0).map { String(decoding: $0, as: UTF8.self) })
            },
            identity: { try await GitTransfer.identity(root: $0) },
            transfers: .system(environment: environment))
    }
    #endif
}
