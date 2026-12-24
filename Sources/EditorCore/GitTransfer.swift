import Darwin
import Foundation

/// The client side of sending a repository to Pre Server (step 31): what the person approves,
/// the baseline captured from it, and the Git objects the host is missing. HEAD, local
/// branches, the live index and remotes are never changed; the baseline lives only under
/// `refs/pre/snapshots/<commit>`.
public enum GitTransfer {
    /// One changed path, as `git diff --name-status` reports it (`R` with the old path).
    public struct Change: Equatable, Hashable, Sendable {
        public let status: String
        public let path: String
        public let from: String?

        public init(status: String, path: String, from: String? = nil) {
            self.status = status
            self.path = path
            self.from = from
        }

        public var description: String { from.map { "\($0) → \(path)" } ?? path }
    }

    /// Everything the person sees and approves before a transfer.
    public struct Preview: Equatable, Sendable {
        /// The repository root, which is what's sent even when the workspace is a folder inside it.
        public let root: URL
        public let workspace: URL
        public let head: CommitID?
        public let branch: String?
        /// Commits reachable from HEAD: the history that's sent.
        public let commits: Int
        /// Of those, commits on no remote-tracking branch (never pushed, or no remote at all).
        public let unpushed: Int
        public let remotes: [String]
        public let staged: [Change]
        public let unstaged: [Change]
        /// Untracked, not ignored files the person may include.
        public let untracked: [String]
        /// Files with unsaved edits the person may include.
        public let drafts: [String]
        /// Links in the working files whose targets are outside the repository.
        public let externalLinks: [String]
        /// Why the repository can't be sent as it is. Nothing is sent while any remain.
        public let problems: [String]
        public let index: String
        public let tracked: String
        public let state: SnapshotTransfer.RepositoryState?

        public init(root: URL, workspace: URL, head: CommitID?, branch: String?, commits: Int, unpushed: Int,
                    remotes: [String], staged: [Change], unstaged: [Change], untracked: [String],
                    drafts: [String], externalLinks: [String], problems: [String],
                    index: String, tracked: String, state: SnapshotTransfer.RepositoryState? = nil) {
            self.root = root
            self.workspace = workspace
            self.head = head
            self.branch = branch
            self.commits = commits
            self.unpushed = unpushed
            self.remotes = remotes
            self.staged = staged
            self.unstaged = unstaged
            self.untracked = untracked
            self.drafts = drafts
            self.externalLinks = externalLinks
            self.problems = problems
            self.index = index
            self.tracked = tracked
            self.state = state
        }

        public var hasChanges: Bool { !staged.isEmpty || !unstaged.isEmpty }
        public var isOnlyPartOfRepository: Bool { FileNode.canonical(workspace).path != FileNode.canonical(root).path }

        /// Cautions shown above the approval.
        public var warnings: [String] {
            var warnings: [String] = []
            if commits > 0 {
                warnings.append("The whole history reachable from HEAD is sent. Old commits can hold files that were deleted later, such as passwords or keys.")
            }
            if isOnlyPartOfRepository {
                warnings.append("This workspace is part of a larger repository. Files outside \(workspace.lastPathComponent) are sent too.")
            }
            if !externalLinks.isEmpty {
                let names = externalLinks.prefix(3).joined(separator: ", ") + (externalLinks.count > 3 ? "…" : "")
                warnings.append("Links pointing outside the repository are sent as links only; their targets stay here (\(names)).")
            }
            return warnings
        }
    }

    public typealias Failure = GitSnapshot.Failure

    /// Name-like paths that usually hold secrets, flagged in the untracked list.
    public static func looksSecret(_ path: String) -> Bool {
        let name = (path as NSString).lastPathComponent.lowercased()
        return secretNames.contains(name) || name.hasPrefix(".env.") || secretSuffixes.contains(where: name.hasSuffix)
    }

    private static let secretNames: Set = [".env", ".netrc", ".npmrc", ".pypirc", "credentials", "credentials.json",
                                           "id_rsa", "id_ed25519", "id_ecdsa"]
    private static let secretSuffixes = [".pem", ".key", ".p12", ".keystore"]

