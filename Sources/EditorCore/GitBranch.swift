import Foundation

/// Listing local branches for the branch menu. Writes go through `GitService`.
public enum GitBranch {
    /// Local base for `name`, initially the branch it was created from in Pre. Git itself doesn't record it, and deletes this with the branch.
    public static func baseKey(_ name: String) -> String { "branch.\(name).pre-base" }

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
}
