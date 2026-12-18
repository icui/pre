/// Background Git reads must never prompt for credentials or refresh the index.
public enum GitRead {
    public static let environment = [
        "GIT_TERMINAL_PROMPT": "0", "GIT_OPTIONAL_LOCKS": "0", "LC_ALL": "C"
    ]

    public static func arguments(_ args: [String]) -> [String] {
        ["--literal-pathspecs", "--no-pager"] + args
    }
}
