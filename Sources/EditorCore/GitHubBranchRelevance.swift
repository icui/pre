import Foundation

/// Local branch context used to rank GitHub pull requests and issues relevant to the current branch.
public struct GitHubBranchContext: Equatable, Sendable {
    /// Current local branch name, or empty / `"(detached)"` when HEAD is detached.
    public let branch: String
    /// Repository owner login (for distinguishing same-repo PRs from fork PRs).
    public let repositoryOwner: String?
    /// Default branch name (for example `"main"`), so it isn't treated as a feature branch.
    public let defaultBranch: String?
    /// The current branch's own pull request, if one exists.
    public let currentPullRequest: GitHubPullRequest?
    /// Commit messages (subject and body) unique to this branch (`base..HEAD`).
    public let commitMessages: [String]
    /// Repo-relative file paths changed on this branch (`base...HEAD`) or in the working tree.
    public let changedPaths: [String]

    public init(
        branch: String,
        repositoryOwner: String? = nil,
        defaultBranch: String? = nil,
        currentPullRequest: GitHubPullRequest? = nil,
        commitMessages: [String] = [],
        changedPaths: [String] = []
    ) {
        self.branch = branch
        self.repositoryOwner = repositoryOwner.flatMap { $0.isEmpty ? nil : $0 }
        self.defaultBranch = defaultBranch
        self.currentPullRequest = currentPullRequest
        self.commitMessages = commitMessages
        self.changedPaths = changedPaths
    }

    public var isDetached: Bool {
        branch.isEmpty || branch == "(detached)"
    }

    public var isDefaultBranch: Bool {
        guard !isDetached else { return false }
        if let defaultBranch, !defaultBranch.isEmpty {
            return branch == defaultBranch
        }
        let lower = branch.lowercased()
        return lower == "main" || lower == "master"
    }

    public var hasFeatureBranch: Bool {
        !isDetached && !isDefaultBranch
    }
}

/// Partition of GitHub items into branch-related (ordered most relevant first) and remaining items.
public struct GitHubBranchPartition<Item: Equatable & Sendable>: Equatable, Sendable {
    public let related: [Item]
    public let others: [Item]

    public init(related: [Item], others: [Item]) {
        self.related = related
        self.others = others
    }
}

/// Ranks and partitions GitHub pull requests and issues by relevance to the current Git branch.
public enum GitHubBranchRelevance {
    private struct Signals {
        let context: GitHubBranchContext
        let branchNumbers: Set<Int>
        let referencedNumbers: Set<Int>
        let closingNumbers: Set<Int>
        let branchTokens: Set<String>
        let secondaryTokens: Set<String>
        let changedPathsLower: Set<String>
        let changedFilenamesLower: Set<String>

        init(context: GitHubBranchContext) {
            self.context = context
            self.branchNumbers = context.hasFeatureBranch
                ? GitHubBranchRelevance.extractBranchNumbers(from: context.branch)
                : []

            var refs: Set<Int> = []
            var closing: Set<Int> = []
            var secondaryTexts: [String] = []

            if let pr = context.currentPullRequest {
                refs.formUnion(GitHubBranchRelevance.extractHashNumbers(from: pr.title))
                refs.formUnion(GitHubBranchRelevance.extractHashNumbers(from: pr.body))
                closing.formUnion(GitHubBranchRelevance.extractClosingNumbers(from: pr.title))
                closing.formUnion(GitHubBranchRelevance.extractClosingNumbers(from: pr.body))
                secondaryTexts.append(pr.title)
            }

            for message in context.commitMessages.prefix(50) {
                refs.formUnion(GitHubBranchRelevance.extractHashNumbers(from: message))
                closing.formUnion(GitHubBranchRelevance.extractClosingNumbers(from: message))
                if let subject = message.split(whereSeparator: \.isNewline).first {
                    secondaryTexts.append(String(subject))
                }
            }

            self.referencedNumbers = refs
            self.closingNumbers = closing
            self.branchTokens = context.hasFeatureBranch
                ? GitHubBranchRelevance.tokenize(context.branch)
                : []

            var secondary: Set<String> = []
            for text in secondaryTexts.prefix(25) {
                secondary.formUnion(GitHubBranchRelevance.tokenize(text))
            }
            secondary.subtract(self.branchTokens)
            self.secondaryTokens = secondary

            var pathsLower: Set<String> = []
            var filenamesLower: Set<String> = []
            for path in context.changedPaths {
                let normalized = path.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                guard !normalized.isEmpty else { continue }
                pathsLower.insert(normalized)
                let filename = (normalized as NSString).lastPathComponent
                if GitHubBranchRelevance.isSpecificFilename(filename) {
                    filenamesLower.insert(filename)
                }
            }
            self.changedPathsLower = pathsLower
            self.changedFilenamesLower = filenamesLower
        }
    }

