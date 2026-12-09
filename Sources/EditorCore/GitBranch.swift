import Foundation

/// Listing, creating, switching, merging and cherry-picking local branches. Run with `--literal-pathspecs`.
public enum GitBranch {
    /// Lists local branch names, NUL-terminated so any name parses. `lstrip=2` rather than
    /// `short`, which turns a branch into `heads/x` when a tag shares its name.
    public static let listArguments = ["for-each-ref", "--format=%(refname:lstrip=2)%00", "refs/heads/"]

    /// Branch names from `listArguments` output, sorted as Git lists them.
    public static func names(_ output: Data) -> [String] {
        output.split(separator: 0).compactMap { record in
            let name = String(decoding: record, as: UTF8.self).trimmingCharacters(in: .newlines)
            return name.isEmpty ? nil : name
        }
    }

    /// Switches to an existing local branch. `--` keeps the name from being read as an option.
    public static func switchArguments(_ name: String) -> [String] {
        ["switch", "--no-guess", "--", name]
    }

    /// Creates a branch at `startPoint` (HEAD when nil) and switches to it, carrying local
    /// changes along. Returns nil for an empty name, or a name or start point Git would read as an option.
    public static func createArguments(_ name: String, startPoint: String? = nil) -> [String]? {
        let name = name.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty, !name.hasPrefix("-") else { return nil }
        guard let start = startPoint?.trimmingCharacters(in: .whitespaces), !start.isEmpty else {
            return ["switch", "--create", name]
        }
        guard !start.hasPrefix("-") else { return nil }
        return ["switch", "--create", name, start]
    }

    /// Merges `name` into the current branch without launching an editor.
    /// Returns nil for an empty name or one Git would read as an option.
    public static func mergeArguments(_ name: String) -> [String]? {
        let name = name.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty, !name.hasPrefix("-") else { return nil }
        return ["merge", "--no-edit", name]
    }

    /// Cherry-picks a commit or branch tip onto the current branch.
    /// Returns nil for an empty ref or one Git would read as an option.
    public static func cherryPickArguments(_ ref: String) -> [String]? {
        let ref = ref.trimmingCharacters(in: .whitespaces)
        guard !ref.isEmpty, !ref.hasPrefix("-") else { return nil }
        return ["cherry-pick", ref]
    }

    /// `git branch -d`, which refuses a branch whose commits aren't merged into HEAD or its
    /// upstream. `force` uses `-D`, only after the user confirms a second time.
    public static func deleteArguments(_ name: String, force: Bool = false) -> [String] {
        ["branch", force ? "-D" : "-d", "--", name]
    }

    /// Whether `git branch -d` failed only because the branch has unmerged commits
    /// (stderr read with `LC_ALL=C`).
    public static func failedAsUnmerged(_ stderr: String) -> Bool {
        stderr.contains("is not fully merged")
    }
}
