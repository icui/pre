import Foundation
import Testing
@testable import EditorCore

@Suite struct GitHubTests {
    @Test func parsesGitHubRemoteURLs() throws {
        let forms = ["git@github.com:icui/pre.git", "ssh://git@github.com/icui/pre", "https://github.com/icui/pre.git",
                     "https://user@github.com/icui/pre", "ssh://git@ssh.github.com:443/icui/pre.git", "github-work:icui/pre.git"]
        for form in forms {
            let repo = try #require(GitHubRepository(remote: "origin", url: form + "\n"), "\(form)")
            #expect(repo == GitHubRepository(remote: "origin", host: "github.com", owner: "icui", name: "pre"), "\(form)")
        }
        let enterprise = try #require(GitHubRepository(remote: "up", url: "https://acme.ghe.com/team/app.git"))
        #expect(enterprise.ghRepository == "acme.ghe.com/team/app")
        #expect(GitHubRepository(remote: "origin", url: "git@gitlab.com:icui/pre.git") == nil)
        #expect(GitHubRepository(remote: "origin", url: "/Users/me/bare.git") == nil)
        #expect(GitHubRepository(remote: "origin", url: "https://github.com/icui") == nil)
    }

    @Test func buildsWebURLs() {
        let repo = GitHubRepository(remote: "origin", host: "github.com", owner: "icui", name: "pre")
        #expect(repo.commitURL("abc123").absoluteString == "https://github.com/icui/pre/commit/abc123")
        #expect(repo.fileURL(ref: "feature/x", path: "Sources/My File.swift", line: 12).absoluteString
                == "https://github.com/icui/pre/blob/feature/x/Sources/My%20File.swift#L12")
        #expect(repo.fileURL(ref: "main", path: "a#b.md").absoluteString == "https://github.com/icui/pre/blob/main/a%23b.md")
        #expect(repo.defaultBranch(symbolicRef: "origin/main\n") == "main")
        #expect(repo.defaultBranch(symbolicRef: "") == nil)
    }

    @Test func selectsUpstreamRemoteFirst() {
        #expect(GitHubRepository.selectedRemote(upstream: "fork/feature", remotes: ["origin", "fork"]) == "fork")
        #expect(GitHubRepository.selectedRemote(upstream: "", remotes: ["origin", "fork"]) == "origin")
        #expect(GitHubRepository.selectedRemote(upstream: "", remotes: ["fork", "up"]) == nil)
        #expect(GitHubRepository.selectedRemote(upstream: "", remotes: []) == nil)
    }

    /// Output recorded from gh 2.103.3.
    @Test func parsesAuthStatus() {
        let signedIn = """
        github.com
          ✓ Logged in to github.com account icui (keyring)
          - Active account: true
          - Git operations protocol: ssh
        """
        #expect(GitHubAccess.parse(outcome: .exited(0), stdout: signedIn, stderr: "") == .signedIn(account: "icui"))
        #expect(GitHubAccess.parse(outcome: .exited(1), stdout: "", stderr: "You are not logged into any accounts on example.com\n")
                == .signedOut("You are not logged into any accounts on example.com"))
        #expect(GitHubAccess.parse(outcome: .failedToLaunch("No such file"), stdout: "", stderr: "") == .missing)
    }

    @Test func readsRecordedPullRequestList() throws {
        let url = try #require(Bundle.module.url(forResource: "pr-list-passing.json", withExtension: nil, subdirectory: "Fixtures/gh"))
        let cli = GitHubRepository(remote: "origin", host: "github.com", owner: "cli", name: "cli")
        let pr = try #require(try GitHubPullRequest.current(fromList: Data(contentsOf: url), repository: cli))
        #expect(pr.state == .open)
        #expect(pr.checks.state == .passing)
        #expect(pr.checks.failed == 0 && pr.checks.total > 0)
        #expect(try GitHubPullRequest.current(fromList: Data("[]".utf8), repository: cli) == nil)
        let fork = GitHubRepository(remote: "origin", host: "github.com", owner: "someone", name: "cli")
        #expect(try GitHubPullRequest.current(fromList: Data(contentsOf: url), repository: fork) == nil)
    }

    @Test func prefersOpenPullRequestAndRollsUpChecks() throws {
        let json = """
        [{"number":9,"title":"Fork","state":"OPEN","isDraft":false,"url":"https://github.com/o/r/pull/9","headRepositoryOwner":{"login":"contributor"}},
         {"number":3,"title":"Old","state":"CLOSED","isDraft":false,"url":"https://github.com/o/r/pull/3","headRepositoryOwner":{"login":"o"},"statusCheckRollup":[]},
         {"number":7,"headRepositoryOwner":{"login":"O"},"title":"New","state":"OPEN","isDraft":true,"url":"https://github.com/o/r/pull/7","headRefName":"b","baseRefName":"main",
          "statusCheckRollup":[
            {"__typename":"CheckRun","status":"COMPLETED","conclusion":"SUCCESS"},
            {"__typename":"CheckRun","status":"IN_PROGRESS","conclusion":""},
            {"__typename":"CheckRun","status":"COMPLETED","conclusion":"SKIPPED"},
            {"__typename":"StatusContext","state":"PENDING"}]}]
        """
        let repo = GitHubRepository(remote: "origin", host: "github.com", owner: "o", name: "r")
        let pr = try #require(try GitHubPullRequest.current(fromList: Data(json.utf8), repository: repo))
        #expect(pr.number == 7 && pr.isDraft && pr.stateTitle == "Draft")
        #expect(pr.checks == GitHubChecks(passed: 1, failed: 0, pending: 2, skipped: 1))
        #expect(pr.checks.state == .pending)

        var failing = GitHubChecks()
        failing.add(status: "COMPLETED", conclusion: "TIMED_OUT", state: nil)
        failing.add(status: nil, conclusion: nil, state: "ERROR")
        failing.add(status: "COMPLETED", conclusion: "SUCCESS", state: nil)
        #expect(failing.state == .failing && failing.summary == "2 of 3 checks failed")
    }

    @Test func createArgumentsKeepTitleAsValue() {
        let repo = GitHubRepository(remote: "origin", host: "github.com", owner: "o", name: "r")
        var draft = GitHubPullRequestDraft(title: "  -x Fix  ", body: "- a", base: "main", isDraft: true)
        #expect(draft.createArguments(repository: repo, branch: "feat") ==
                ["pr", "create", "--repo", "github.com/o/r", "--head=feat", "--title=-x Fix", "--body-file", "-",
                 "--base=main", "--draft"])
        #expect(draft.blocker(branch: "feat") == nil)
        #expect(draft.blocker(branch: "main") != nil)
        #expect(draft.blocker(branch: "(detached)") != nil)
        draft.title = " "
        #expect(draft.blocker(branch: "feat") == "Enter a title.")
        #expect(GitHubPullRequestDraft.createdURL(stdout: "Creating pull request…\nhttps://github.com/o/r/pull/9\n")?.absoluteString
                == "https://github.com/o/r/pull/9")
    }

    @Test func validatesPullRequestDraftText() throws {
        let draft = try #require(PullRequestDraftValidator.format(
            title: "\"Add GitHub pull requests.\"",
            bullets: ["- Show the branch's PR", "• show the branch's pr", "", "Add Create Pull Request"]))
        #expect(draft.title == "Add GitHub pull requests")
        #expect(draft.body == "- Show the branch's PR\n- Add Create Pull Request")
        #expect(PullRequestDraftValidator.format(title: "  ", bullets: ["x"]) == nil)
    }
}
