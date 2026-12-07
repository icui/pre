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
    public static func displayName(_ ref: String) -> String {
        if ref.hasPrefix("refs/heads/") { return String(ref.dropFirst("refs/heads/".count)) }
        if ref.hasPrefix("refs/remotes/") { return String(ref.dropFirst("refs/remotes/".count)) }
        return ref
    }

    /// Where the automatic base came from, for the picker's label.
    public enum Source: Equatable, Sendable {
        case pullRequest
        case defaultBranch
    }

    /// The base to compare against when the person hasn't picked one: the pull request's base,
    /// else the remote's default branch (`<remote>/HEAD`), else a local `main` or `master`.
    /// The remote's copy of a branch wins over the local one, so local commits on the base
    /// don't count as the branch's.
    /// - Parameters:
    ///   - pullRequestBase: The current branch's pull request base branch name, if any.
    ///   - remote: The selected remote (upstream's, else `origin` or the only one).
    ///   - remoteHead: `git symbolic-ref refs/remotes/<remote>/HEAD` output, a full refname.
    ///   - refs: Available refs from `refs(_:)`.
    public static func automaticBase(pullRequestBase: String?, remote: String?, remoteHead: String?,
                                     refs: [String]) -> (ref: String, source: Source)? {
        let available = Set(refs)
        func branch(_ name: String) -> String? {
            if let remote, available.contains("refs/remotes/\(remote)/\(name)") { return "refs/remotes/\(remote)/\(name)" }
            return available.contains("refs/heads/\(name)") ? "refs/heads/\(name)" : nil
        }
        if let base = pullRequestBase, !base.isEmpty, let ref = branch(base) { return (ref, .pullRequest) }
        if let head = remoteHead?.trimmingCharacters(in: .whitespacesAndNewlines), available.contains(head) {
            return (head, .defaultBranch)
        }
        for name in ["main", "master"] {
            if let ref = branch(name) { return (ref, .defaultBranch) }
        }
        return nil
    }

    /// `git diff --name-status -z -M <base>...HEAD`, so renames pair their paths.
    public static func nameStatusArguments(base: String) -> [String] {
        ["diff", "--name-status", "-z", "-M", "--no-relative", "--no-ext-diff", base + "...HEAD", "--"]
    }

    /// `git diff --numstat -z -M <base>...HEAD`, keyed by new path through `GitLineStat.parse`.
    public static func numstatArguments(base: String) -> [String] {
        ["diff", "--numstat", "-z", "-M", "--no-relative", "--no-ext-diff", base + "...HEAD", "--"]
    }

    /// One file's combined diff over the branch, old path included for a rename.
    public static func patchArguments(base: String, file: File) -> [String] {
        ["diff", "-M", "--src-prefix=a/", "--dst-prefix=b/", "--no-relative", "--unified=3",
         "--no-color", "--no-ext-diff", "--no-textconv", base + "...HEAD", "--"]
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
