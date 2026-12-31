import Darwin
import Foundation

/// The client side of sending a branch's commits to Pre Server: what the person approves, and the
/// Git objects the host is missing. HEAD, local branches, the index and remotes are never changed.
public enum GitTransfer {
    /// The commit a new worktree on a host starts from. Only it and its history are sent, never files
    /// as they are here.
    public struct CommitPreview: Equatable, Sendable {
        public let root: URL
        public let workspace: URL
        public let head: CommitID
        public let branch: String
        /// Whether files differ from the commit, tracked or not. They stay here.
        public let hasUncommittedEdits: Bool
        /// Names of the local branches.
        public let branches: Set<String>
        public let commits: Int
        public let unpushed: Int
        public let hasRemotes: Bool

        public init(root: URL, workspace: URL, head: CommitID, branch: String, hasUncommittedEdits: Bool, branches: Set<String>,
                    commits: Int, unpushed: Int, hasRemotes: Bool) {
            self.root = root
            self.workspace = workspace
            self.head = head
            self.branch = branch
            self.hasUncommittedEdits = hasUncommittedEdits
            self.branches = branches
            self.commits = commits
            self.unpushed = unpushed
            self.hasRemotes = hasRemotes
        }

        public var isOnlyPartOfRepository: Bool { FileNode.canonical(workspace).path != FileNode.canonical(root).path }

        /// Cautions shown above the approval.
        public var warnings: [String] {
            var warnings = ["The whole history reachable from HEAD is sent. Old commits can hold files that were deleted later, such as passwords or keys."]
            if isOnlyPartOfRepository {
                warnings.append("This workspace is part of a larger repository. Files outside \(workspace.lastPathComponent) are sent too.")
            }
            return warnings
        }
    }

    /// Why no worktree can start from here, or nil when one can.
    public static func worktreeProblem(hasCommit: Bool, branch: String?) -> String? {
        if !hasCommit { return "Make a first commit to create worktrees." }
        return branch == nil ? "Check out a branch to create worktrees." : nil
    }

    /// As above, from the status shown; nil without a repository.
    public static func worktreeProblem(_ status: GitStatus?) -> String? {
        worktreeProblem(hasCommit: status.map { $0.oid != "(initial)" } ?? false, branch: status.flatMap { $0.branch == "(detached)" ? nil : $0.branch })
    }

    public typealias Failure = GitSnapshot.Failure

    public static func privateFile(_ path: String, commit: String) -> Failure {
        .refused("Can’t send \(path) in commit \(commit.prefix(9)). Pre never sends .pre files, even if a later commit deletes them.")
    }

    /// Walk every outgoing branch, comparing merges to their first parent. A later deletion
    /// doesn't remove the original file from a bundle.
    private static func checkPrivateFiles(_ revisions: Data, in root: String) async throws {
        let output = try await GitSnapshot.runner.data([
            "--no-literal-pathspecs", "--no-replace-objects", "-c", "log.showRoot=true", "log", "--stdin",
            "--full-history", "--diff-merges=first-parent", "--no-renames", "--diff-filter=AMT",
            "--name-only", "-z", "--format=%H", "-1", "--", ":(glob)**/.pre/**", ":(glob)**/.pre"
        ], in: root, stdin: revisions)
        guard !output.isEmpty else { return }
        let fields = output.split(separator: 0)
        guard fields.count >= 2 else { throw Failure.git("Can’t check outgoing history for .pre files.") }
        throw privateFile(String(decoding: fields[1].drop { $0 == 10 }, as: UTF8.self),
                          commit: String(decoding: fields[0], as: UTF8.self))
    }

