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

    public var loginCommand: String {
        guard host != "github.com", host.wholeMatch(of: /[a-z0-9.-]+/) != nil else { return "gh auth login" }
        return "gh auth login --hostname \(host)"
    }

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

/// One check on a pull request: a check run (GitHub Actions job or another app) or a commit status.
public struct GitHubCheck: Identifiable, Equatable, Hashable, Sendable {
    public enum Result: Int, Equatable, Hashable, Sendable, Comparable {
        // Raw values order the checks list: failures first.
        case failed, pending, passed, skipped

        public static func < (a: Result, b: Result) -> Bool { a.rawValue < b.rawValue }
    }

    /// A GitHub Actions job, whose log gh can fetch.
    public struct ActionsJob: Equatable, Hashable, Sendable {
        /// `HOST/OWNER/REPO` for `gh --repo`.
        public let repository: String
        public let runID: String
        public let jobID: String
    }

    public let id: String
    public let name: String
    /// The Actions workflow ("Unit and Integration Tests"); nil for other checks.
    public let workflowName: String?
    public let result: Result
    /// The raw conclusion or state (`TIMED_OUT`, `CANCELLED`, `ERROR`), for a label.
    public let detail: String
    public let url: URL?
    public let actionsJob: ActionsJob?

    public init(id: String, name: String, workflowName: String? = nil, result: Result, detail: String = "",
                url: URL? = nil) {
        self.id = id
        self.name = name
        self.workflowName = workflowName.flatMap { $0.isEmpty ? nil : $0 }
        self.result = result
        self.detail = detail
        self.url = url
        self.actionsJob = url.flatMap(Self.actionsJob(from:))
    }

    /// Classifies check runs (`status`, `conclusion`) and commit statuses (`state`).
    public static func result(status: String?, conclusion: String?, state: String?) -> (Result, String) {
        if let state {
            let upper = state.uppercased()
            switch upper {
            case "SUCCESS": return (.passed, upper)
            case "FAILURE", "ERROR": return (.failed, upper)
            default: return (.pending, upper)
            }
        }
        guard status?.uppercased() == "COMPLETED" else { return (.pending, status?.uppercased() ?? "") }
        let upper = conclusion?.uppercased() ?? ""
        switch upper {
        case "SUCCESS": return (.passed, upper)
        case "NEUTRAL", "SKIPPED", "STALE": return (.skipped, upper)
        default: return (.failed, upper) // FAILURE, TIMED_OUT, CANCELLED, ACTION_REQUIRED, STARTUP_FAILURE
        }
    }

    /// `https://HOST/OWNER/REPO/actions/runs/RUN/job/JOB`, the details URL of an Actions job.
    /// Other apps' check runs (`/OWNER/REPO/runs/ID`) and commit statuses have no log in gh.
    static func actionsJob(from url: URL) -> ActionsJob? {
        guard let host = url.host()?.lowercased() else { return nil }
        let parts = url.path().split(separator: "/").map(String.init)
        guard parts.count >= 7, parts[2] == "actions", parts[3] == "runs", parts[5] == "job",
              parts[4].allSatisfy(\.isNumber), parts[6].allSatisfy(\.isNumber) else { return nil }
        return ActionsJob(repository: "\(host)/\(parts[0])/\(parts[1])", runID: parts[4], jobID: parts[6])
    }

    /// Whether Pre can show this check's failed-step log.
    public var hasLog: Bool { result == .failed && actionsJob != nil }

    /// "Failed", "Timed out", "Running"…
    public var resultTitle: String {
        switch result {
        case .passed: return "Passed"
        case .skipped: return detail == "NEUTRAL" ? "Neutral" : "Skipped"
        case .pending: return detail == "QUEUED" || detail == "PENDING" || detail == "EXPECTED" ? "Queued" : "Running"
        case .failed:
            switch detail {
            case "TIMED_OUT": return "Timed out"
            case "CANCELLED": return "Cancelled"
            case "ACTION_REQUIRED": return "Action required"
            case "STARTUP_FAILURE": return "Startup failure"
            case "ERROR": return "Error"
            default: return "Failed"
            }
        }
    }

    /// `gh run view --job <id> --log-failed`: the failed steps' log of an Actions job.
    public static func logArguments(_ job: ActionsJob) -> [String] {
        ["run", "view", "--repo", job.repository, "--job", job.jobID, "--log-failed"]
    }
}

