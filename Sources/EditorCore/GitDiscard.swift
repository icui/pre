import Foundation

/// Confirming worktree discards (`GitService.discard`). Tracked files go back to their staged (index) content, so
/// staged changes survive; untracked files are moved to the Trash rather than deleted.
public enum GitDiscard {
    /// Untracked files, which have nothing to restore and go to the Trash instead.
    public static func untracked(_ changes: [GitChange]) -> [String] {
        changes.filter(isUntracked).map(\.path)
    }

    private static func isUntracked(_ change: GitChange) -> Bool { change.worktree == "?" }

    public struct Prompt: Equatable, Sendable {
        public let message: String
        public let information: String
        public let confirmTitle: String

        public init(message: String, information: String, confirmTitle: String) {
            self.message = message
            self.information = information
            self.confirmTitle = confirmTitle
        }
    }

    /// The confirmation text for discarding these changes, or nil when there is nothing to discard.
    /// `hosts` names those whose synced copies the discard also reaches, and `movable` the one
    /// among them that Move to would keep the edits on.
    public static func prompt(for changes: [GitChange], syncedTo hosts: [String] = [], movable: String? = nil) -> Prompt? {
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
        if !hosts.isEmpty { information.append(syncNote(hosts)) }
        // Staged files can't be moved to a host.
        if let movable, !keepsStaged { information.append("To keep the edits on \(movable), use Move to \(movable) instead.") }
        let message = all.count == 1
            ? (untracked.isEmpty ? "Discard changes to “\(name)”?" : "Move “\(name)” to the Trash?")
            : "Discard changes to \(all.count) files?"
        let confirm = all.count == 1 && !untracked.isEmpty ? "Move to Trash" : "Discard"
        return Prompt(message: message, information: information.joined(separator: " "), confirmTitle: confirm)
    }

    private static func syncNote(_ hosts: [String]) -> String {
        "The next sync also discards this on \(hosts.formatted(.list(type: .and)))."
    }

    public static func hunkPrompt(file: String, syncedTo hosts: [String] = []) -> Prompt {
        Prompt(message: "Discard this change to “\((file as NSString).lastPathComponent)”?",
               information: "The hunk’s unstaged edits will be removed from the file. Staged changes are kept."
                   + (hosts.isEmpty ? "" : " " + syncNote(hosts)),
               confirmTitle: "Discard")
    }
}

/// Confirmation text both apps show before other Git actions that can lose work.
public enum GitPrompts {
    public static func abort(_ operation: GitOperation) -> GitDiscard.Prompt {
        let name = switch operation {
        case .merge: "merge"
        case .rebase: "rebase"
        case .cherryPick: "cherry-pick"
        }
        return .init(message: "Abort the \(name)?",
                     information: "The branch goes back to where it was before, and conflict resolutions are lost.",
                     confirmTitle: "Abort")
    }

    /// `unmerged` is the second question, after Git refused because commits would be lost.
    public static func deleteBranch(_ name: String, unmerged: Bool) -> GitDiscard.Prompt {
        unmerged
            ? .init(message: "“\(name)” has commits that aren’t merged.",
                    information: "Deleting it anyway can lose those commits.", confirmTitle: "Delete Anyway")
            : .init(message: "Delete branch “\(name)”?",
                    information: "Git deletes it only if its commits are merged into the current branch or its upstream.",
                    confirmTitle: "Delete")
    }

    public static func takeConflictSide(_ change: GitChange, _ choice: GitConflictChoice) -> GitDiscard.Prompt {
        let name = choice == .ours ? "Ours" : "Theirs"
        let deleted = (choice == .ours ? change.index : change.worktree) == "D"
        return .init(message: deleted ? "Resolve by deleting this file?" : "Replace the working file with \(name)?",
                     information: change.path, confirmTitle: "Take \(name)")
    }

    /// Conflicted files about to be staged with marker lines still in them.
    public static func markResolved(_ paths: [String]) -> GitDiscard.Prompt {
        .init(message: "Stage files with remaining conflict markers?",
              information: paths.joined(separator: "\n"), confirmTitle: "Mark Resolved")
    }

    public static func revertTo(_ hash: String) -> GitDiscard.Prompt {
        .init(message: "Revert to \(hash.prefix(7))?",
              information: "Every file this commit has is restored to its version there, replacing uncommitted changes and any untracked or ignored file at the same path. Other untracked and ignored files stay.",
              confirmTitle: "Revert")
    }
}
