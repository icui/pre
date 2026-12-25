import Foundation

/// How much autonomy an agent has in a chat. Pre enforces it through each provider's own
/// permission flags and protocol settings, not by asking the model.
public enum AgentPermissionLevel: String, Codable, Hashable, Sendable, CaseIterable, Identifiable {
    /// Reads files and runs read-only inspection commands; asks before edits or other commands.
    case plan
    /// Reads files freely; asks before editing files or running commands.
    case ask
    /// Applies file edits automatically; asks before running commands.
    case acceptEdits
    /// Lets the provider decide which actions can run automatically.
    case auto
    /// Edits files and runs commands without asking, outside the workspace too.
    case fullAccess

    public var id: String { rawValue }

    /// Edits files without asking, so only one such run goes at a time per workspace (step 20e).
    public var writesWithoutAsking: Bool {
        switch self {
        case .plan, .ask: false
        case .acceptEdits, .auto, .fullAccess: true
        }
    }

    public var displayName: String {
        switch self {
        case .plan: "Plan"
        case .ask: "Ask"
        case .acceptEdits: "Accept Edits"
        case .auto: "Auto"
        case .fullAccess: "Full Access"
        }
    }

    public var shortName: String { displayName }

    public var symbolName: String {
        switch self {
        case .plan: "list.bullet.clipboard"
        case .ask: "hand.raised"
        case .acceptEdits: "pencil"
        case .auto: "bolt"
        case .fullAccess: "exclamationmark.shield"
        }
    }

    public var summary: String {
        switch self {
        case .plan: "Reads files and runs inspection commands; asks before anything else."
        case .ask: "Reads freely; asks before editing files or running commands."
        case .acceptEdits: "Applies file edits automatically; asks before running commands."
        case .auto: "Lets the provider decide which actions can run automatically."
        case .fullAccess: "Edits files and runs commands without asking, with no sandbox."
        }
    }

    /// `summary` as it applies on `provider`. Codex has no level that accepts edits but asks
    /// before commands: Accept Edits maps to `on-request`, which runs sandboxed commands freely.
    public func summary(on provider: ChatProvider, codexSandbox: CodexSandboxMode = .workspaceWrite) -> String {
        if self == .auto {
            switch provider {
            case .codex:
                switch codexSandbox {
                case .dangerFullAccess: return "Full Access allows edits outside the workspace and commands without approval."
                case .workspaceWrite: return "Runs commands and can edit workspace files without approval."
                case .readOnly: return "Runs commands without approval under the read-only sandbox."
                }
            case .claude: return "Claude decides which actions are safe to run without asking."
            case .antigravity: return "Approves edits and safe commands automatically. Asks before irreversible actions."
            default: return summary
            }
        }
        if self == .fullAccess {
            switch provider {
            case .codex: return "Runs commands and edits anywhere without approval, with no sandbox."
            case .claude: return "Runs every action without asking, except what your Claude settings deny."
            case .antigravity: return "Auto mode, and Pre allows every action Antigravity asks about."
            default: return summary
            }
        }
        if self == .acceptEdits, provider == .codex {
            return "Applies file edits and runs commands inside the sandbox without asking; asks only to go outside it."
        }
        return summary
    }

    public var isPlan: Bool { self == .plan }
}

/// Translates Pre's unified `AgentPermissionLevel` into each provider's native flags,
/// approval policies, and sandboxes.
public enum AgentPermissionManager {
    /// Tools a Plan-level Claude turn disables on top of plan mode, so file edits stay off
    /// while read-only `Bash` commands can run (and other commands prompt for approval).
    public static let claudePlanDisallowedTools = ["Edit", "Write", "NotebookEdit", "ExitPlanMode"]

    /// Claude Code `--permission-mode` for `level`.
    public static func claudeMode(for level: AgentPermissionLevel) -> ClaudePermissionMode {
        switch level {
        case .plan: .plan
        case .ask: .manual
        case .acceptEdits: .acceptEdits
        case .auto: .auto
        case .fullAccess: .bypassPermissions
        }
    }

    /// Claude Code `--disallowedTools` for `level`.
    public static func claudeDisallowedTools(for level: AgentPermissionLevel) -> [String] {
        level.isPlan ? claudePlanDisallowedTools : []
    }

    /// Codex sandbox mode for `level`, bounded by the configured `agent.codex.sandbox` ceiling.
    public static func codexSandbox(for level: AgentPermissionLevel, configured: CodexSandboxMode) -> CodexSandboxMode {
        switch level {
        case .plan: .readOnly
        case .fullAccess: .dangerFullAccess
        default: configured
        }
    }

