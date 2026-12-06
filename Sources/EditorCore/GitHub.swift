import Foundation

/// A GitHub repository named by one of the window's Git remotes.
public struct GitHubRepository: Equatable, Hashable, Sendable {
    /// The remote this repository came from (`origin`).
    public let remote: String
    public let host: String
    public let owner: String
    public let name: String

    public init(remote: String, host: String, owner: String, name: String) {
        self.remote = remote
        self.host = host
        self.owner = owner
        self.name = name
    }

    /// Parses `git@github.com:o/r.git`, `ssh://git@github.com/o/r`, `https://github.com/o/r.git`
    /// and the like. Returns nil for hosts that aren't GitHub (github.com, `*.ghe.com`, or a
    /// GitHub Enterprise host with "github" in its name).
    public init?(remote: String, url rawURL: String) {
        let url = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
        var host: String
        var path: String
        if let parsed = URL(string: url), let scheme = parsed.scheme, ["https", "http", "ssh", "git"].contains(scheme),
           let parsedHost = parsed.host() {
            host = parsedHost
            path = parsed.path()
        } else if let colon = url.firstIndex(of: ":"), !url.contains("://") {
            // scp-like syntax: [user@]host:owner/repo.git
            let hostPart = url[..<colon]
            host = String(hostPart.split(separator: "@").last ?? "")
            path = String(url[url.index(after: colon)...])
        } else {
            return nil
        }
        host = host.lowercased()
        if host == "ssh.github.com" || host == "www.github.com" { host = "github.com" }
        // An SSH config alias such as `github-work` stands for github.com.
        if !host.contains("."), host.contains("github") { host = "github.com" }
        guard host == "github.com" || host.hasSuffix(".ghe.com") || host.contains("github") else { return nil }
        let parts = path.split(separator: "/").map(String.init)
        guard parts.count >= 2 else { return nil }
        var name = parts[parts.count - 1]
        if name.hasSuffix(".git") { name.removeLast(4) }
        let owner = parts[parts.count - 2]
        guard !owner.isEmpty, !name.isEmpty else { return nil }
        self.init(remote: remote, host: host, owner: owner, name: name)
    }

    /// The `--repo` value gh accepts: `HOST/OWNER/REPO`.
    public var ghRepository: String { "\(host)/\(owner)/\(name)" }

    public var webURL: URL { URL(string: "https://\(host)/\(Self.escape(owner))/\(Self.escape(name))")! }

    public func commitURL(_ sha: String) -> URL {
        webURL.appending(path: "commit").appending(path: sha)
    }

    /// A file at `ref` (a branch or commit), optionally at one line.
    public func fileURL(ref: String, path: String, line: Int? = nil) -> URL {
        var url = webURL.appending(path: "blob").appending(path: ref)
        for component in path.split(separator: "/") { url = url.appending(path: String(component)) }
        guard let line, line > 0, var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url }
        components.fragment = "L\(line)"
        return components.url ?? url
    }

    private static func escape(_ text: String) -> String {
        text.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.subtracting(CharacterSet(charactersIn: "/"))) ?? text
    }

    /// The remote whose GitHub state Pre shows: the current branch's upstream remote, else the
    /// one a branch would be published to (`origin`, or the only remote).
    public static func selectedRemote(upstream: String, remotes: [String]) -> String? {
        if !upstream.isEmpty,
           let remote = remotes.filter({ upstream.hasPrefix($0 + "/") }).max(by: { $0.count < $1.count }) {
            return remote
        }
        return GitRemote.publishRemote(remotes)
    }

    /// The default branch from `git symbolic-ref --short refs/remotes/<remote>/HEAD`.
    public func defaultBranch(symbolicRef output: String) -> String? {
        let ref = output.trimmingCharacters(in: .whitespacesAndNewlines)
        guard ref.hasPrefix(remote + "/") else { return nil }
        let branch = String(ref.dropFirst(remote.count + 1))
        return branch.isEmpty ? nil : branch
    }
}

