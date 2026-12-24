@testable import EditorCore
import Foundation

/// The parts of a repository that sending it or running a copy must not change.
struct RepositoryState: Equatable {
    let head: String
    let branch: String
    /// Digest of the staged entries, so a stat-only index refresh doesn't count.
    let index: String
    /// Digest of local branches, tags, remote-tracking branches and remote configuration.
    let refs: String

    init(_ root: URL) async throws {
        head = (try? await GitSnapshot.git(["rev-parse", "--verify", "HEAD"], in: root)) ?? ""
        branch = (try? await GitSnapshot.git(["symbolic-ref", "-q", "HEAD"], in: root)) ?? "(detached)"
        index = GitSnapshot.digest(try await GitSnapshot.gitData(["ls-files", "--stage", "-z"], in: root))
        let refs = try await GitSnapshot.gitData(["for-each-ref", "--format=%(refname) %(objectname)",
                                                  "refs/heads", "refs/tags", "refs/remotes"], in: root)
        let remotes = (try? await GitSnapshot.gitData(["config", "--get-regexp", "^(remote|branch)\\."], in: root)) ?? Data()
        self.refs = GitSnapshot.digest(refs + remotes)
    }
}

extension SSHDestination {
    /// A known-hosts file for this Mac made from its own `/etc/ssh` host keys, which is how a
    /// localhost connection verifies the server without trusting the first answer.
    static func writeLocalhostKnownHosts(to url: URL, keysIn folder: URL = URL(fileURLWithPath: "/etc/ssh")) throws {
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path)
            .filter { $0.hasPrefix("ssh_host_") && $0.hasSuffix("_key.pub") }.sorted()
        let lines = try names.map { name -> String in
            let fields = try String(contentsOf: folder.appending(path: name), encoding: .utf8).split(separator: " ")
            guard fields.count >= 2 else { throw HostConnectionError.closed("unreadable host key \(name)") }
            return "localhost,127.0.0.1,::1 \(fields[0]) \(fields[1])"
        }
        guard !lines.isEmpty else { throw HostConnectionError.closed("no host keys in \(folder.path)") }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data((lines.joined(separator: "\n") + "\n").utf8).write(to: url, options: .atomic)
    }
}