    /// Codex `approvalPolicy` for `level`.
    /// `.plan` uses `on-request` under the `read-only` sandbox so safe in-sandbox commands
    /// run without asking, while edits or sandbox escalations prompt the user.
    public static func codexApprovalPolicy(for level: AgentPermissionLevel) -> CodexApprovalPolicy {
        switch level {
        case .plan, .acceptEdits: .onRequest
        case .ask: .untrusted
        case .auto, .fullAccess: .never
        }
    }

    /// Antigravity ACP `mode` config value for `level`. agy 1.5.18 has no full-access mode, so
    /// Full Access runs in `auto` and Pre allows every permission request itself.
    public static func antigravityMode(for level: AgentPermissionLevel) -> String {
        switch level {
        case .plan: "plan"
        case .ask: "default"
        case .acceptEdits: "accept-edits"
        case .auto, .fullAccess: "auto"
        }
    }
}

/// Conservative classifier for shell commands that can run without prompting at the Plan level
/// on providers without an OS-level read-only sandbox (Claude Code and Antigravity).
/// Anything unrecognized, ambiguous, or containing shell writes/substitutions returns `false`
/// so Pre prompts the user instead of auto-allowing.
public enum ReadOnlyCommandPolicy {
    /// Returns true only when `command` is composed entirely of known read-only inspection
    /// commands with no output redirections (other than `2>/dev/null` or `2>&1`), no `$`
    /// expansions outside single quotes (so `${X:--delete}` or `$'-delete'` can't smuggle in a
    /// flag the checks below would reject), and no subshells.
    public static func isReadOnlyCommand(_ command: String) -> Bool {
        let trimmed = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains("\n"), !trimmed.contains("\r") else { return false }
        guard let segments = tokenizeSegments(trimmed), !segments.isEmpty else { return false }
        return segments.allSatisfy(isReadOnlySegment)
    }

    // MARK: Tokenization

    private static func tokenizeSegments(_ command: String) -> [[String]]? {
        var segments: [[String]] = []
        var currentSegment: [String] = []
        var currentToken = ""
        var hasToken = false
        var quote: Character? = nil

        let chars = Array(command)
        var i = 0

        func flushToken() {
            if hasToken {
                currentSegment.append(currentToken)
                currentToken = ""
                hasToken = false
            }
        }

        func flushSegment() -> Bool {
            flushToken()
            guard !currentSegment.isEmpty else { return false }
            segments.append(currentSegment)
            currentSegment = []
            return true
        }

        while i < chars.count {
            let c = chars[i]
            let next: Character? = (i + 1 < chars.count) ? chars[i + 1] : nil

            if let activeQuote = quote {
                if activeQuote == "'" {
                    if c == "'" {
                        quote = nil
                    } else {
                        currentToken.append(c)
                    }
                    i += 1
                    continue
                }
                // Double quotes: reject every expansion (`$…` or backticks).
                if c == "\\" {
                    guard let escaped = next else { return nil }
                    currentToken.append(escaped)
                    i += 2
                    continue
                }
                if c == "`" || c == "$" {
                    return nil
                }
                if c == "\"" {
                    quote = nil
                } else {
                    currentToken.append(c)
                }
                i += 1
                continue
            }

            // Outside quotes
            if c == "\\" {
                guard let escaped = next else { return nil }
                currentToken.append(escaped)
                hasToken = true
                i += 2
                continue
            }
            if c == "'" || c == "\"" {
                quote = c
                hasToken = true
                i += 1
                continue
            }
            if c == " " || c == "\t" {
                flushToken()
                i += 1
                continue
            }
            // Reject expansions, command substitution, subshells, brace groups, input redirection/heredocs.
            if c == "`" || c == "$" || c == "(" || c == ")" || c == "{" || c == "}" || c == "<" {
                return nil
            }
            // Segment separators: `&&`, `||`, `|`, `;`
            if c == ";" {
                guard flushSegment() else { return nil }
                i += 1
                continue
            }
            if c == "|" {
                guard flushSegment() else { return nil }
                i += (next == "|") ? 2 : 1
                continue
            }
            if c == "&" {
                if next == "&" {
                    guard flushSegment() else { return nil }
                    i += 2
                    continue
                }
                return nil
            }
            // Allow only `2>&1` and `2>/dev/null` redirections; reject all other `>`.
            if c == ">" {
                if hasToken, currentToken == "2" {
                    let rest = String(chars[(i + 1)...])
                    if rest.hasPrefix("&1") && (rest.count == 2 || isDelimiter(chars[i + 3])) {
                        currentToken = ""
                        hasToken = false
                        i += 3
                        continue
                    }
                    if rest.hasPrefix("/dev/null") && (rest.count == 9 || isDelimiter(chars[i + 10])) {
                        currentToken = ""
                        hasToken = false
                        i += 10
                        continue
                    }
                }
                return nil
            }

            currentToken.append(c)
            hasToken = true
            i += 1
        }

        guard quote == nil else { return nil }
        guard flushSegment() else { return nil }
        return segments
    }