    /// A bundle carries the history even if a later commit removed the private file.
    public static func checkTransferPath(_ path: String, commit: @autoclosure () -> String) throws {
        if GitSnapshot.isPrivate(path) {
            throw Failure.refused("Can’t send \(path) in commit \(commit().prefix(9)). Pre never sends .pre files, even if a later commit deletes them.")
        }
    }

    /// Every version of a likely secret that sending `baseline` would add to what the host has in
    /// `haves`: each commit is checked, so files deleted or renamed later are found too. Throws
    /// when the history can't be read in full.
    public static func outgoingSecrets(_ baseline: GitBaseline, excluding haves: [CommitID], root: URL) async throws -> [SecretFinding] {
        let r = root.path, git = GitSnapshot.runner
        let known = try await knownCommits(haves, root: root)
        let revisions = Data(([baseline.snapshot.value] + known.map { "^" + $0 }).joined(separator: "\n").utf8 + [0x0A])
        let names = (secretNames.sorted() + [".env.*"] + secretSuffixes.map { "*" + $0 }).map { ":(icase,glob)**/" + $0 }
        // `-c` lists what a merge itself changed; what it took from a parent is found there.
        let output = try await git.data(["--no-literal-pathspecs", "--no-replace-objects", "-c", "log.showRoot=true", "log", "--stdin",
                                         "--full-history", "-c", "--raw", "--no-abbrev", "--no-renames", "--no-ext-diff", "-z",
                                         "--format=commit:%H", "--"] + names + [":(glob)**/.pre/**", ":(glob)**/.pre"], in: r, stdin: revisions)
        var fields = output.split(separator: 0).map { String(decoding: $0, as: UTF8.self).drop { $0 == "\n" } }.filter { !$0.isEmpty }.makeIterator()
        var found = SecretFindings(baseline)
        var commit = ""
        while let field = fields.next() {
            if field.hasPrefix("commit:") {
                commit = String(field.dropFirst("commit:".count))
            } else if field.hasPrefix(":"), let path = fields.next() {
                // `:<modes> <hashes> <status>`, with one more of each per extra parent. The new hash is last.
                guard let blob = field.split(separator: " ").dropLast().last else { throw Failure.git("git log: unreadable output") }
                if !blob.allSatisfy({ $0 == "0" }) {
                    try checkTransferPath(String(path), commit: commit)
                    found.add(String(path), blob: String(blob), commit: commit)
                }
            } else {
                throw Failure.git("git log: unreadable output")
            }
        }
        return found.list
    }

    /// Those of `haves` this repository also has.
    private static func knownCommits(_ haves: [CommitID], root: URL) async throws -> [String] {
        guard !haves.isEmpty else { return [] }
        let query = Data(haves.map { $0.value + "^{commit}" }.joined(separator: "\n").utf8 + [0x0A])
        let answers = try await GitSnapshot.runner.text(["cat-file", "--batch-check=%(objectname) %(objecttype)"], in: root.path, stdin: query)
        return answers.split(separator: "\n").filter { $0.hasSuffix(" commit") }.map { String($0.prefix { $0 != " " }) }
    }

    // MARK: Preview