    /// Those of `haves` this repository also has.
    private static func knownCommits(_ haves: [CommitID], root: URL) async throws -> [String] {
        guard !haves.isEmpty else { return [] }
        let query = Data(haves.map { $0.value + "^{commit}" }.joined(separator: "\n").utf8 + [0x0A])
        let answers = try await GitSnapshot.runner.text(["cat-file", "--batch-check=%(objectname) %(objecttype)"], in: root.path, stdin: query)
        return answers.split(separator: "\n").filter { $0.hasSuffix(" commit") }.map { String($0.prefix { $0 != " " }) }
    }

    /// Why this repository's history can't be sent.
    private static func historyProblems(_ root: URL) async throws -> [String] {
        let r = root.path, git = GitSnapshot.runner
        var problems: [String] = []
        if try await git.text(["rev-parse", "--is-shallow-repository"], in: r) == "true" {
            problems.append("This is a shallow clone, so part of its history isn’t on this Mac. Fetch the full history (git fetch --unshallow) first.")
        }
        if let format = try? await git.text(["rev-parse", "--show-object-format"], in: r), format != "sha1" {
            problems.append("Repositories using \(format) object names can’t be sent yet.")
        }
        let promisor = (try? await git.text(["config", "--get-regexp", "^(extensions\\.partialclone|remote\\..*\\.promisor)$"], in: r)) ?? ""
        if !promisor.isEmpty {
            problems.append("This is a partial clone, so some objects aren’t on this Mac. Fetch them first.")
        }
        return problems
    }

    private static func submoduleProblem(_ root: URL) async throws -> String? {
        let gitlinks = try await GitSnapshot.runner.text(["ls-files", "--stage", "-z"], in: root.path).split(separator: "\0")
            .filter { $0.hasPrefix("160000 ") }.compactMap { $0.split(separator: "\t", maxSplits: 1).last.map(String.init) }
        return gitlinks.isEmpty ? nil : "Submodules (\(gitlinks.prefix(3).joined(separator: ", "))) can’t be sent yet."
    }

    /// The top folder of the repository holding `folder`.
    public static func repositoryRoot(_ folder: URL) async throws -> URL {
        guard let top = try? await GitSnapshot.git(["rev-parse", "--show-toplevel"], in: folder).trimmingCharacters(in: .newlines),
              !top.isEmpty else {
            throw Failure.refused("\(folder.lastPathComponent) isn’t a Git repository.")
        }
        return FileNode.canonical(URL(fileURLWithPath: top, isDirectory: true))
    }

    /// The commit checked out in the repository containing `workspace`, for a new worktree. Conflicts and undecided files don't matter: no file is read.
    public static func commitPreview(workspace: URL) async throws -> CommitPreview {
        let root = try await repositoryRoot(workspace), r = root.path, git = GitSnapshot.runner
        let head = try await GitSnapshot.head(root), branch = await GitSnapshot.branch(root)
        if let problem = worktreeProblem(hasCommit: head != nil, branch: branch) { throw Failure.refused(problem) }
        guard let head, let branch else { throw Failure.refused("Check out a branch to create worktrees.") }
        var problems = try await historyProblems(root)
        if let submodules = try await submoduleProblem(root) { problems.append(submodules) }
        if let problem = problems.first { throw Failure.refused(problem) }
        let changed = try await git.text(["status", "--porcelain", "-z", "--no-renames", "--untracked-files=all"], in: r)
            .split(separator: "\0").contains { !GitSnapshot.isPrivate(String($0.dropFirst(3))) }
        let branches = try await git.text(["for-each-ref", "--format=%(refname)", "refs/heads/"], in: r)
            .split(separator: "\n").map { String($0.dropFirst("refs/heads/".count)) }
        return CommitPreview(root: root, workspace: workspace, head: head, branch: branch, hasUncommittedEdits: changed, branches: Set(branches),
                             commits: Int(try await git.text(["rev-list", "--count", head.value], in: r)) ?? 0,
                             unpushed: Int(try await git.text(["rev-list", "--count", head.value, "--not", "--remotes"], in: r)) ?? 0,
                             hasRemotes: try await !git.text(["remote"], in: r).isEmpty)
    }