/// Combined state of a pull request's checks (`statusCheckRollup`).
public struct GitHubChecks: Equatable, Hashable, Sendable {
    /// Every check, failures first, then running, passed and skipped.
    public private(set) var items: [GitHubCheck] = []

    public init(_ items: [GitHubCheck] = []) {
        self.items = items.enumerated().sorted { a, b in
            a.element.result != b.element.result ? a.element.result < b.element.result : a.offset < b.offset
        }.map(\.element)
    }

    public enum State: Equatable, Sendable { case none, passing, pending, failing }

    public var passed: Int { items.count { $0.result == .passed } }
    public var failed: Int { items.count { $0.result == .failed } }
    public var pending: Int { items.count { $0.result == .pending } }
    public var skipped: Int { items.count { $0.result == .skipped } }
    public var total: Int { items.count }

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
}

/// The failed-step log `gh run view --log-failed` prints, made readable.
public enum GitHubCheckLog {
    /// gh prints `JOB<TAB>STEP<TAB>TIMESTAMP TEXT` per line. Keeps the text, adds a heading per
    /// step, and drops timestamps, color codes and `##[group]` markers. Other lines stay as they are.
    public static func clean(_ raw: String) -> String {
        var lines: [String] = []
        var step: String?
        for rawLine in raw.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            var line = TerminalText.plain(String(rawLine)).replacingOccurrences(of: "\u{FEFF}", with: "")
            let fields = line.split(separator: "\t", maxSplits: 2, omittingEmptySubsequences: false)
            if fields.count == 3 {
                let lineStep = String(fields[1])
                if lineStep != step {
                    if !lines.isEmpty, lines.last?.isEmpty == false { lines.append("") }
                    lines.append("── \(lineStep) ──")
                    step = lineStep
                }
                line = dropTimestamp(String(fields[2]))
            }
            if line.hasPrefix("##[endgroup]") { continue }
            if line.hasPrefix("##[group]") { line.removeFirst("##[group]".count) }
            lines.append(line)
        }
        while lines.last?.trimmingCharacters(in: .whitespaces).isEmpty == true { lines.removeLast() }
        return lines.joined(separator: "\n")
    }

    /// `2026-12-06T00:47:22.1234567Z text` → `text`.
    private static func dropTimestamp(_ text: String) -> String {
        guard let range = text.range(of: #"^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(\.\d+)?Z ?"#, options: .regularExpression)
        else { return text }
        return String(text[range.upperBound...])
    }
}

/// Text a command printed, without colors and cursor movement.
public enum TerminalText {
    public static func plain(_ text: String) -> String {
        guard text.contains("\u{1B}") else { return text }
        return text.replacingOccurrences(of: "\u{1B}\\[[0-9;?]*[A-Za-z]", with: "", options: .regularExpression)
    }
}

/// A pull request from `gh pr list --json`.
public struct GitHubPullRequest: Identifiable, Equatable, Hashable, Sendable {
    public enum State: String, Equatable, Hashable, Sendable { case open = "OPEN", closed = "CLOSED", merged = "MERGED" }

    public var id: Int { number }
    public let number: Int
    public let title: String
    public let state: State
    public let isDraft: Bool
    public let url: URL
    public let headRefName: String
    public let headRepositoryOwner: String?
    public let baseRefName: String
    public let checks: GitHubChecks
    public let author: String?
    public let body: String
    public let updatedAt: String

    public init(number: Int, title: String, state: State, isDraft: Bool, url: URL,
                headRefName: String, headRepositoryOwner: String? = nil, baseRefName: String, checks: GitHubChecks,
                author: String? = nil, body: String = "", updatedAt: String = "") {
        self.number = number
        self.title = title
        self.state = state
        self.isDraft = isDraft
        self.url = url
        self.headRefName = headRefName
        self.headRepositoryOwner = headRepositoryOwner.flatMap { $0.isEmpty ? nil : $0 }
        self.baseRefName = baseRefName
        self.checks = checks
        self.author = author.flatMap { $0.isEmpty ? nil : $0 }
        self.body = body
        self.updatedAt = updatedAt
    }