    public static func partitionPullRequests(
        _ pullRequests: [GitHubPullRequest],
        context: GitHubBranchContext
    ) -> GitHubBranchPartition<GitHubPullRequest> {
        guard !pullRequests.isEmpty else { return GitHubBranchPartition(related: [], others: []) }
        let signals = Signals(context: context)
        var related: [(index: Int, score: Int, pr: GitHubPullRequest)] = []
        var others: [GitHubPullRequest] = []

        for (index, pr) in pullRequests.enumerated() {
            let score = scorePullRequest(pr, signals: signals)
            if score > 0 {
                related.append((index, score, pr))
            } else {
                others.append(pr)
            }
        }

        related.sort { a, b in
            a.score != b.score ? a.score > b.score : a.index < b.index
        }
        return GitHubBranchPartition(related: related.map(\.pr), others: others)
    }

    public static func partitionIssues(
        _ issues: [GitHubIssue],
        context: GitHubBranchContext
    ) -> GitHubBranchPartition<GitHubIssue> {
        guard !issues.isEmpty else { return GitHubBranchPartition(related: [], others: []) }
        let signals = Signals(context: context)
        var related: [(index: Int, score: Int, issue: GitHubIssue)] = []
        var others: [GitHubIssue] = []

        for (index, issue) in issues.enumerated() {
            let score = scoreIssue(issue, signals: signals)
            if score > 0 {
                related.append((index, score, issue))
            } else {
                others.append(issue)
            }
        }

        related.sort { a, b in
            a.score != b.score ? a.score > b.score : a.index < b.index
        }
        return GitHubBranchPartition(related: related.map(\.issue), others: others)
    }

    // MARK: - Scoring