/// Whether gh can be used for the selected remote's host.
public enum GitHubAccess: Equatable, Sendable {
    case missing
    case signedOut(String)
    case signedIn(account: String?)

    /// `gh auth status --hostname <host> --active`, which exits 0 only when signed in.
    public static func statusArguments(host: String) -> [String] {
        ["auth", "status", "--hostname", host, "--active"]
    }

    public static func parse(outcome: ProcessOutcome, stdout: String, stderr: String) -> GitHubAccess {
        if case .failedToLaunch = outcome { return .missing }
        guard outcome.isSuccess else {
            let message = [stderr, stdout].map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .first { !$0.isEmpty }
            return .signedOut(message ?? "Not signed in to GitHub.")
        }
        // "  ✓ Logged in to github.com account octocat (keyring)"
        let account = (stdout + "\n" + stderr).split(whereSeparator: \.isNewline).lazy.compactMap { line -> String? in
            guard let range = line.range(of: " account ") else { return nil }
            return line[range.upperBound...].split(separator: " ").first.map(String.init)
        }.first
        return .signedIn(account: account)
    }
}

/// Combined state of a pull request's checks (`statusCheckRollup`).
public struct GitHubChecks: Equatable, Sendable {
    public var passed = 0
    public var failed = 0
    public var pending = 0
    public var skipped = 0

    public init(passed: Int = 0, failed: Int = 0, pending: Int = 0, skipped: Int = 0) {
        self.passed = passed
        self.failed = failed
        self.pending = pending
        self.skipped = skipped
    }

    public enum State: Equatable, Sendable { case none, passing, pending, failing }

    public var total: Int { passed + failed + pending + skipped }

    public var state: State {
        if failed > 0 { return .failing }
        if pending > 0 { return .pending }
        if passed + skipped > 0 { return .passing }
        return .none
    }

    public var summary: String {
        switch state {
        case .none: "No checks"
        case .failing: "\(failed) of \(total) checks failed"
        case .pending: "\(pending) of \(total) checks running"
        case .passing: "All \(total) checks passed"
        }
    }

    /// Counts check runs (`status`, `conclusion`) and commit statuses (`state`).
    mutating func add(status: String?, conclusion: String?, state: String?) {
        if let state {
            switch state.uppercased() {
            case "SUCCESS": passed += 1
            case "FAILURE", "ERROR": failed += 1
            default: pending += 1
            }
            return
        }
        guard status?.uppercased() == "COMPLETED" else { pending += 1; return }
        switch conclusion?.uppercased() ?? "" {
        case "SUCCESS": passed += 1
        case "NEUTRAL", "SKIPPED", "STALE": skipped += 1
        default: failed += 1 // FAILURE, TIMED_OUT, CANCELLED, ACTION_REQUIRED, STARTUP_FAILURE
        }
    }
}

/// The current branch's pull request, from `gh pr list --json`.
public struct GitHubPullRequest: Equatable, Sendable {
    public enum State: String, Equatable, Sendable { case open = "OPEN", closed = "CLOSED", merged = "MERGED" }

    public let number: Int
    public let title: String
    public let state: State
    public let isDraft: Bool
    public let url: URL
    public let headRefName: String
    public let baseRefName: String
    public let checks: GitHubChecks

    public init(number: Int, title: String, state: State, isDraft: Bool, url: URL,
                headRefName: String, baseRefName: String, checks: GitHubChecks) {
        self.number = number
        self.title = title
        self.state = state
        self.isDraft = isDraft
        self.url = url
        self.headRefName = headRefName
        self.baseRefName = baseRefName
        self.checks = checks
    }

    public var stateTitle: String {
        switch state {
        case .open: isDraft ? "Draft" : "Open"
        case .closed: "Closed"
        case .merged: "Merged"
        }
    }

    public static let jsonFields = "number,title,state,isDraft,url,headRefName,headRepositoryOwner,baseRefName,statusCheckRollup"

    /// Lists the branch's pull requests in every state, newest first.
    public static func listArguments(repository: GitHubRepository, branch: String) -> [String] {
        ["pr", "list", "--repo", repository.ghRepository, "--head", branch, "--state", "all",
         "--limit", "10", "--json", jsonFields]
    }