    private static func isDelimiter(_ c: Character) -> Bool {
        c == " " || c == "\t" || c == ";" || c == "|" || c == "&"
    }

    // MARK: Command allowlist

    private static let safeEnvVars: Set<String> = [
        "LC_ALL", "LANG", "TZ", "NO_COLOR", "CLICOLOR", "CLICOLOR_FORCE", "TERM",
    ]

    /// Commands that can't write files or run other programs whatever their arguments.
    /// Keep this short: every entry is a place where a write could slip through unasked.
    private static let alwaysReadOnlyCommands: Set<String> = [
        "cd", "ls", "pwd", "stat", "du", "df",
        "realpath", "readlink", "dirname", "basename",
        "cat", "head", "tail", "nl", "wc", "cut", "tr", "comm", "diff", "cmp",
        "grep", "egrep", "fgrep", "jq",
        "which", "whereis", "type", "uname", "whoami", "date",
        "echo", "printf", "true", "false", "test", "[",
    ]

    private static func isReadOnlySegment(_ rawTokens: [String]) -> Bool {
        var index = 0
        while index < rawTokens.count, isSafeEnvAssignment(rawTokens[index]) {
            index += 1
        }
        guard index < rawTokens.count else { return false }
        // Bare names only: `./tools/cat` or `vendor/bin/git` would run a program from the repo.
        let executable = rawTokens[index]
        guard !executable.contains("/") else { return false }
        let args = Array(rawTokens[(index + 1)...])

        if alwaysReadOnlyCommands.contains(executable) { return true }

        switch executable {
        case "rg":
            return !args.contains { $0 == "--pre" || $0.hasPrefix("--pre=") }
        case "fd":
            return !args.contains {
                $0 == "-x" || $0 == "--exec" || $0 == "-X" || $0 == "--exec-batch"
                    || $0.hasPrefix("--exec=") || $0.hasPrefix("--exec-batch=")
            }
        case "sort":
            // `-o` may sit in a cluster (`-uo out`); `--compress-program` runs a program.
            return !args.contains {
                ($0.hasPrefix("-") && !$0.hasPrefix("--") && $0.contains("o"))
                    || $0.hasPrefix("--output") || $0.hasPrefix("--compress-program")
            }
        case "find":
            let forbidden: Set<String> = ["-exec", "-execdir", "-ok", "-okdir", "-delete", "-fprint", "-fprint0", "-fprintf", "-fls"]
            return !args.contains { forbidden.contains($0) }
        case "sed":
            return isReadOnlySed(args)
        case "git":
            return isReadOnlyGit(args)
        case "gh":
            return isReadOnlyGH(args)
        default:
            return false
        }
    }

    private static func isSafeEnvAssignment(_ token: String) -> Bool {
        guard let eq = token.firstIndex(of: "="), eq != token.startIndex else { return false }
        let name = String(token[..<eq])
        let value = String(token[token.index(after: eq)...])
        if safeEnvVars.contains(name) { return true }
        if (name == "GIT_PAGER" || name == "PAGER") && value == "cat" { return true }
        return false
    }

    /// Allows only `sed -n '<range>p' <file...>` (printing line ranges). Any other option after
    /// the script (`-i`, `-e 'w out'`, `-f`) is rejected.
    private static func isReadOnlySed(_ args: [String]) -> Bool {
        guard args.first == "-n", args.count >= 2, !args.dropFirst().contains(where: { $0.hasPrefix("-") }) else { return false }
        let script = args[1]
        guard !script.isEmpty, script.last == "p" else { return false }
        let allowedChars = CharacterSet(charactersIn: "0123456789$,; p")
        return script.unicodeScalars.allSatisfy { allowedChars.contains($0) }
    }

    private static let gitReadOnlySubcommands: Set<String> = [
        "status", "diff", "log", "show", "blame", "annotate", "shortlog",
        "rev-parse", "rev-list", "merge-base", "describe", "ls-files", "ls-tree",
        "cat-file", "diff-tree", "diff-index", "diff-files", "name-rev",
        "for-each-ref", "show-ref", "grep", "count-objects",
        "check-ignore", "check-attr", "version", "help",
    ]