    private static func scorePullRequest(_ pr: GitHubPullRequest, signals: Signals) -> Int {
        let context = signals.context
        var score = 0
        var hasStrongSignal = false

        // 1. Current branch's own PR (excluding fork PRs that merely share a branch name).
        let isSameRepoHead: Bool = {
            guard let repoOwner = context.repositoryOwner else { return true }
            guard let headOwner = pr.headRepositoryOwner else { return false }
            return headOwner.lowercased() == repoOwner.lowercased()
        }()
        if let current = context.currentPullRequest, pr.number == current.number {
            score += 1000
            hasStrongSignal = true
        } else if context.hasFeatureBranch, isSameRepoHead, !pr.headRefName.isEmpty, pr.headRefName == context.branch {
            score += 900
            hasStrongSignal = true
        }

        // 2. Stacked / dependent PRs (targeting this branch, or this PR targeting that PR's branch).
        if context.hasFeatureBranch, !pr.baseRefName.isEmpty, pr.baseRefName == context.branch {
            score += 420
            hasStrongSignal = true
        }
        if let current = context.currentPullRequest,
           isSameRepoHead,
           !current.baseRefName.isEmpty,
           current.baseRefName != context.defaultBranch,
           current.baseRefName.lowercased() != "main",
           current.baseRefName.lowercased() != "master",
           pr.headRefName == current.baseRefName {
            score += 380
            hasStrongSignal = true
        }

        // 3. Explicit #number references (either direction).
        if signals.referencedNumbers.contains(pr.number) {
            score += 320
            hasStrongSignal = true
        }
        if signals.branchNumbers.contains(pr.number) {
            score += 260
            hasStrongSignal = true
        }
        if let current = context.currentPullRequest, current.number != pr.number {
            let prRefs = extractHashNumbers(from: pr.title).union(extractHashNumbers(from: pr.body))
            if prRefs.contains(current.number) {
                score += 300
                hasStrongSignal = true
            }
        }

        // 4. Changed file path / filename mentions.
        let fileScore = changedFileScore(title: pr.title, body: pr.body, signals: signals)
        if fileScore > 0 {
            score += fileScore
            hasStrongSignal = true
        }

        // 5. Branch / commit token similarity (ignore fork head branch names).
        let headTokens = isSameRepoHead ? tokenize(pr.headRefName) : []
        let titleTokens = tokenize(pr.title)
        let primaryTokens = headTokens.union(titleTokens)
        let bodyTokens = tokenize(pr.body).subtracting(primaryTokens)

        let branchPrimaryMatches = signals.branchTokens.intersection(primaryTokens)
        let branchHeadMatches = signals.branchTokens.intersection(headTokens)
        let branchBodyMatches = signals.branchTokens.intersection(bodyTokens)
        let secondaryPrimaryMatches = signals.secondaryTokens.intersection(primaryTokens)

        let tokenScore = branchPrimaryMatches.count * 55
            + branchHeadMatches.count * 25
            + branchBodyMatches.count * 15
            + secondaryPrimaryMatches.count * 25

        if hasStrongSignal {
            return score + tokenScore
        }

        let distinctPrimary = branchPrimaryMatches.count + secondaryPrimaryMatches.count
        let singleKeywordBranchMatch = signals.branchTokens.count == 1
            && branchPrimaryMatches.contains(where: { $0.count >= 4 })
        let qualifiedByTokens = distinctPrimary >= 2
            || singleKeywordBranchMatch
            || (!branchPrimaryMatches.isEmpty && !branchBodyMatches.isEmpty)

        return qualifiedByTokens ? tokenScore : 0
    }

    private static func scoreIssue(_ issue: GitHubIssue, signals: Signals) -> Int {
        let context = signals.context
        var score = 0
        var hasStrongSignal = false

        // 1. Explicit issue number references.
        if signals.closingNumbers.contains(issue.number) {
            score += 500
            hasStrongSignal = true
        } else if signals.referencedNumbers.contains(issue.number) {
            score += 360
            hasStrongSignal = true
        }

        if signals.branchNumbers.contains(issue.number) {
            score += 440
            hasStrongSignal = true
        }

        if let current = context.currentPullRequest {
            let issueRefs = extractHashNumbers(from: issue.title).union(extractHashNumbers(from: issue.body))
            if issueRefs.contains(current.number) {
                score += 300
                hasStrongSignal = true
            }
        }

        // 2. Changed file path / filename mentions.
        let fileScore = changedFileScore(title: issue.title, body: issue.body, signals: signals)
        if fileScore > 0 {
            score += fileScore
            hasStrongSignal = true
        }

        // 3. Branch / commit / current-PR token similarity.
        let titleTokens = tokenize(issue.title)
        var labelTokens: Set<String> = []
        for label in issue.labels {
            labelTokens.formUnion(tokenize(label.name))
        }
        labelTokens.subtract(titleTokens)
        let bodyTokens = tokenize(issue.body).subtracting(titleTokens).subtracting(labelTokens)

        let branchTitleMatches = signals.branchTokens.intersection(titleTokens)
        let branchLabelMatches = signals.branchTokens.intersection(labelTokens)
        let branchBodyMatches = signals.branchTokens.intersection(bodyTokens)
        let secondaryTitleMatches = signals.secondaryTokens.intersection(titleTokens)
        let secondaryLabelMatches = signals.secondaryTokens.intersection(labelTokens)

        let tokenScore = branchTitleMatches.count * 55
            + branchLabelMatches.count * 30
            + branchBodyMatches.count * 15
            + secondaryTitleMatches.count * 25
            + secondaryLabelMatches.count * 15

        if hasStrongSignal {
            return score + tokenScore
        }

        let titleMatches = branchTitleMatches.count + secondaryTitleMatches.count
        let headerMatches = titleMatches + branchLabelMatches.count + secondaryLabelMatches.count
        let singleKeywordBranchMatch = signals.branchTokens.count == 1
            && branchTitleMatches.contains(where: { $0.count >= 4 })
        let qualifiedByTokens = (titleMatches >= 1 && headerMatches >= 2)
            || singleKeywordBranchMatch
            || (!branchTitleMatches.isEmpty && !branchBodyMatches.isEmpty)

        return qualifiedByTokens ? tokenScore : 0
    }

