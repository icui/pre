import Foundation

/// Branch Changes: what the current branch's commits change against a base, from the merge base
/// (`git diff base...HEAD`). Bases are full refnames (`refs/heads/main`, `refs/remotes/origin/main`)
/// so a tag or a file with the same name never changes what Git compares.
public enum GitBranchDiff {
    /// Local and remote-tracking branches, NUL-terminated.
    public static let refArguments = ["for-each-ref", "--format=%(refname)%00", "refs/heads/", "refs/remotes/"]

    /// Full refnames from `refArguments` output, without the `<remote>/HEAD` aliases.
    public static func refs(_ output: Data) -> [String] {
        output.split(separator: 0).compactMap { record in
            let ref = String(decoding: record, as: UTF8.self).trimmingCharacters(in: .newlines)
            guard ref.hasPrefix("refs/heads/") || ref.hasPrefix("refs/remotes/"),
                  !(ref.hasPrefix("refs/remotes/") && ref.hasSuffix("/HEAD")) else { return nil }
            return ref
        }
    }

    /// `main` for `refs/heads/main`, `origin/main` for `refs/remotes/origin/main`.
    /// A commit's ID is shortened.
    public static func displayName(_ ref: String) -> String {
        if ref.count == 40, ref.allSatisfy(\.isHexDigit) { return String(ref.prefix(9)) }
        if ref.hasPrefix("refs/heads/") { return String(ref.dropFirst("refs/heads/".count)) }
        if ref.hasPrefix("refs/remotes/") { return String(ref.dropFirst("refs/remotes/".count)) }
        return ref
    }

    /// Where the automatic base came from, for the picker's label.
    public enum Source: Equatable, Sendable {
        case pullRequest
        case defaultBranch
        /// The branch a host's worktree started from.
        case startingBranch
    }

    /// Normalizes a configured default branch (`develop`, `origin/develop`, `refs/heads/develop`,
    /// or `refs/remotes/origin/develop`) to a bare branch name for pull requests and ref lookup.
    public static func normalizedBranchName(_ configured: String?, remote: String? = nil,
                                            remotes: [String] = []) -> String? {
        guard var name = configured?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else {
            return nil
        }
        if name.hasPrefix("refs/heads/") {
            name = String(name.dropFirst("refs/heads/".count))
        } else if let remote, name.hasPrefix("refs/remotes/\(remote)/") {
            name = String(name.dropFirst("refs/remotes/\(remote)/".count))
        } else if name.hasPrefix("refs/remotes/") {
            let rest = name.dropFirst("refs/remotes/".count)
            if let slash = rest.firstIndex(of: "/") {
                name = String(rest[rest.index(after: slash)...])
            }
        } else {
            let allRemotes = Set(remotes + (remote.map { [$0] } ?? []))
            if let matched = allRemotes.filter({ name.hasPrefix($0 + "/") }).max(by: { $0.count < $1.count }) {
                name = String(name.dropFirst(matched.count + 1))
            }
        }
        return name.isEmpty ? nil : name
    }

    /// The base to compare against when the person hasn't picked one: the pull request's base,
    /// else the configured default branch (`workspace.defaultBranch`), else the remote's default
    /// branch (`<remote>/HEAD`), else a local `main` or `master`.
    /// The remote's copy of a branch wins over the local one, so local commits on the base
    /// don't count as the branch's.
    /// - Parameters:
    ///   - pullRequestBase: The current branch's pull request base branch name, if any.
    ///   - configuredDefaultBranch: Optional `workspace.defaultBranch` override.
    ///   - remote: The selected remote (upstream's, else `origin` or the only one).
    ///   - remoteHead: `git symbolic-ref refs/remotes/<remote>/HEAD` output, a full refname.
    ///   - refs: Available refs from `refs(_:)`.
    public static func automaticBase(pullRequestBase: String?, configuredDefaultBranch: String? = nil,
                                     remote: String?, remoteHead: String?,
                                     refs: [String]) -> (ref: String, source: Source)? {
        let available = Set(refs)
        func branch(_ name: String) -> String? {
            if let remote, available.contains("refs/remotes/\(remote)/\(name)") { return "refs/remotes/\(remote)/\(name)" }
            return available.contains("refs/heads/\(name)") ? "refs/heads/\(name)" : nil
        }
        if let base = pullRequestBase, !base.isEmpty, let ref = branch(base) { return (ref, .pullRequest) }
        if let configured = configuredDefaultBranch?.trimmingCharacters(in: .whitespacesAndNewlines), !configured.isEmpty {
            if available.contains(configured) { return (configured, .defaultBranch) }
            if available.contains("refs/remotes/\(configured)") { return ("refs/remotes/\(configured)", .defaultBranch) }
            if let name = normalizedBranchName(configured, remote: remote), let ref = branch(name) {
                return (ref, .defaultBranch)
            }
        }
        if let head = remoteHead?.trimmingCharacters(in: .whitespacesAndNewlines), available.contains(head) {
            return (head, .defaultBranch)
        }
        for name in ["main", "master"] {
            if let ref = branch(name) { return (ref, .defaultBranch) }
        }
        return nil
    }

