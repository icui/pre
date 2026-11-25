import Foundation

/// Fetch, pull and push. Each runs only when the user presses its button, with no stdin,
/// `GIT_TERMINAL_PROMPT=0` and an SSH command in batch mode, so missing credentials fail
/// with Git's message instead of waiting for a prompt nobody can see.
public enum GitRemote {
    /// Fetches every remote and drops remote-tracking branches deleted there.
    public static let fetchArguments = ["fetch", "--all", "--prune"]

    /// Pulls into the current branch. When the user hasn't set `pull.rebase` or `pull.ff`,
    /// Git refuses diverged branches until told how to reconcile them, so Pre merges
    /// (Git's long-standing default) and any conflicts show in Changes.
    public static func pullArguments(reconcileConfigured: Bool) -> [String] {
        // `--quiet` drops the fetch report, so a failure's message is the conflict itself.
        reconcileConfigured ? ["pull", "--quiet"] : ["pull", "--quiet", "--no-rebase"]
    }

    /// Reads `pull.rebase` and `pull.ff`; any output means the user chose how pull reconciles.
    public static let pullConfigArguments = ["config", "--get-regexp", "^pull\\.(rebase|ff)$"]

    /// Pushes the current branch. A branch with an upstream pushes as configured; one without
    /// is published to `remote` under its own name and starts tracking it. Returns nil when
    /// there is nowhere to push (detached HEAD, or no remote to choose).
    public static func pushArguments(status: GitStatus, remotes: [String], force: Bool = false) -> [String]? {
        guard !status.branch.isEmpty, status.branch != "(detached)" else { return nil }
        if !status.upstream.isEmpty {
            return force ? ["push", "--force-with-lease"] : ["push"]
        }
        guard let remote = publishRemote(remotes) else { return nil }
        return ["push", "--set-upstream", remote, "HEAD"]
    }

    /// The remote a branch without an upstream is published to: `origin`, or the only remote.
    public static func publishRemote(_ remotes: [String]) -> String? {
        remotes.contains("origin") ? "origin" : remotes.count == 1 ? remotes[0] : nil
    }

    /// Remote names from `git remote`.
    public static func remotes(_ output: String) -> [String] {
        output.split(whereSeparator: \.isNewline).map(String.init).filter { !$0.isEmpty }
    }

    /// Whether a push failed because the remote has commits this branch lacks
    /// (stderr read with `LC_ALL=C`), so pulling or force pushing would get it through.
    public static func rejectedAsBehind(_ stderr: String) -> Bool {
        stderr.contains("[rejected]") && (stderr.contains("non-fast-forward") || stderr.contains("fetch first"))
    }

    /// Wraps the user's SSH command (from `core.sshCommand` or `GIT_SSH_COMMAND`) so it
    /// never asks for a passphrase, password or host-key confirmation. Keys in the agent
    /// or the keychain still work.
    public static func sshCommand(configured: String?) -> String {
        let base = configured?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return (base.isEmpty ? "ssh" : base) + " -o BatchMode=yes"
    }
}

/// A merge, rebase or cherry-pick Git stopped in the middle of, usually on a conflict.
public enum GitOperation: Equatable, Sendable {
    case merge, rebase, cherryPick

    /// Asks Git where its state files live, as four lines in this order.
    public static let probeArguments = ["rev-parse", "--git-path", "MERGE_HEAD", "--git-path", "rebase-merge",
                                        "--git-path", "rebase-apply", "--git-path", "CHERRY_PICK_HEAD"]

    /// The operation in progress, given the probe's paths and whether each exists.
    public static func inProgress(paths: [String], exists: (String) -> Bool) -> GitOperation? {
        guard paths.count >= 3 else { return nil }
        if exists(paths[1]) || exists(paths[2]) { return .rebase }
        if exists(paths[0]) { return .merge }
        if paths.count >= 4, exists(paths[3]) { return .cherryPick }
        return nil
    }

    public var abortArguments: [String] {
        switch self {
        case .merge: ["merge", "--abort"]
        case .rebase: ["rebase", "--abort"]
        case .cherryPick: ["cherry-pick", "--abort"]
        }
    }

    /// Rebase and cherry-pick continue by command; a merge concludes with an ordinary commit.
    public var continueArguments: [String]? {
        switch self {
        case .rebase: ["rebase", "--continue"]
        case .cherryPick: ["cherry-pick", "--continue"]
        case .merge: nil
        }
    }

    /// `MERGE_MSG` without Git's comment lines, since Pre commits with `--cleanup=whitespace`.
    public static func mergeMessage(_ text: String) -> String {
        text.split(separator: "\n", omittingEmptySubsequences: false)
            .filter { !$0.hasPrefix("#") }
            .joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