    private static func changedFileScore(title: String, body: String, signals: Signals) -> Int {
        guard !signals.changedPathsLower.isEmpty || !signals.changedFilenamesLower.isEmpty else { return 0 }
        let haystack = (title + "\n" + body).lowercased()
        guard !haystack.isEmpty else { return 0 }

        var matchedPaths = 0
        for path in signals.changedPathsLower where path.contains("/") {
            if containsToken(path, in: haystack) {
                matchedPaths += 1
                if matchedPaths >= 2 { break }
            }
        }
        if matchedPaths > 0 {
            return min(matchedPaths * 220, 320)
        }

        var matchedFiles = 0
        for filename in signals.changedFilenamesLower {
            if containsToken(filename, in: haystack) {
                matchedFiles += 1
                if matchedFiles >= 2 { break }
            }
        }
        return min(matchedFiles * 160, 240)
    }

    // MARK: - Text & Pattern Helpers

    private static let hashNumberPattern = try! NSRegularExpression(
        pattern: #"(?<![A-Za-z0-9_])#([1-9]\d{0,6})(?![A-Za-z0-9_])"#
    )

    private static let closingNumberPattern = try! NSRegularExpression(
        pattern: #"(?i)\b(?:close[sd]?|fix(?:e[sd])?|resolve[sd]?)\s*:?\s*#([1-9]\d{0,6})(?![A-Za-z0-9_])"#
    )

    private static let explicitBranchNumberPattern = try! NSRegularExpression(
        pattern: #"(?i)(?:^|[/\-_])(?:issues?|gh|pr)[/\-_]?([1-9]\d{0,6})(?=$|[/\-_])"#
    )

    /// Bare issue/PR number only at the start of a branch or `/`-separated component
    /// (for example `42-fix-login` or `feature/42-login`), never mid-name or dot-separated versions.
    private static let leadingBranchNumberPattern = try! NSRegularExpression(
        pattern: #"(?:^|/)([1-9]\d{0,5})(?=$|[/\-_])"#
    )

    private static let isoDatePattern = try! NSRegularExpression(
        pattern: #"\b20\d{2}[-_/]\d{1,2}[-_/]\d{1,2}\b"#
    )

    static func extractHashNumbers(from text: String) -> Set<Int> {
        extractNumbers(pattern: hashNumberPattern, in: text)
    }

    static func extractClosingNumbers(from text: String) -> Set<Int> {
        extractNumbers(pattern: closingNumberPattern, in: text)
    }

    static func extractBranchNumbers(from branch: String) -> Set<Int> {
        var numbers = extractHashNumbers(from: branch)
        numbers.formUnion(extractNumbers(pattern: explicitBranchNumberPattern, in: branch))

        // Strip ISO dates (e.g. 2026-12-17) before checking leading bare numbers.
        let fullRange = NSRange(branch.startIndex..., in: branch)
        let withoutDates = isoDatePattern.stringByReplacingMatches(in: branch, range: fullRange, withTemplate: " ")
        numbers.formUnion(extractNumbers(pattern: leadingBranchNumberPattern, in: withoutDates))
        return numbers
    }

    private static func extractNumbers(pattern: NSRegularExpression, in text: String) -> Set<Int> {
        guard !text.isEmpty else { return [] }
        let range = NSRange(text.startIndex..., in: text)
        var result: Set<Int> = []
        for match in pattern.matches(in: text, range: range) {
            guard match.numberOfRanges > 1,
                  let capture = Range(match.range(at: 1), in: text),
                  let value = Int(text[capture]), value > 0 else { continue }
            result.insert(value)
        }
        return result
    }

