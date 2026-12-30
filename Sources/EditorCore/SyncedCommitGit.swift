import Foundation
import PreCore

/// Taking a commit made in a host's synced folder onto the branch checked out here, with the Mac's `git` or
/// the iPad's embedded one.
public struct SyncedCommitGit: Sendable {
    /// What has to hold still for the branch to move.
    public struct State: Equatable, Sendable {
        /// nil when HEAD is detached.
        public let branch: String?
        public let head: String
        /// Everything uncommitted, untracked files included.
        public let changed: Set<String>
        public let hasStaged: Bool
        /// A merge, rebase or cherry-pick is in progress.
        public let hasOperation: Bool

        public init(_ status: GitStatus, operation: GitOperation?) {
            branch = status.branch == "(detached)" ? nil : status.branch
            head = status.oid
            changed = Set(status.changes.flatMap { [$0.path] + ($0.original.map { [$0] } ?? []) })
            hasStaged = status.changes.contains { $0.conflicted || ($0.index != "." && $0.index != "?") }
            hasOperation = operation != nil
        }
    }

    public let state: @Sendable (_ root: URL) async throws -> State
    /// Whether a commit here would run hooks.
    public let hasHooks: @Sendable (_ root: URL) async throws -> Bool
    /// The commit as it goes on the branch: signed when signing is on here, else as it is. No ref moves.
    public let signed: @Sendable (_ commit: CommitID, _ root: URL) async throws -> CommitID
    /// What a commit has at `paths`, as `HostFile.version` names it. Paths it lacks are left out.
    public let versions: @Sendable (_ paths: Set<String>, _ commit: CommitID, _ root: URL) async throws -> [String: String]
    /// Move HEAD and its branch forward to a commit that's here, with the files. Those in `settled` become what was
    /// decided. Refused, with every file as it was, when that would overwrite anything else local, ignored files included.
    public let fastForward: @Sendable (_ commit: CommitID, _ settled: [SettledFile], _ root: URL) async throws -> Void

    public init(state: @escaping @Sendable (URL) async throws -> State, hasHooks: @escaping @Sendable (URL) async throws -> Bool,
                signed: @escaping @Sendable (CommitID, URL) async throws -> CommitID,
                versions: @escaping @Sendable (Set<String>, CommitID, URL) async throws -> [String: String],
                fastForward: @escaping @Sendable (CommitID, [SettledFile], URL) async throws -> Void) {
        self.state = state
        self.hasHooks = hasHooks
        self.signed = signed
        self.versions = versions
        self.fastForward = fastForward
    }

    /// The hooks `git commit` runs.
    public static let hooks: Set<String> = ["pre-commit", "prepare-commit-msg", "commit-msg", "post-commit"]