    /// `git diff --name-status -z -M <base>...<branch>`, so renames pair their paths.
    public static func nameStatusArguments(base: String, branch: String = "HEAD") -> [String] {
        ["diff", "--name-status", "-z", "-M", "--no-relative", "--no-ext-diff", base + "..." + branch, "--"]
    }

    /// `git diff --numstat -z -M <base>...<branch>`, keyed by new path through `GitLineStat.parse`.
    public static func numstatArguments(base: String, branch: String = "HEAD") -> [String] {
        ["diff", "--numstat", "-z", "-M", "--no-relative", "--no-ext-diff", base + "..." + branch, "--"]
    }

    /// One file's combined diff over the branch, old path included for a rename.
    public static func patchArguments(base: String, branch: String = "HEAD", file: File) -> [String] {
        ["diff", "-M", "--src-prefix=a/", "--dst-prefix=b/", "--no-relative", "--unified=3",
         "--no-color", "--no-ext-diff", "--no-textconv", base + "..." + branch, "--"]
            + [file.original, file.path].compactMap { $0 }
    }

    /// A file the branch changes. `status` is Git's letter (A, M, D, R, C, T).
    public struct File: Equatable, Sendable, Identifiable {
        public let path: String
        public let original: String?
        public let status: Character
        public var id: String { path }

        public init(path: String, original: String? = nil, status: Character) {
            self.path = path
            self.original = original
            self.status = status
        }
    }

    /// Parses `nameStatusArguments` output. Renames and copies (`R100\0old\0new\0`) are keyed by the new path.
    public static func parseNameStatus(_ data: Data) -> [File] {
        var files: [File] = []
        var records = data.split(separator: 0, omittingEmptySubsequences: false).makeIterator()
        while let record = records.next() {
            guard let letter = String(decoding: record, as: UTF8.self).first else { continue }
            if letter == "R" || letter == "C" {
                guard let old = records.next(), let new = records.next() else { break }
                files.append(File(path: String(decoding: new, as: UTF8.self),
                                  original: String(decoding: old, as: UTF8.self), status: letter))
            } else {
                guard let path = records.next() else { break }
                files.append(File(path: String(decoding: path, as: UTF8.self), status: letter))
            }
        }
        return files
    }
}

extension SmartEntry {
    public static let branchDiffPrefix = "git-branch-diff/"
    public static let worktreeBranchDiffPrefix = "git-worktree-diff/"
    public static let branchDiffDetail = "Branch Changes"

    /// One file's committed changes on the current branch against the Branch Changes base.
    /// With `worktree`, on the branch that host worktree returned instead.
    public static func branchDiff(path: String, worktree: String? = nil) -> SmartEntry {
        SmartEntry(id: worktree.map { worktreeBranchDiffPrefix + $0 + "/" + path } ?? branchDiffPrefix + path, kind: .diff, title: path, detail: branchDiffDetail)
    }

    /// The host worktree whose branch a `branchDiff` entry is about, or nil for the current branch.
    public static func branchDiffWorktree(_ id: SmartEntry.ID) -> String? {
        guard id.hasPrefix(worktreeBranchDiffPrefix) else { return nil }
        return id.dropFirst(worktreeBranchDiffPrefix.count).split(separator: "/", maxSplits: 1).first.map(String.init)
    }

    /// The entry a `branchDiff` ID names, or nil for any other ID.
    public static func branchDiff(id: SmartEntry.ID) -> SmartEntry? {
        if let worktree = branchDiffWorktree(id) {
            let path = id.dropFirst(worktreeBranchDiffPrefix.count + worktree.count + 1)
            return path.isEmpty ? nil : branchDiff(path: String(path), worktree: worktree)
        }
        guard id.hasPrefix(branchDiffPrefix), id.count > branchDiffPrefix.count else { return nil }
        return branchDiff(path: String(id.dropFirst(branchDiffPrefix.count)))
    }
}

extension ResolvedSettings {
    /// `workspace.defaultBranch`, or nil when it's empty.
    public var configuredDefaultBranch: String? {
        let trimmed = string(for: .workspaceDefaultBranch).trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