    public var stateTitle: String {
        switch state {
        case .open: isDraft ? "Draft" : "Open"
        case .closed: "Closed"
        case .merged: "Merged"
        }
    }

    public static let jsonFields = "number,title,state,isDraft,url,headRefName,headRepositoryOwner,baseRefName,statusCheckRollup,author,body,updatedAt"

    /// Lists the branch's pull requests in every state, newest first.
    public static func listArguments(repository: GitHubRepository, branch: String) -> [String] {
        ["pr", "list", "--repo", repository.ghRepository, "--head", branch, "--state", "all",
         "--limit", "10", "--json", jsonFields]
    }

    /// Lists pull requests for the repository (`open`, `closed`, `merged`, or `all`).
    public static func repoListArguments(repository: GitHubRepository, state: String = "open", limit: Int = 50) -> [String] {
        ["pr", "list", "--repo", repository.ghRepository, "--state", state,
         "--limit", "\(limit)", "--json", jsonFields]
    }

    private struct Raw: Decodable {
        struct Owner: Decodable { let login: String }
        struct Author: Decodable { let login: String? }
        struct Check: Decodable {
            let name: String?
            let context: String?
            let workflowName: String?
            let status: String?
            let conclusion: String?
            let state: String?
            let detailsUrl: String?
            let targetUrl: String?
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
        let author: Author?
        let body: String?
        let updatedAt: String?

        func toModel() -> GitHubPullRequest? {
            guard let state = State(rawValue: state.uppercased()), let url = URL(string: url) else { return nil }
            let checks = GitHubChecks((statusCheckRollup ?? []).enumerated().map { index, check in
                let (result, detail) = GitHubCheck.result(status: check.status, conclusion: check.conclusion, state: check.state)
                let name = check.name ?? check.context ?? "Check"
                return GitHubCheck(id: "\(index):\(name)", name: name, workflowName: check.workflowName, result: result,
                                   detail: detail, url: (check.detailsUrl ?? check.targetUrl).flatMap { URL(string: $0) })
            })
            return GitHubPullRequest(
                number: number,
                title: title,
                state: state,
                isDraft: isDraft ?? false,
                url: url,
                headRefName: headRefName ?? "",
                headRepositoryOwner: headRepositoryOwner?.login,
                baseRefName: baseRefName ?? "",
                checks: checks,
                author: author?.login,
                body: (body ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
                updatedAt: updatedAt ?? ""
            )
        }
    }

    /// The branch's open pull request, else its most recent one; nil when it has none. `--head`
    /// matches the branch name in any fork, so only pull requests from `repository`'s owner count.
    public static func current(fromList data: Data, repository: GitHubRepository) throws -> GitHubPullRequest? {
        let raws = try JSONDecoder().decode([Raw].self, from: data)
        let prs: [GitHubPullRequest] = raws.compactMap { raw in
            guard raw.headRepositoryOwner?.login.lowercased() == repository.owner.lowercased() else { return nil }
            return raw.toModel()
        }
        return prs.first { $0.state == .open } ?? prs.first
    }

    /// All pull requests returned by `gh pr list --json`, including fork PRs.
    public static func parseList(data: Data) throws -> [GitHubPullRequest] {
        let raws = try JSONDecoder().decode([Raw].self, from: data)
        return raws.compactMap { $0.toModel() }
    }
}

/// An issue from `gh issue list --json`.
public struct GitHubIssue: Identifiable, Equatable, Hashable, Sendable {
    public enum State: String, Equatable, Hashable, Sendable { case open = "OPEN", closed = "CLOSED" }

    public struct Label: Equatable, Hashable, Sendable {
        public let name: String
        public let color: String

        public init(name: String, color: String = "") {
            self.name = name
            self.color = color
        }
    }

    public var id: Int { number }
    public let number: Int
    public let title: String
    public let state: State
    public let url: URL
    public let author: String
    public let body: String
    public let labels: [Label]
    public let updatedAt: String
    public let commentsCount: Int

    public init(number: Int, title: String, state: State, url: URL, author: String,
                body: String = "", labels: [Label] = [], updatedAt: String = "", commentsCount: Int = 0) {
        self.number = number
        self.title = title
        self.state = state
        self.url = url
        self.author = author
        self.body = body
        self.labels = labels
        self.updatedAt = updatedAt
        self.commentsCount = commentsCount
    }