    #if os(macOS)
    /// `environment` has the signing program, its settings and any filters, as for commits made here.
    static func system(environment: @escaping @Sendable () async -> [String: String]?) -> SyncedCommitGit {
        let git = GitSnapshot.runner(base: environment)
        return SyncedCommitGit(
            state: { root in
                let status = GitStatus(porcelain: try await git.data(["status", "--porcelain=v2", "-z", "--branch", "-uall"], in: root.path))
                let paths = try await git.text(GitOperation.probeArguments, in: root.path).split(separator: "\n").map(String.init)
                return State(status, operation: GitOperation.inProgress(paths: paths) {
                    FileManager.default.fileExists(atPath: $0.hasPrefix("/") ? $0 : root.appending(path: $0).path)
                })
            },
            hasHooks: { root in
                // The last one is the runner's own, which turns hooks off.
                let chosen = try await git.text(["config", "--type=path", "--get-all", "core.hooksPath"], in: root.path).split(separator: "\n").dropLast().last
                let folder = if let chosen { String(chosen) } else {
                    try await git.text(["rev-parse", "--path-format=absolute", "--git-common-dir"], in: root.path) + "/hooks"
                }
                let url = folder.hasPrefix("/") ? URL(fileURLWithPath: folder) : root.appending(path: folder)
                return hooks.contains { FileManager.default.isExecutableFile(atPath: url.appending(path: $0).path) }
            },
            signed: { commit, root in
                guard (try? await git.text(["config", "--type=bool", "--get", "commit.gpgsign"], in: root.path)) == "true" else { return commit }
                let fields = try await git.text(["log", "-1", "--format=%T%n%P%n%an%n%ae%n%ad", "--date=raw", commit.value], in: root.path)
                    .split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
                let raw = try await git.data(["cat-file", "commit", commit.value], in: root.path)
                guard fields.count == 5, let blank = raw.firstRange(of: Data("\n\n".utf8)) else { throw GitSnapshot.Failure.git("Can’t read commit \(commit.value.prefix(9)).") }
                let parents = fields[1].split(separator: " ").flatMap { ["-p", String($0)] }
                let made = try await git.data(["commit-tree", "-S"] + parents + ["-F", "-", fields[0]], in: root.path,
                                              environment: ["GIT_AUTHOR_NAME": fields[2], "GIT_AUTHOR_EMAIL": fields[3], "GIT_AUTHOR_DATE": fields[4]],
                                              stdin: Data(raw[blank.upperBound...]))
                return try CommitID(String(decoding: made, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
            },
            versions: { paths, commit, root in
                guard !paths.isEmpty else { return [:] }
                var versions: [String: String] = [:]
                // "mode type hash TAB path"
                for line in try await git.data(["ls-tree", "-r", "-z", "--full-tree", commit.value], in: root.path).split(separator: 0) {
                    let parts = String(decoding: line, as: UTF8.self).split(separator: "\t", maxSplits: 1).map(String.init)
                    guard parts.count == 2, paths.contains(parts[1]) else { continue }
                    let fields = parts[0].split(separator: " ")
                    if fields.count == 3 { versions[parts[1]] = "\(fields[0]) \(fields[2])" }
                }
                return versions
            },
            fastForward: { commit, settled, root in
                let merge = ["merge", "--ff-only", "--no-overwrite-ignore", "--no-verify-signatures", "--quiet", commit.value]
                guard !settled.isEmpty else {
                    _ = try await git.data(merge, in: root.path)
                    return
                }
                func stage(_ versions: [(path: String, version: String)], _ environment: [String: String] = [:]) async throws {
                    guard !versions.isEmpty else { return }
                    _ = try await git.data(["update-index", "-z", "--replace", "--index-info"], in: root.path, environment: environment,
                                           stdin: Data(versions.map { "\($0.version)\t\($0.path)\0" }.joined().utf8))
                }
                var written: [(path: String, version: String)] = []
                for file in settled {
                    switch file.outcome {
                    case .asIs: break
                    case .committed: written.append((file.path, file.there))
                    case .merged(let text, let mode):
                        written.append((file.path, mode + " " + (try await git.text(["hash-object", "-w", "--stdin"], in: root.path, stdin: text))))
                    }
                }
                let writes = written
                try await FileBackup.protecting(writes.map(\.path), in: root) { folder in
                    // Through an index of their own, so Git writes them with this repository's filters and line endings.
                    let own = ["GIT_INDEX_FILE": folder.appending(path: "index").path]
                    let present = writes.filter { !SyncedFile.isMissing($0.version) }
                    if !present.isEmpty {
                        try await stage(present, own)
                        _ = try await git.data(["checkout-index", "--force", "--stdin", "-z"], in: root.path, environment: own,
                                               stdin: Data(present.map { $0.path + "\0" }.joined().utf8))
                    }
                    for file in writes where SyncedFile.isMissing(file.version) { try FileBackup.remove(root.appending(path: file.path)) }
                    // Git leaves a file alone, whatever it holds, once the index has the commit's version of it.
                    try await stage(settled.map { ($0.path, $0.there) })
                    do { _ = try await git.data(merge, in: root.path) } catch {
                        try? await stage(settled.map { ($0.path, $0.head) })
                        throw error
                    }
                }
            })
    }
    #endif
}