    private struct Raw: Decodable {
        struct Owner: Decodable { let login: String }
        struct Check: Decodable {
            let status: String?
            let conclusion: String?
            let state: String?
        }
        let number: Int
        let title: String
        let state: String
        let isDraft: Bool?
        let url: String
        let headRefName: String?
        let headRepositoryOwner: Owner?
        let baseRefName: String?
        let statusCheckRollup: [Check]?
    }

    /// The branch's open pull request, else its most recent one; nil when it has none. `--head`
    /// matches the branch name in any fork, so only pull requests from `repository`'s owner count.
    public static func current(fromList data: Data, repository: GitHubRepository) throws -> GitHubPullRequest? {
        let raws = try JSONDecoder().decode([Raw].self, from: data)
        let prs: [GitHubPullRequest] = raws.compactMap { raw in
            guard raw.headRepositoryOwner?.login.lowercased() == repository.owner.lowercased(),
                  let state = State(rawValue: raw.state.uppercased()), let url = URL(string: raw.url) else { return nil }
            var checks = GitHubChecks()
            for check in raw.statusCheckRollup ?? [] {
                checks.add(status: check.status, conclusion: check.conclusion, state: check.state)
            }
            return GitHubPullRequest(number: raw.number, title: raw.title, state: state, isDraft: raw.isDraft ?? false,
                                     url: url, headRefName: raw.headRefName ?? "", baseRefName: raw.baseRefName ?? "",
                                     checks: checks)
        }
        return prs.first { $0.state == .open } ?? prs.first
    }
}

/// A pull request the user is about to create from the current branch.
public struct GitHubPullRequestDraft: Equatable, Sendable {
    public var title: String
    public var body: String
    public var base: String
    public var isDraft: Bool
    /// Who wrote the title or summary in place, such as "Claude Code (sonnet)"; nil when typed.
    public var draftedBy: String?

    public init(title: String = "", body: String = "", base: String = "", isDraft: Bool = false,
                draftedBy: String? = nil) {
        self.title = title
        self.body = body
        self.base = base
        self.isDraft = isDraft
        self.draftedBy = draftedBy
    }

    public var trimmedTitle: String { title.trimmingCharacters(in: .whitespacesAndNewlines) }
    public var trimmedBase: String { base.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// Why Create can't run yet, or nil.
    public func blocker(branch: String) -> String? {
        if branch.isEmpty || branch == "(detached)" { return "Switch to a branch to open a pull request." }
        if trimmedTitle.isEmpty { return "Enter a title." }
        if trimmedBase == branch { return "Choose a base branch other than “\(branch)”." }
        if trimmedBase.hasPrefix("-") { return "Enter a valid base branch." }
        return nil
    }

    /// `gh pr create` for an already pushed branch, with the body on stdin. `--head` keeps gh
    /// from asking where to push, and `=` keeps a title starting with "-" from reading as a flag.
    public func createArguments(repository: GitHubRepository, branch: String) -> [String] {
        var args = ["pr", "create", "--repo", repository.ghRepository, "--head=" + branch,
                    "--title=" + trimmedTitle, "--body-file", "-"]
        if !trimmedBase.isEmpty { args.append("--base=" + trimmedBase) }
        if isDraft { args.append("--draft") }
        return args
    }

    /// The pull request URL `gh pr create` prints as its last line.
    public static func createdURL(stdout: String) -> URL? {
        stdout.split(whereSeparator: \.isNewline).reversed()
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { $0.hasPrefix("https://") }
            .flatMap(URL.init(string:))
    }
}

/// Environment for every gh run: no prompts, no update notice, no color, no pager.
public enum GitHubCLI {
    public static let environment: [String: String] = [
        "GH_PROMPT_DISABLED": "1", "GH_NO_UPDATE_NOTIFIER": "1", "NO_COLOR": "1",
        "GH_PAGER": "cat", "GIT_TERMINAL_PROMPT": "0", "LC_ALL": "C"
    ]
}
