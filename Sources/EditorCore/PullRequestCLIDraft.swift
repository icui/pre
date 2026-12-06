import Foundation

/// Who drafts a new pull request's title and summary (`intelligence.pullRequestDrafter`).
public enum PullRequestDrafter: String, CaseIterable, Sendable {
    /// Apple's on-device model, from commit subjects and the diff stat.
    case onDevice
    /// `claude -p` with no tools, from commit subjects and the branch diff.
    case claude
    /// `codex exec` in a read-only sandbox, from commit subjects and the branch diff.
    case codex
    /// `agy -p` in plan mode with sandbox, from commit subjects and the branch diff.
    case antigravity

    public var label: String {
        switch self {
        case .onDevice: "On-Device Model"
        case .claude: "Claude Code"
        case .codex: "Codex"
        case .antigravity: "Antigravity"
        }
    }

    /// The chat provider whose binary and model settings a CLI drafter uses.
    public var chatProvider: ChatProvider? {
        switch self {
        case .onDevice: nil
        case .claude: .claude
        case .codex: .codex
        case .antigravity: .antigravity
        }
    }
}

/// One-shot prompt, arguments and output parsing for drafting a pull request with an agent CLI.
public enum PullRequestCLIDraft {
    /// Diff text beyond this is cut at a line boundary.
    public static let maxDiffBytes = 60_000
    public static let maxCommits = 50
    public static let maxFiles = 80

    /// Arguments for a one-shot draft run. Claude and Codex read the prompt from stdin; Antigravity
    /// takes it in `-p=<prompt>`. Codex writes its final message to `outputFile`; Claude and
    /// Antigravity print it to stdout.
    public static func arguments(for drafter: PullRequestDrafter, model: String?, outputFile: URL,
                                 prompt: String = "") -> [String] {
        let model = model?.trimmingCharacters(in: .whitespacesAndNewlines)
        let chosen = (model?.isEmpty == false && model != AgentModelOption.defaultValue) ? model : nil
        switch drafter {
        case .onDevice:
            return []
        case .claude:
            var args = ["-p", "--output-format", "text", "--tools", "", "--no-session-persistence"]
            if let chosen { args += ["--model", chosen] }
            return args
        case .codex:
            var args = ["exec", "--ephemeral", "--skip-git-repo-check", "--sandbox", "read-only",
                        "--color", "never", "--output-last-message", outputFile.path]
            if let chosen { args += ["--model", chosen] }
            return args + ["-"]
        case .antigravity:
            var args = ["--output-format", "text", "--mode", "plan", "--sandbox", "--disable-slash-commands"]
            if let chosen { args += ["--model", chosen] }
            return args + ["-p=\(prompt)"]
        }
    }

    public static func prompt(for request: PullRequestDraftRequest, diff: String) -> String {
        var lines = [
            "Write a GitHub pull request title and description for the branch “\(request.branch)”, to merge into “\(request.base)”.",
            "Base them only on the commits and diff below. Don’t run tools or commands, and don’t invent issue numbers, test results or details the diff doesn’t show.",
            "Reply with only the pull request: the title on the first line (imperative mood, under 72 characters, no trailing period), then a blank line, then a concise GitHub Markdown description: one or two sentences on what the branch does and why, followed by bullet points for the notable changes.",
            ""
        ]
        if let hint = request.contextHint { lines.append("Context: \(hint)") }
        lines.append("Commits (\(request.commitSubjects.count), newest first):")
        lines += request.commitSubjects.prefix(maxCommits).map { "- \($0)" }
        if !request.files.isEmpty {
            lines.append("Changed files (\(request.files.count)):")
            lines += request.files.prefix(maxFiles).map { "\($0.path) (+\($0.addedLines) -\($0.removedLines))" }
            if request.files.count > maxFiles { lines.append("… and \(request.files.count - maxFiles) more files") }
        }
        let trimmedDiff = truncatedDiff(diff)
        if !trimmedDiff.isEmpty {
            lines += ["", "Diff:", "```diff", trimmedDiff, "```"]
        }
        return lines.joined(separator: "\n")
    }

    static func truncatedDiff(_ diff: String) -> String {
        let utf8 = Array(diff.utf8)
        guard utf8.count > maxDiffBytes else { return diff.trimmingCharacters(in: .newlines) }
        var cut = maxDiffBytes
        while cut > 0, utf8[cut - 1] != UInt8(ascii: "\n") { cut -= 1 }
        return String(decoding: utf8[..<cut], as: UTF8.self) + "[diff truncated]"
    }

    /// The title from the first non-empty line and the rest as the Markdown body; nil without a title.
    public static func parse(_ output: String) -> PullRequestDraftText? {
        var lines = output.replacingOccurrences(of: "\r\n", with: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .components(separatedBy: "\n")
        // A reply wrapped whole in a code fence.
        if let first = lines.first, first.hasPrefix("```"), lines.count > 1,
           lines.last?.trimmingCharacters(in: .whitespaces) == "```" {
            lines = Array(lines.dropFirst().dropLast())
        }
        while let first = lines.first, first.trimmingCharacters(in: .whitespaces).isEmpty { lines.removeFirst() }
        guard let rawTitle = lines.first else { return nil }
        guard let title = CommitMessageValidator.format(subject: stripLabel(stripHeading(rawTitle), labels: ["title"]))
        else { return nil }
        var body = Array(lines.dropFirst())
        while let first = body.first, first.trimmingCharacters(in: .whitespaces).isEmpty { body.removeFirst() }
        if let first = body.first, stripLabel(first, labels: ["description", "body", "summary"]).isEmpty {
            body.removeFirst()
        }
        return PullRequestDraftText(title: title, body: body.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines))
    }

    private static func stripHeading(_ line: String) -> String {
        var text = line.trimmingCharacters(in: .whitespaces)
        while text.hasPrefix("#") { text.removeFirst() }
        return text.trimmingCharacters(in: .whitespaces)
    }

    /// Removes a leading `Title:` / `**Title:**` label; returns "" for a line that is only a label.
    private static func stripLabel(_ line: String, labels: [String]) -> String {
        var text = stripHeading(line)
        let bare = text.replacingOccurrences(of: "*", with: "")
        for label in labels {
            guard bare.lowercased().hasPrefix(label + ":") else { continue }
            text = String(bare.dropFirst(label.count + 1))
            break
        }
        text = text.trimmingCharacters(in: .whitespaces)
        if text.hasPrefix("**"), text.hasSuffix("**"), text.count > 4 { text = String(text.dropFirst(2).dropLast(2)) }
        return text.trimmingCharacters(in: .whitespaces)
    }
}
