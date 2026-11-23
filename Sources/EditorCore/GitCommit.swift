import Foundation

/// Committing what is staged. The message goes through stdin (`-F -`), so it can be any
/// length, span lines or begin with a dash. Run with `--literal-pathspecs`.
public enum GitCommit {
    public static let arguments = ["commit", "--quiet", "--cleanup=whitespace", "-F", "-"]

    public static func message(_ text: String) -> Data {
        Data(text.utf8)
    }

    /// Why Commit is unavailable, or nil when it can run.
    public static func blocker(message: String, status: GitStatus) -> String? {
        if status.changes.contains(where: \.conflicted) { return "Resolve conflicts before committing." }
        if !status.changes.contains(where: { !$0.conflicted && $0.index != "." && $0.index != "?" }) {
            return "Stage changes to commit."
        }
        if isBlank(message) { return "Enter a commit message." }
        return nil
    }

    /// True when nothing is left once Git strips whitespace. `#` lines are kept, so a
    /// message like "#123 Fix" commits as typed.
    public static func isBlank(_ text: String) -> Bool {
        text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}