    private static func containsToken(_ needle: String, in haystack: String) -> Bool {
        var searchStart = haystack.startIndex
        while let range = haystack.range(of: needle, range: searchStart..<haystack.endIndex) {
            let beforeOK: Bool
            if range.lowerBound == haystack.startIndex {
                beforeOK = true
            } else {
                let prev = haystack[haystack.index(before: range.lowerBound)]
                beforeOK = !prev.isLetter && !prev.isNumber && prev != "_"
            }
            let afterOK: Bool
            if range.upperBound == haystack.endIndex {
                afterOK = true
            } else {
                let next = haystack[range.upperBound]
                afterOK = !next.isLetter && !next.isNumber && next != "_"
            }
            if beforeOK && afterOK { return true }
            searchStart = range.upperBound
        }
        return false
    }

    private static let genericFilenames: Set<String> = [
        "readme.md", "package.swift", "package.json", "package-lock.json",
        "cargo.toml", "pyproject.toml", "makefile", "dockerfile",
        "changelog.md", "license", "license.md", "index.js", "index.ts",
        "index.tsx", "main.swift", "app.swift", "init.py", "__init__.py",
        ".gitignore", "agents.md", "design.md"
    ]

    private static func isSpecificFilename(_ filename: String) -> Bool {
        guard !genericFilenames.contains(filename),
              let dot = filename.lastIndex(of: ".") else { return false }
        let stem = filename[..<dot]
        return stem.count >= 4 && filename.count >= 6
    }

    private static let stopwords: Set<String> = [
        "feat", "feature", "fix", "fixes", "fixed", "bug", "bugfix", "hotfix",
        "chore", "docs", "doc", "refactor", "wip", "dev", "main", "master", "head",
        "add", "added", "adding", "update", "updated", "updating",
        "remove", "removed", "removing", "change", "changes", "changed",
        "new", "use", "using", "make", "get", "set", "support", "improve",
        "clean", "cleanup", "implement", "implementation", "initial",
        "the", "and", "for", "with", "from", "into", "that", "this",
        "not", "are", "was", "were", "has", "have", "had", "can", "will",
        "when", "where", "what", "how", "why", "all", "any", "more",
        "some", "only", "also", "just", "about", "over", "under", "after", "before"
    ]

    static func tokenize(_ text: String) -> Set<String> {
        guard !text.isEmpty else { return [] }
        var tokens: Set<String> = []
        var current = ""

        func flushWord(_ word: String) {
            guard word.count >= 3 else { return }
            let lower = word.lowercased()
            if !lower.allSatisfy(\.isNumber), !stopwords.contains(lower) {
                tokens.insert(lower)
            }
            // Also split camelCase / PascalCase identifiers (e.g. GitHubPane -> git, hub, pane).
            var part = ""
            let chars = Array(word)
            for i in chars.indices {
                let c = chars[i]
                if i > 0, c.isUppercase {
                    let prev = chars[i - 1]
                    let nextIsLower = i + 1 < chars.count && chars[i + 1].isLowercase
                    if prev.isLowercase || prev.isNumber || nextIsLower {
                        if part.count >= 3 {
                            let partLower = part.lowercased()
                            if !partLower.allSatisfy(\.isNumber), !stopwords.contains(partLower) {
                                tokens.insert(partLower)
                            }
                        }
                        part = ""
                    }
                }
                part.append(c)
            }
            if part.count >= 3, part.count < word.count {
                let partLower = part.lowercased()
                if !partLower.allSatisfy(\.isNumber), !stopwords.contains(partLower) {
                    tokens.insert(partLower)
                }
            }
        }

        for char in text {
            if char.isLetter || char.isNumber {
                current.append(char)
            } else if !current.isEmpty {
                flushWord(current)
                current = ""
            }
        }
        if !current.isEmpty {
            flushWord(current)
        }
        return tokens
    }
}