    /// Read what a transfer would send from the repository containing `workspace`. `drafts`
    /// are repository-relative paths with unsaved edits.
    public static func preview(workspace: URL, drafts: [String] = []) async throws -> Preview {
        let root = try await repositoryRoot(workspace)
        let head = try await GitSnapshot.head(root)
        let base = try await GitSnapshot.headOrEmptyTree(head, root: root)
        let r = root.path
        let git = GitSnapshot.runner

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
        let unmerged = Set(try await git.text(["ls-files", "--unmerged", "-z"], in: r).split(separator: "\0")
            .compactMap { $0.split(separator: "\t", maxSplits: 1).last.map(String.init) })
        if !unmerged.isEmpty {
            problems.append("Resolve the conflicts in \(unmerged.sorted().prefix(3).joined(separator: ", ")) first.")
        }
        for (marker, action) in [("MERGE_HEAD", "merge"), ("CHERRY_PICK_HEAD", "cherry-pick"), ("REVERT_HEAD", "revert"),
                                 ("rebase-merge", "rebase"), ("rebase-apply", "rebase")] {
            let path = try await git.text(["rev-parse", "--path-format=absolute", "--git-path", marker], in: r)
            if FileManager.default.fileExists(atPath: path) {
                problems.append("Finish or abort the \(action) in progress first.")
                break
            }
        }
        let gitlinks = try await git.text(["ls-files", "--stage", "-z"], in: r).split(separator: "\0")
            .filter { $0.hasPrefix("160000 ") }.compactMap { $0.split(separator: "\t", maxSplits: 1).last.map(String.init) }
        if !gitlinks.isEmpty {
            problems.append("Submodules (\(gitlinks.prefix(3).joined(separator: ", "))) can’t be sent yet.")
        }

        var index = "", tracked = ""
        var staged: [Change] = [], unstaged: [Change] = []
        if unmerged.isEmpty {
            let trees = try await GitBaselines.trees(at: r, head: head, untracked: .none, git: git)
            index = trees.index
            tracked = trees.working
            staged = try await changes(from: base, to: index, root: root)
            unstaged = try await changes(from: index, to: tracked, root: root)
        }
        let commits = head == nil ? 0 : Int(try await git.text(["rev-list", "--count", "HEAD"], in: r)) ?? 0
        let unpushed = head == nil ? 0 : Int(try await git.text(["rev-list", "--count", "HEAD", "--not", "--remotes"], in: r)) ?? 0
        let remotes = try await git.text(["remote"], in: r).split(separator: "\n").map(String.init)
        let untracked = try await git.text(["ls-files", "--others", "--exclude-standard", "-z"], in: r)
            .split(separator: "\0").map(String.init).filter { !GitSnapshot.isPrivate($0) }
        let links = tracked.isEmpty ? [] : try await externalLinks(tree: tracked, root: root)
        return Preview(root: root, workspace: workspace, head: head, branch: await GitSnapshot.branch(root),
                       commits: commits, unpushed: unpushed, remotes: remotes, staged: staged, unstaged: unstaged,
                       untracked: untracked, drafts: await GitSnapshot.sendableDrafts(drafts, root: root).sorted(),
                       externalLinks: links, problems: problems, index: index, tracked: tracked,
                       state: try await SnapshotTransfer.state(root))
    }

    /// The top folder of the repository holding `folder`.
    public static func repositoryRoot(_ folder: URL) async throws -> URL {
        guard let top = try? await GitSnapshot.git(["rev-parse", "--show-toplevel"], in: folder).trimmingCharacters(in: .newlines),
              !top.isEmpty else {
            throw Failure.refused("\(folder.lastPathComponent) isn’t a Git repository.")
        }
        return FileNode.canonical(URL(fileURLWithPath: top, isDirectory: true))
    }

    /// Make `folder` a new, empty repository, after the person agreed. Nothing is committed.
    public static func initialize(_ folder: URL) async throws {
        _ = try await GitSnapshot.git(["init", "--quiet"], in: folder)
    }

    // MARK: Capture

    /// Record the approved preview as a baseline, adding the `untracked` files and `drafts`
    /// (repository-relative path to unsaved bytes) the person chose. Refuses, recording nothing,
    /// if HEAD, the staged state or any tracked file changed since the preview.
    public static func capture(_ preview: Preview, untracked: [String] = [], drafts: [String: Data] = [:]) async throws -> GitBaseline {
        guard preview.problems.isEmpty else { throw Failure.refused(preview.problems[0]) }
        let root = preview.root, r = root.path, git = GitSnapshot.runner
        guard try await GitSnapshot.head(root) == preview.head else {
            throw Failure.refused("HEAD moved after the preview. Preview again.")
        }
        let current = try await GitBaselines.trees(at: r, head: preview.head, untracked: .none, git: git)
        guard current.index == preview.index else {
            throw Failure.refused("Staged changes changed after the preview. Preview again.")
        }
        guard current.working == preview.tracked else {
            throw Failure.refused("Files changed after the preview. Preview again.")
        }
        let offered = Set(preview.untracked)
        guard untracked.allSatisfy(offered.contains), Set(drafts.keys).isSubset(of: Set(preview.drafts)) else {
            throw Failure.refused("Choose files from the preview.")
        }
        let working = untracked.isEmpty && drafts.isEmpty ? preview.tracked
            : try await GitBaselines.workingTree(at: r, head: preview.head, untracked: .paths(untracked), drafts: drafts, git: git)
        let baseline = try await GitBaselines.commit(index: preview.index, working: working, head: preview.head,
                                                     branch: preview.branch, in: r, git: git)
        _ = try await git.data(["update-ref", GitBaseline.snapshotRef(baseline.snapshot), baseline.snapshot.value], in: r)
        return baseline
    }