    public var stateTitle: String { state == .open ? "Open" : "Closed" }

    public static let jsonFields = "number,title,state,url,author,body,labels,updatedAt,comments"

    public static func listArguments(repository: GitHubRepository, state: String = "open", limit: Int = 50) -> [String] {
        ["issue", "list", "--repo", repository.ghRepository, "--state", state,
         "--limit", "\(limit)", "--json", jsonFields]
    }

    private struct Raw: Decodable {
        struct Author: Decodable { let login: String? }
        struct RawLabel: Decodable {
            let name: String
            let color: String?
        }
        struct RawComment: Decodable {
            let id: String?
        }
        let number: Int
        let title: String
        let state: String
        let url: String
        let author: Author?
        let body: String?
        let labels: [RawLabel]?
        let updatedAt: String?
        let comments: [RawComment]?
    }

    public static func parseList(data: Data) throws -> [GitHubIssue] {
        let raws = try JSONDecoder().decode([Raw].self, from: data)
        return raws.compactMap { raw in
            guard let state = State(rawValue: raw.state.uppercased()), let url = URL(string: raw.url) else { return nil }
            let login = raw.author?.login?.trimmingCharacters(in: .whitespacesAndNewlines)
            let author = (login?.isEmpty == false ? login! : "ghost")
            let labels = (raw.labels ?? []).map { Label(name: $0.name, color: $0.color ?? "") }
            return GitHubIssue(
                number: raw.number,
                title: raw.title,
                state: state,
                url: url,
                author: author,
                body: (raw.body ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
                labels: labels,
                updatedAt: raw.updatedAt ?? "",
                commentsCount: raw.comments?.count ?? 0
            )
        }
    }
}

/// A top-level PR conversation comment or review summary (not anchored to a specific diff line).
public struct GitHubPRComment: Identifiable, Equatable, Hashable, Sendable {
    public enum Kind: Equatable, Hashable, Sendable {
        case comment
        case review(state: String)
    }

    public let id: String
    public let kind: Kind
    public let author: String
    public let isBot: Bool
    public let body: String
    public let createdAt: String
    public let url: URL?

    public init(id: String, kind: Kind = .comment, author: String, isBot: Bool,
                body: String, createdAt: String = "", url: URL? = nil) {
        self.id = id
        self.kind = kind
        self.author = author
        self.isBot = isBot
        self.body = body
        self.createdAt = createdAt
        self.url = url
    }