    private static func isReadOnlyGit(_ args: [String]) -> Bool {
        var i = 0
        while i < args.count {
            let arg = args[i]
            if arg == "--no-pager" || arg == "-P" || arg == "--bare" || arg == "--no-optional-locks"
                || arg == "--literal-pathspecs" || arg == "--glob-pathspecs"
                || arg == "--noglob-pathspecs" || arg == "--icase-pathspecs"
                || arg.hasPrefix("--git-dir=") || arg.hasPrefix("--work-tree=") {
                i += 1
                continue
            }
            if arg == "-C" || arg == "--git-dir" || arg == "--work-tree" {
                i += 2
                continue
            }
            break
        }
        guard i < args.count else { return false }
        let sub = args[i]
        let rest = Array(args[(i + 1)...])

        // Several commands, including stash list and show, accept diff/log options.
        // Check these before any subcommand can approve a write or an external program.
        if rest.contains(where: { $0 == "--ext-diff" || $0 == "--output" || $0.hasPrefix("--output=") }) {
            return false
        }
        if gitReadOnlySubcommands.contains(sub) {
            return sub != "grep" || !rest.contains { $0.hasPrefix("-O") || $0.hasPrefix("--open-files-in-pager") }
        }
        // Git groups short options (`-qd` = `-q -d`), so the denylists below only see a flag
        // that stands alone. Branch and tag accept no groups besides `-vv` and `-n<lines>`.
        let hasShortGroup = rest.contains { arg in
            arg.hasPrefix("-") && !arg.hasPrefix("--") && arg.count > 2 && arg != "-vv"
                && !(arg.hasPrefix("-n") && arg.dropFirst(2).allSatisfy(\.isNumber))
        }
        switch sub {
        case "branch":
            if hasShortGroup { return false }
            let mutating: Set<String> = [
                "-d", "-D", "-m", "-M", "-c", "-C", "-f", "--force",
                "--delete", "--move", "--copy", "--set-upstream-to", "--unset-upstream", "--edit-description",
            ]
            if rest.contains(where: { mutating.contains($0) || $0.hasPrefix("--set-upstream-to=") }) { return false }
            // Options alone list branches; a name creates one unless an option forces list mode.
            if rest.allSatisfy({ $0.hasPrefix("-") }) { return true }
            let listing: Set<String> = ["-l", "--list", "--contains", "--merged", "--no-merged"]
            return rest.contains { listing.contains($0) || $0.hasPrefix("--contains=") || $0.hasPrefix("--merged=") || $0.hasPrefix("--no-merged=") }
        case "tag":
            if hasShortGroup { return false }
            let mutating: Set<String> = ["-d", "--delete", "-f", "--force", "-a", "--annotate", "-s", "--sign", "-u", "-m", "-F"]
            if rest.contains(where: { mutating.contains($0) }) { return false }
            if rest.isEmpty { return true }
            let listing: Set<String> = ["-l", "--list", "-n", "--contains", "--merged", "--no-merged"]
            return rest.contains { listing.contains($0) || $0.hasPrefix("-n") }
        case "remote":
            // `-v` is a global option of `git remote`; look past it to the subcommand
            // (`git remote -v rename a b` renames).
            let operation = rest.first { $0 != "-v" && $0 != "--verbose" }
            return operation == nil || operation == "show" || operation == "get-url"
        case "symbolic-ref":
            // Read form only: recognized read options and one ref name. Anything else (`-d`,
            // `-qd`, `-m`, a second name) deletes or rewrites the ref.
            let readOptions: Set<String> = ["-q", "--quiet", "--short", "--no-short", "--recurse", "--no-recurse"]
            let options = rest.filter { $0.hasPrefix("-") }
            return options.allSatisfy { readOptions.contains($0) } && rest.count - options.count == 1
        case "stash":
            return rest.first == "list" || rest.first == "show"
        case "config":
            let mutating: Set<String> = ["--unset", "--unset-all", "--replace-all", "--add", "--edit", "-e", "--remove-section", "--rename-section"]
            if rest.contains(where: { mutating.contains($0) }) { return false }
            // `--show-origin` only modifies a read; with a key and value alone it still sets it.
            let reading: Set<String> = ["--get", "--get-all", "--list", "-l"]
            return rest.contains { reading.contains($0) }
        default:
            return false
        }
    }

    private static func isReadOnlyGH(_ args: [String]) -> Bool {
        guard let first = args.first else { return false }
        if first == "status" { return true }
        guard args.count >= 2 else { return false }
        let second = args[1]
        switch first {
        case "pr": return ["view", "list", "diff", "status", "checks"].contains(second)
        case "issue": return ["view", "list", "status"].contains(second)
        case "repo": return ["view", "list"].contains(second)
        case "run": return ["list", "view"].contains(second)
        // `--show-token` / `-t` prints the token into the agent's tool output.
        case "auth": return second == "status" && !args.contains { ($0.hasPrefix("-") && !$0.hasPrefix("--") && $0.contains("t")) || $0.hasPrefix("--show-token") }
        default: return false
        }
    }
}
