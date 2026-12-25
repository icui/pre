import Foundation
import Testing
@testable import EditorCore
@testable import PreAgents

@Suite struct PullRequestCLIDraftTests {
    @Test func parsesTitleAndBody() throws {
        let text = try #require(PullRequestCLIDraft.parse("Add PR drafting with agent CLIs\n\nLets Claude Code or Codex draft.\n\n- New setting\n- Error in popover\n"))
        #expect(text.title == "Add PR drafting with agent CLIs")
        #expect(text.body == "Lets Claude Code or Codex draft.\n\n- New setting\n- Error in popover")
    }

    @Test func stripsFenceHeadingAndLabels() throws {
        let reply = "```markdown\n# **Title:** Fix sidebar scroll offset.\n\n**Description:**\n- Keeps the row visible\n```"
        let text = try #require(PullRequestCLIDraft.parse(reply))
        #expect(text.title == "Fix sidebar scroll offset")
        #expect(text.body == "- Keeps the row visible")
    }

    @Test func titleOnlyAndEmpty() {
        #expect(PullRequestCLIDraft.parse("  \n\"Rename task runner\"\n") == PullRequestDraftText(title: "Rename task runner", body: ""))
        #expect(PullRequestCLIDraft.parse(" \n\n") == nil)
    }

    @Test func argumentsAndDiffTruncation() {
        let out = URL(filePath: "/tmp/out.txt")
        #expect(PullRequestCLIDraft.arguments(for: .claude, model: "default", outputFile: out)
            == ["-p", "--output-format", "text", "--tools", "", "--no-session-persistence"])
        #expect(PullRequestCLIDraft.arguments(for: .codex, model: "gpt-5", outputFile: out)
            == ["exec", "--ephemeral", "--skip-git-repo-check", "--sandbox", "read-only", "--color", "never",
                "--output-last-message", "/tmp/out.txt", "--model", "gpt-5", "-"])
        #expect(PullRequestCLIDraft.arguments(for: .antigravity, model: "default", outputFile: out, prompt: "Draft PR")
            == ["--output-format", "text", "--mode", "plan", "--sandbox", "--disable-slash-commands", "-p=Draft PR"])
        #expect(PullRequestCLIDraft.arguments(for: .antigravity, model: "gemini-4-neon", outputFile: out, prompt: "Draft PR")
            == ["--output-format", "text", "--mode", "plan", "--sandbox", "--disable-slash-commands",
                "--model", "gemini-4-neon", "-p=Draft PR"])
        let diff = String(repeating: "+line of text\n", count: 10_000)
        let cut = PullRequestCLIDraft.truncatedDiff(diff)
        #expect(cut.utf8.count <= PullRequestCLIDraft.maxDiffBytes + 20)
        #expect(cut.hasSuffix("+line of text\n[diff truncated]"))
    }
}
