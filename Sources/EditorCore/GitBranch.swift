import Foundation

/// Listing, creating and switching local branches. Run with `--literal-pathspecs`.
public enum GitBranch {
    /// Lists local branch names, NUL-terminated so any name parses.
    public static let listArguments = ["for-each-ref", "--format=%(refname:short)%00", "refs/heads/"]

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

    /// Creates a branch at HEAD and switches to it, carrying local changes along.
    /// Returns nil for an empty name or one Git would read as an option.
    public static func createArguments(_ name: String) -> [String]? {
        let name = name.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty, !name.hasPrefix("-") else { return nil }
        return ["switch", "--create", name]
    }
}