    /// Display label for review verdicts ("Approved", "Changes Requested", "Dismissed"); nil for plain comments.
    public var reviewStateTitle: String? {
        guard case .review(let state) = kind else { return nil }
        switch state.uppercased() {
        case "APPROVED": return "Approved"
        case "CHANGES_REQUESTED": return "Changes Requested"
        case "DISMISSED": return "Dismissed"
        case "COMMENTED": return "Reviewed"
        default: return nil
        }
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

/// One comment inside a pull request review thread (from a person or a review bot).
public struct GitHubReviewComment: Identifiable, Equatable, Hashable, Sendable {
    public let id: String
    public let author: String
    public let isBot: Bool
    public let body: String
    public let createdAt: String
    public let url: URL?

    public init(id: String, author: String, isBot: Bool, body: String, createdAt: String = "", url: URL? = nil) {
        self.id = id
        self.author = author
        self.isBot = isBot
        self.body = body
        self.createdAt = createdAt
        self.url = url
    }
}

/// A pull request review thread anchored to a file and line (or line range).
public struct GitHubReviewThread: Identifiable, Equatable, Hashable, Sendable {
    public enum DiffSide: String, Equatable, Hashable, Sendable {
        case left = "LEFT"
        case right = "RIGHT"
    }

    public let id: String
    /// Repo-relative file path (e.g. `Sources/EditorCore/GitHub.swift`).
    public let path: String
    /// 1-based start line for a multi-line comment; nil for single-line or file-level comments.
    public let startLine: Int?
    /// 1-based end line (or the single referenced line); nil for file-level comments.
    public let line: Int?
    public let diffSide: DiffSide
    public let isResolved: Bool
    public let isOutdated: Bool
    public let comments: [GitHubReviewComment]

    public init(id: String, path: String, startLine: Int? = nil, line: Int?,
                diffSide: DiffSide = .right, isResolved: Bool = false, isOutdated: Bool = false,
                comments: [GitHubReviewComment]) {
        self.id = id
        self.path = path
        self.startLine = startLine
        self.line = line
        self.diffSide = diffSide
        self.isResolved = isResolved
        self.isOutdated = isOutdated
        self.comments = comments
    }

    /// The opening review comment of the thread.
    public var rootComment: GitHubReviewComment? { comments.first }

    /// Effective 1-based closed line range (`start...end`), or nil for file-level threads.
    public var lineRange: ClosedRange<Int>? {
        guard let end = line, end > 0 else { return nil }
        let start = startLine.flatMap { $0 > 0 ? min($0, end) : nil } ?? end
        return start...end
    }

    /// Whether the thread's lines refer to the PR's current version of the file. Outdated threads
    /// carry the line from an older commit, and old-side threads the base file's line, so neither
    /// matches the working copy.
    public var isAnchoredToCurrentFile: Bool { !isOutdated && diffSide == .right }

    /// 1-based line to jump to when opening this thread in the editor.
    public var targetLine: Int? { lineRange?.lowerBound }

    /// Compact range label (`L12` or `L12–18`), or nil when file-level.
    public var lineLabel: String? {
        guard let range = lineRange else { return nil }
        return range.lowerBound == range.upperBound ? "L\(range.lowerBound)" : "L\(range.lowerBound)–\(range.upperBound)"
    }

    /// Short `path:line` or `path:start–end` reference.
    public var locationLabel: String {
        guard let range = lineRange else { return path }
        let lines = range.lowerBound == range.upperBound ? "\(range.lowerBound)" : "\(range.lowerBound)–\(range.upperBound)"
        return "\(path):\(lines)"
    }

    public var fileName: String { (path as NSString).lastPathComponent }

    /// Whether the thread was opened by a review bot.
    public var isFromBot: Bool { rootComment?.isBot ?? false }

    public var url: URL? { rootComment?.url }

    public static let graphqlQuery = """
        query($owner: String!, $name: String!, $number: Int!, $after: String) {
          repository(owner: $owner, name: $name) {
            pullRequest(number: $number) {
              comments(first: 100) {
                nodes {
                  id
                  body
                  createdAt
                  url
                  author {
                    __typename
                    login
                  }
                }
              }
              reviews(first: 100) {
                nodes {
                  id
                  body
                  state
                  submittedAt
                  url
                  author {
                    __typename
                    login
                  }
                }
              }
              reviewThreads(first: 100, after: $after) {
                pageInfo {
                  hasNextPage
                  endCursor
                }
                nodes {
                  id
                  isResolved
                  isOutdated
                  path
                  line
                  startLine
                  originalLine
                  originalStartLine
                  diffSide
                  comments(first: 50) {
                    pageInfo {
                      hasNextPage
                      endCursor
                    }
                    nodes {
                      id
                      body
                      createdAt
                      url
                      author {
                        __typename
                        login
                      }
                    }
                  }
                }
              }
            }
          }
        }
        """

    public static let commentsGraphQLQuery = """
        query($id: ID!, $after: String) {
          node(id: $id) {
            ... on PullRequestReviewThread {
              comments(first: 100, after: $after) {
                pageInfo {
                  hasNextPage
                  endCursor
                }
                nodes {
                  id
                  body
                  createdAt
                  url
                  author {
                    __typename
                    login
                  }
                }
              }
            }
          }
        }
        """

    /// `gh api graphql` arguments to fetch one page of review threads for `pullRequestNumber`.
    public static func fetchArguments(repository: GitHubRepository, pullRequestNumber: Int, after: String? = nil) -> [String] {
        var args = [
            "api", "graphql",
            "--hostname", repository.host,
            "-f", "query=\(graphqlQuery)",
            "-f", "owner=\(repository.owner)",
            "-f", "name=\(repository.name)",
            "-F", "number=\(pullRequestNumber)",
        ]
        if let after, !after.isEmpty {
            args += ["-f", "after=\(after)"]
        }
        return args
    }

    /// `gh api graphql` arguments to fetch additional comments for a thread with more than one page.
    public static func fetchCommentsArguments(repository: GitHubRepository, threadID: String, after: String) -> [String] {
        [
            "api", "graphql",
            "--hostname", repository.host,
            "-f", "query=\(commentsGraphQLQuery)",
            "-f", "id=\(threadID)",
            "-f", "after=\(after)",
        ]
    }

    /// One decoded page of PR review threads, along with pagination cursors and top-level conversation comments.
    public struct Page: Equatable, Sendable {
        public let threads: [GitHubReviewThread]
        public let conversationComments: [GitHubPRComment]
        public let nextCursor: String?
        /// Thread IDs whose comments connection has another page, mapped to their `endCursor`.
        public let truncatedCommentCursors: [String: String]

        public init(threads: [GitHubReviewThread], conversationComments: [GitHubPRComment] = [],
                    nextCursor: String? = nil, truncatedCommentCursors: [String: String] = [:]) {
            self.threads = threads
            self.conversationComments = conversationComments
            self.nextCursor = nextCursor
            self.truncatedCommentCursors = truncatedCommentCursors
        }
    }

    /// One decoded page of comments for a single review thread.
    public struct CommentsPage: Equatable, Sendable {
        public let comments: [GitHubReviewComment]
        public let nextCursor: String?

        public init(comments: [GitHubReviewComment], nextCursor: String? = nil) {
            self.comments = comments
            self.nextCursor = nextCursor
        }
    }

    private struct PageInfo: Decodable {
        let hasNextPage: Bool?
        let endCursor: String?

        var nextCursor: String? {
            guard hasNextPage == true, let endCursor, !endCursor.isEmpty else { return nil }
            return endCursor
        }
    }

    private struct RawComment: Decodable {
        struct Author: Decodable {
            let typename: String?
            let login: String?
            enum CodingKeys: String, CodingKey {
                case typename = "__typename"
                case login
            }
        }
        let id: String
        let body: String?
        let createdAt: String?
        let url: String?
        let author: Author?

        func toModel() -> GitHubReviewComment {
            let login = author?.login?.trimmingCharacters(in: .whitespacesAndNewlines)
            let name = (login?.isEmpty == false ? login! : "ghost")
            let isBot = author?.typename == "Bot" || name.lowercased().hasSuffix("[bot]")
            let trimmedBody = (body ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            return GitHubReviewComment(
                id: id,
                author: name,
                isBot: isBot,
                body: trimmedBody,
                createdAt: createdAt ?? "",
                url: url.flatMap(URL.init(string:))
            )
        }
    }

    private struct CommentConnection: Decodable {
        let pageInfo: PageInfo?
        let nodes: [RawComment?]?
    }

    private struct RawReview: Decodable {
        let id: String
        let body: String?
        let state: String?
        let submittedAt: String?
        let url: String?
        let author: RawComment.Author?

        func toModel() -> GitHubPRComment? {
            let trimmedBody = (body ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let upperState = (state ?? "").uppercased()
            // Skip empty COMMENTED reviews (those only wrap inline diff threads).
            let notableState = upperState == "APPROVED" || upperState == "CHANGES_REQUESTED"
            guard !trimmedBody.isEmpty || notableState else { return nil }
            let login = author?.login?.trimmingCharacters(in: .whitespacesAndNewlines)
            let name = (login?.isEmpty == false ? login! : "ghost")
            let isBot = author?.typename == "Bot" || name.lowercased().hasSuffix("[bot]")
            return GitHubPRComment(
                id: id,
                kind: .review(state: upperState),
                author: name,
                isBot: isBot,
                body: trimmedBody,
                createdAt: submittedAt ?? "",
                url: url.flatMap(URL.init(string:))
            )
        }
    }

    private struct ReviewConnection: Decodable {
        let nodes: [RawReview?]?
    }

    private struct Response: Decodable {
        struct DataBody: Decodable {
            struct Repository: Decodable {
                struct PullRequest: Decodable {
                    struct ThreadConnection: Decodable {
                        let pageInfo: PageInfo?
                        let nodes: [RawThread?]?
                    }
                    let comments: CommentConnection?
                    let reviews: ReviewConnection?
                    let reviewThreads: ThreadConnection?
                }
                let pullRequest: PullRequest?
            }
            let repository: Repository?
        }
        struct RawThread: Decodable {
            let id: String
            let isResolved: Bool?
            let isOutdated: Bool?
            let path: String?
            let line: Int?
            let startLine: Int?
            let originalLine: Int?
            let originalStartLine: Int?
            let diffSide: String?
            let comments: CommentConnection?
        }
        let data: DataBody?
    }

    private struct CommentsResponse: Decodable {
        struct DataBody: Decodable {
            struct Node: Decodable {
                let comments: CommentConnection?
            }
            let node: Node?
        }
        let data: DataBody?
    }

    /// Parses one `gh api graphql` review-threads page, returning its threads and any pagination cursors.
    public static func parsePage(graphQLData data: Data) throws -> Page {
        let decoded = try JSONDecoder().decode(Response.self, from: data)
        let pr = decoded.data?.repository?.pullRequest
        let connection = pr?.reviewThreads
        let rawThreads = connection?.nodes ?? []
        var truncatedCommentCursors: [String: String] = [:]
        let threads: [GitHubReviewThread] = rawThreads.compactMap { raw in
            guard let raw, let path = raw.path?.trimmingCharacters(in: .whitespacesAndNewlines), !path.isEmpty else {
                return nil
            }
            let comments: [GitHubReviewComment] = (raw.comments?.nodes ?? []).compactMap { $0?.toModel() }
            guard !comments.isEmpty else { return nil }
            if let nextCommentsCursor = raw.comments?.pageInfo?.nextCursor {
                truncatedCommentCursors[raw.id] = nextCommentsCursor
            }
            let endLine = raw.line ?? raw.originalLine
            let rawStart = raw.line != nil ? raw.startLine : raw.originalStartLine
            let startLine: Int? = if let rawStart, let endLine, rawStart > 0, endLine > 0, rawStart != endLine {
                min(rawStart, endLine)
            } else {
                nil
            }
            let side = raw.diffSide.flatMap { DiffSide(rawValue: $0.uppercased()) } ?? .right
            return GitHubReviewThread(
                id: raw.id,
                path: path,
                startLine: startLine,
                line: endLine.flatMap { $0 > 0 ? $0 : nil },
                diffSide: side,
                isResolved: raw.isResolved ?? false,
                isOutdated: raw.isOutdated ?? false,
                comments: comments
            )
        }
        let issueComments: [GitHubPRComment] = (pr?.comments?.nodes ?? []).compactMap { raw in
            guard let raw else { return nil }
            let model = raw.toModel()
            guard !model.body.isEmpty else { return nil }
            return GitHubPRComment(
                id: model.id,
                kind: .comment,
                author: model.author,
                isBot: model.isBot,
                body: model.body,
                createdAt: model.createdAt,
                url: model.url
            )
        }
        let reviewSummaries: [GitHubPRComment] = (pr?.reviews?.nodes ?? []).compactMap { $0?.toModel() }
        let conversationComments = (issueComments + reviewSummaries).sorted { a, b in
            if a.createdAt != b.createdAt { return a.createdAt < b.createdAt }
            return a.id < b.id
        }
        return Page(
            threads: sorted(threads),
            conversationComments: conversationComments,
            nextCursor: connection?.pageInfo?.nextCursor,
            truncatedCommentCursors: truncatedCommentCursors
        )
    }

    /// Parses one `gh api graphql` follow-up comments page for a single review thread.
    public static func parseCommentsPage(graphQLData data: Data) throws -> CommentsPage {
        let decoded = try JSONDecoder().decode(CommentsResponse.self, from: data)
        let connection = decoded.data?.node?.comments
        let comments = (connection?.nodes ?? []).compactMap { $0?.toModel() }
        return CommentsPage(comments: comments, nextCursor: connection?.pageInfo?.nextCursor)
    }

    /// Sorts review threads deterministically by path, starting line, unresolved-first, then id.
    public static func sorted(_ threads: [GitHubReviewThread]) -> [GitHubReviewThread] {
        threads.sorted { a, b in
            if a.path != b.path { return a.path < b.path }
            let la = a.targetLine ?? Int.max
            let lb = b.targetLine ?? Int.max
            if la != lb { return la < lb }
            if a.isResolved != b.isResolved { return !a.isResolved }
            return a.id < b.id
        }
    }

    /// Parses a single `gh api graphql` response into review threads sorted by path, line, and unresolved-first.
    public static func parse(graphQLData data: Data) throws -> [GitHubReviewThread] {
        try parsePage(graphQLData: data).threads
    }
}