    /// A bundle of the baseline without the objects reachable from `haves` this repository also
    /// has. Returns nil when the host already holds the baseline.
    public static func bundle(_ baseline: GitBaseline, excluding haves: [CommitID], root: URL) async throws -> Data? {
        if haves.contains(baseline.snapshot) { return nil }
        let r = root.path, git = GitSnapshot.runner
        let known = try await knownCommits(haves, root: root).map { "^" + $0 }
        let file = FileManager.default.temporaryDirectory.appending(path: "pre-\(UUID().uuidString).bundle")
        defer { try? FileManager.default.removeItem(at: file) }
        let revisions = Data(([GitBaseline.snapshotRef(baseline.snapshot)] + known).joined(separator: "\n").utf8 + [0x0A])
        _ = try await git.data(["bundle", "create", "--quiet", file.path, "--stdin"], in: r, stdin: revisions)
        return try Data(contentsOf: file)
    }

    /// Drop the local ref of a baseline no longer needed (sent and finished with, or abandoned).
    public static func release(_ baseline: GitBaseline, root: URL) async {
        _ = try? await GitSnapshot.git(["update-ref", "-d", GitBaseline.snapshotRef(baseline.snapshot)], in: root)
    }

    // MARK: Helpers

    private static func changes(from: String, to: String, root: URL) async throws -> [Change] {
        let fields = try await GitSnapshot.git(["diff-tree", "-r", "-z", "-M", "--name-status", from, to], in: root)
            .split(separator: "\0", omittingEmptySubsequences: false).map(String.init)
        var changes: [Change] = []
        var index = 0
        while index + 1 < fields.count, !fields[index].isEmpty {
            let status = String(fields[index].prefix(1))
            if status == "R" || status == "C", index + 2 < fields.count {
                changes.append(Change(status: status, path: fields[index + 2], from: fields[index + 1]))
                index += 3
            } else {
                changes.append(Change(status: status, path: fields[index + 1]))
                index += 2
            }
        }
        // Tracked changes are shown as they'll be sent; the repository's `.pre/` is already reset.
        return changes
    }

    /// Links in `tree` whose target, read from disk, resolves outside the repository.
    private static func externalLinks(tree: String, root: URL) async throws -> [String] {
        let entries = try await GitSnapshot.git(["ls-tree", "-r", "-z", tree], in: root).split(separator: "\0")
        let rootPath = FileNode.canonical(root).path
        return entries.filter { $0.hasPrefix("120000 ") }.compactMap { entry -> String? in
            guard let path = entry.split(separator: "\t", maxSplits: 1).last.map(String.init),
                  let target = try? FileManager.default.destinationOfSymbolicLink(atPath: root.appending(path: path).path) else { return nil }
            let base = target.hasPrefix("/") ? URL(fileURLWithPath: target)
                : root.appending(path: path).deletingLastPathComponent().appending(path: target)
            let resolved = base.standardizedFileURL.path
            return resolved == rootPath || resolved.hasPrefix(rootPath + "/") ? nil : path
        }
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

    private static func key(for root: URL) -> String {
        #if os(iOS)
        // iPadOS moves the app's own folder when it updates or reinstalls the app.
        let home = URL(filePath: NSHomeDirectory(), directoryHint: .isDirectory).resolvingSymlinksInPath().path
        let path = root.resolvingSymlinksInPath().path
        if path.hasPrefix(home + "/") { return "~" + path.dropFirst(home.count) }
        #endif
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