    /// A bundle of `commit` and its history without what's reachable from `haves`, or nil when that's
    /// everything. No other ref or file is in it.
    public static func bundle(commit: CommitID, excluding haves: [CommitID], root: URL) async throws -> Data? {
        let r = root.path, git = GitSnapshot.runner
        let known = try await knownCommits(haves, root: root).map { "^" + $0 }
        let range = Data(([commit.value] + known).joined(separator: "\n").utf8 + [0x0A])
        guard try await git.text(["rev-list", "--count", "--stdin"], in: r, stdin: range) != "0" else { return nil }
        try await checkPrivateFiles(range, in: r)
        // A bundle names refs, not bare commits.
        let ref = "refs/pre/outgoing/\(UUID().uuidString.lowercased())"
        let file = FileManager.default.temporaryDirectory.appending(path: "pre-\(UUID().uuidString).bundle")
        _ = try await git.data(["update-ref", ref, commit.value], in: r)
        let made = await Result {
            _ = try await git.data(["--no-replace-objects", "bundle", "create", "--quiet", file.path, "--stdin"], in: r,
                                   stdin: Data(([ref] + known).joined(separator: "\n").utf8 + [0x0A]))
            return try Data(contentsOf: file)
        }
        try? FileManager.default.removeItem(at: file)
        _ = try? await git.data(["update-ref", "-d", ref], in: r)
        return try made.get()
    }

    /// Who commits made here are by, for one made on a host.
    public static func identity(root: URL) async throws -> GitIdentity {
        func value(_ key: String) async -> String { ((try? await GitSnapshot.runner.text(["config", "--get", key], in: root.path)) ?? "") }
        let identity = GitIdentity(name: await value("user.name"), email: await value("user.email"))
        guard !identity.name.isEmpty, !identity.email.isEmpty else {
            throw Failure.refused("Set your name and email for commits (user.name and user.email) first.")
        }
        return identity
    }
}

/// This device's identity for each repository it sends to hosts, so every transfer of the same
/// repository lands in the same host checkout. Kept in Application Support by repository root,
/// never in the repository or its `.pre/`.
public struct HostProjectIDs: Codable, Equatable, Sendable {
    public private(set) var projects: [String: UUID] = [:]

    public init() {}

    public static func defaultURL() -> URL {
        AppSupport.folder().appending(path: "HostProjects.json", directoryHint: .notDirectory)
    }

    /// Also keys `HostAgentProfileBindings` and `TaskTrustStore`.
    static func key(for root: URL) -> String {
        #if os(iOS)
        // iPadOS moves the app's own folder when it updates or reinstalls the app.
        return key(for: root, containerHome: NSHomeDirectory())
        #else
        return FileNode.canonical(root).path
        #endif
    }

    static func key(for root: URL, containerHome: String) -> String {
        let home = URL(filePath: containerHome, directoryHint: .isDirectory).resolvingSymlinksInPath().path
        let path = root.resolvingSymlinksInPath().path
        if path.hasPrefix(home + "/") { return "~" + path.dropFirst(home.count) }
        return FileNode.canonical(root).path
    }

    /// The identity `root` was sent under before, if any.
    public static func known(for root: URL, in url: URL = defaultURL()) -> Identity<Workspace>? {
        (try? JSONDecoder().decode(HostProjectIDs.self, from: Data(contentsOf: url)))?.projects[key(for: root)].map { Identity($0) }
    }

    /// The identity for `root`, made and saved the first time.
    public static func identity(for root: URL, in url: URL = defaultURL()) throws -> Identity<Workspace> {
        var store = (try? JSONDecoder().decode(HostProjectIDs.self, from: Data(contentsOf: url))) ?? HostProjectIDs()
        let key = key(for: root)
        if let id = store.projects[key] { return Identity(id) }
        let id = UUID()
        store.projects[key] = id
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(store).write(to: url, options: .atomic)
        return Identity(id)
    }
}
