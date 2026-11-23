import Foundation

/// Throwing away worktree edits. Tracked files go back to their staged (index) content, so
/// staged changes survive; untracked files are moved to the Trash rather than deleted.
public enum GitDiscard {
    /// Restores tracked files' worktree from the index. Run with `--literal-pathspecs`.
    public static func restore(_ changes: [GitChange]) -> [String]? {
        let paths = changes.filter { !isUntracked($0) && !$0.conflicted && $0.worktree != "." }
            .flatMap { change in
                change.worktree == "R" ? [change.original, change.path].compactMap { $0 } : [change.path]
            }
        return paths.isEmpty ? nil : ["restore", "--worktree", "--"] + paths
    }

    /// Untracked files, which have nothing to restore and go to the Trash instead.
    public static func untracked(_ changes: [GitChange]) -> [String] {
        changes.filter(isUntracked).map(\.path)
    }

    /// Reverses one unstaged hunk in the worktree: `git apply -R -` with the hunk patch.
    public static let hunkArguments = ["apply", "-R", "--whitespace=nowarn", "-"]

    private static func isUntracked(_ change: GitChange) -> Bool { change.worktree == "?" }

    public struct Prompt: Equatable, Sendable {
        public let message: String
        public let information: String
        public let confirmTitle: String
    }

    /// The confirmation text for discarding these changes, or nil when there is nothing to discard.
    public static func prompt(for changes: [GitChange]) -> Prompt? {
        let tracked = changes.filter { !isUntracked($0) && !$0.conflicted && $0.worktree != "." }
        let untracked = changes.filter(isUntracked)
        let all = tracked + untracked
        guard !all.isEmpty else { return nil }
        let name = (all[0].path as NSString).lastPathComponent
        let keepsStaged = tracked.contains { $0.index != "." }
        var information: [String] = []
        if !tracked.isEmpty {
            information.append(keepsStaged
                ? "Unstaged edits will be lost. Staged changes are kept."
                : "Unstaged edits will be lost. This can’t be undone.")
        }
        if !untracked.isEmpty {
            information.append(untracked.count == 1 && all.count == 1
                ? "The file is untracked and will be moved to the Trash."
                : "Untracked files will be moved to the Trash.")
        }
        let message = all.count == 1
            ? (untracked.isEmpty ? "Discard changes to “\(name)”?" : "Move “\(name)” to the Trash?")
            : "Discard changes to \(all.count) files?"
        let confirm = all.count == 1 && !untracked.isEmpty ? "Move to Trash" : "Discard"
        return Prompt(message: message, information: information.joined(separator: " "), confirmTitle: confirm)
    }

    public static func hunkPrompt(file: String) -> Prompt {
        Prompt(message: "Discard this change to “\((file as NSString).lastPathComponent)”?",
               information: "The hunk’s unstaged edits will be removed from the file. Staged changes are kept.",
               confirmTitle: "Discard")
    }
}
