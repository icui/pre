import Foundation

/// Git arguments that move a changed file between the worktree and the index. Paths are
/// repository-relative and always follow `--`; run them with `--literal-pathspecs`.
public enum GitIndexCommand {
    /// Stages the whole file as it is on disk, including deletions and untracked files.
    /// For a conflicted file this marks it resolved, as `git add` does.
    public static func stage(_ change: GitChange) -> [String] {
        ["add", "--all", "--"] + paths(change, side: change.worktree)
    }

    /// Unstages the whole file, leaving the worktree untouched. Before the first commit there
    /// is no HEAD to restore from, so the file is removed from the index instead.
    public static func unstage(_ change: GitChange, hasHead: Bool) -> [String] {
        let paths = paths(change, side: change.index)
        return hasHead
            ? ["restore", "--staged", "--"] + paths
            : ["rm", "--cached", "--quiet", "-r", "--"] + paths
    }

    /// Stages several files with one command.
    public static func stage(_ changes: [GitChange]) -> [String] {
        ["add", "--all", "--"] + changes.flatMap { paths($0, side: $0.worktree) }
    }

    /// Unstages several files with one command.
    public static func unstage(_ changes: [GitChange], hasHead: Bool) -> [String] {
        let paths = changes.flatMap { paths($0, side: $0.index) }
        return hasHead
            ? ["restore", "--staged", "--"] + paths
            : ["rm", "--cached", "--quiet", "-r", "--"] + paths
    }

    /// A rename on this side needs its source path too, so both halves move together.
    private static func paths(_ change: GitChange, side: Character) -> [String] {
        guard side == "R", let original = change.original else { return [change.path] }
        return [original, change.path]
    }
}
