import Foundation
import Testing
@testable import EditorCore
@testable import PreAgents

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
        #expect(enterprise.loginCommand == "gh auth login --hostname acme.ghe.com")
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
        #expect(pr.checks.passed == 1 && pr.checks.failed == 0 && pr.checks.pending == 2 && pr.checks.skipped == 1)
        #expect(pr.checks.state == .pending)

        let raws: [(String?, String?, String?)] = [("COMPLETED", "TIMED_OUT", nil), (nil, nil, "ERROR"), ("COMPLETED", "SUCCESS", nil)]
        let failing = GitHubChecks(raws
            .enumerated().map { index, raw in
                let (result, detail) = GitHubCheck.result(status: raw.0, conclusion: raw.1, state: raw.2)
                return GitHubCheck(id: "\(index)", name: "c\(index)", result: result, detail: detail)
            })
        #expect(failing.state == .failing && failing.summary == "2 of 3 checks failed")
        #expect(failing.items.first?.resultTitle == "Timed out")
    }

    @Test func listsChecksWithActionsJobs() throws {
        let url = try #require(Bundle.module.url(forResource: "pr-list-checks.json", withExtension: nil, subdirectory: "Fixtures/gh"))
        let repo = GitHubRepository(remote: "origin", host: "github.com", owner: "fixture", name: "repo")
        let pr = try #require(try GitHubPullRequest.current(fromList: Data(contentsOf: url), repository: repo))
        let items = pr.checks.items
        #expect(items.map(\.name) == ["build (macos-latest)", "ci/external", "lint", "test", "CodeQL"])
        #expect(items.map(\.hasLog) == [true, false, false, false, false])
        let build = items[0]
        #expect(build.workflowName == "CI")
        #expect(build.actionsJob == GitHubCheck.ActionsJob(repository: "github.com/fixture/repo", runID: "100", jobID: "202"))
        #expect(GitHubCheck.logArguments(try #require(build.actionsJob))
                == ["run", "view", "--repo", "github.com/fixture/repo", "--job", "202", "--log-failed"])
        #expect(items[1].url?.absoluteString == "https://ci.example.com/builds/77" && items[1].actionsJob == nil)
        #expect(items[4].workflowName == nil && items[4].resultTitle == "Neutral")

        // The recorded cli/cli rollup: Actions jobs have logs once failed, the CodeQL app check never does.
        let cliURL = try #require(Bundle.module.url(forResource: "pr-list-passing.json", withExtension: nil, subdirectory: "Fixtures/gh"))
        let cli = GitHubRepository(remote: "origin", host: "github.com", owner: "cli", name: "cli")
        let cliChecks = try #require(try GitHubPullRequest.current(fromList: Data(contentsOf: cliURL), repository: cli)).checks.items
        #expect(cliChecks.filter { $0.actionsJob != nil }.count == 10)
        #expect(cliChecks.first { $0.name == "CodeQL" }?.actionsJob == nil)
    }

    @Test func cleansFailedStepLogAndBuildsChatAttachment() throws {
        let url = try #require(Bundle.module.url(forResource: "202.txt", withExtension: nil, subdirectory: "Fixtures/gh/logs"))
        let log = GitHubCheckLog.clean(try String(contentsOf: url, encoding: .utf8))
        #expect(log == """
            ── Run swift build ──
            Run swift build
            swift build
            Sources/App/Parser.swift:12:5: error: cannot find 'tokn' in scope
            ##[error]Process completed with exit code 1.
            """)
        #expect(GitHubCheckLog.clean("plain line\nanother") == "plain line\nanother")

        let check = GitHubCheck(id: "1", name: "build", workflowName: "CI", result: .failed, detail: "FAILURE",
                                url: URL(string: "https://github.com/o/r/actions/runs/1/job/2"))
        let attachment = ChatAttachment.failingCheck(check, log: log, pullRequestNumber: 42)
        #expect(attachment.kind == .check && attachment.title == "Check · build")
        #expect(attachment.text.hasPrefix("Failing GitHub Actions check “CI / build” (failed) on pull request #42."))
        #expect(attachment.text.hasSuffix("exit code 1."))
        let long = ChatAttachment.failingCheck(check, log: String(repeating: "x\n", count: 20_000) + "END", pullRequestNumber: nil,
                                               limit: 1_000)
        #expect(long.text.count <= 1_000 && long.text.hasSuffix("END") && long.text.contains("earlier lines omitted"))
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

    @Test func parsesReviewThreadsFromGraphQL() throws {
        let json = """
        {
          "data": {
            "repository": {
              "pullRequest": {
                "reviewThreads": {
                  "nodes": [
                    {
                      "id": "t-bot-multi",
                      "isResolved": false,
                      "isOutdated": false,
                      "path": "Sources/App.swift",
                      "line": 18,
                      "startLine": 12,
                      "originalLine": 18,
                      "originalStartLine": 12,
                      "diffSide": "RIGHT",
                      "comments": {
                        "nodes": [
                          {
                            "id": "c1",
                            "body": "Avoid force unwrapping here.",
                            "createdAt": "2026-12-06T10:00:00Z",
                            "url": "https://github.com/o/r/pull/42#discussion_r1",
                            "author": { "__typename": "Bot", "login": "copilot-pull-request-reviewer" }
                          }
                        ]
                      }
                    },
                    {
                      "id": "t-human-resolved",
                      "isResolved": true,
                      "isOutdated": true,
                      "path": "Sources/App.swift",
                      "line": null,
                      "startLine": null,
                      "originalLine": 5,
                      "originalStartLine": null,
                      "diffSide": "RIGHT",
                      "comments": {
                        "nodes": [
                          {
                            "id": "c2",
                            "body": "Rename this helper.",
                            "createdAt": "2026-12-06T09:00:00Z",
                            "url": "https://github.com/o/r/pull/42#discussion_r2",
                            "author": { "__typename": "User", "login": "alice" }
                          },
                          {
                            "id": "c3",
                            "body": "Done in the latest commit.",
                            "createdAt": "2026-12-06T09:30:00Z",
                            "url": "https://github.com/o/r/pull/42#discussion_r3",
                            "author": { "__typename": "User", "login": "bob" }
                          }
                        ]
                      }
                    },
                    {
                      "id": "t-bot-suffix",
                      "isResolved": false,
                      "isOutdated": false,
                      "path": "README.md",
                      "line": 3,
                      "startLine": 3,
                      "diffSide": "LEFT",
                      "comments": {
                        "nodes": [
                          {
                            "id": "c4",
                            "body": "Fix typo.",
                            "createdAt": "2026-12-06T11:00:00Z",
                            "url": null,
                            "author": { "__typename": "User", "login": "coderabbitai[bot]" }
                          }
                        ]
                      }
                    },
                    null
                  ]
                }
              }
            }
          }
        }
        """
        let threads = try GitHubReviewThread.parse(graphQLData: Data(json.utf8))
        #expect(threads.count == 3)
        // Sorted by path, then line: README.md:3, Sources/App.swift:5, Sources/App.swift:12-18
        let readme = threads[0]
        #expect(readme.id == "t-bot-suffix")
        #expect(readme.isFromBot == true)
        #expect(readme.startLine == nil && readme.line == 3)
        #expect(readme.lineLabel == "L3")
        #expect(readme.diffSide == .left)

        let resolved = threads[1]
        #expect(resolved.id == "t-human-resolved")
        #expect(resolved.isResolved == true && resolved.isOutdated == true)
        #expect(resolved.isFromBot == false)
        #expect(resolved.line == 5 && resolved.targetLine == 5)
        #expect(resolved.comments.count == 2)

        let multi = threads[2]
        #expect(multi.id == "t-bot-multi")
        #expect(multi.isFromBot == true && multi.isResolved == false)
        #expect(multi.lineRange == 12...18)
        #expect(multi.lineLabel == "L12–18")
        #expect(multi.locationLabel == "Sources/App.swift:12–18")

        let repo = GitHubRepository(remote: "origin", host: "github.com", owner: "o", name: "r")
        let args = GitHubReviewThread.fetchArguments(repository: repo, pullRequestNumber: 42)
        #expect(args.prefix(4) == ["api", "graphql", "--hostname", "github.com"])
        #expect(args.contains("number=42"))
    }

    @Test func buildsReviewCommentChatAttachment() {
        let thread = GitHubReviewThread(
            id: "t1",
            path: "Sources/EditorCore/GitHub.swift",
            startLine: 10,
            line: 14,
            isResolved: false,
            comments: [
                GitHubReviewComment(id: "c1", author: "copilot", isBot: true, body: "Check nil case."),
                GitHubReviewComment(id: "c2", author: "alice", isBot: false, body: "Agreed, let's guard.")
            ]
        )
        let attachment = ChatAttachment.reviewComment(
            thread,
            pullRequestNumber: 42,
            codeSnippet: "10: let x = value\n11: return x"
        )
        #expect(attachment.kind == .reviewComment)
        #expect(attachment.path == "Sources/EditorCore/GitHub.swift")
        #expect(attachment.title == "GitHub.swift:10–14 · copilot [bot]")
        #expect(attachment.text.contains("PR #42 review comment on Sources/EditorCore/GitHub.swift:10–14 (unresolved)."))
        #expect(attachment.text.contains("@copilot [bot]:\nCheck nil case."))
        #expect(attachment.text.contains("@alice:\nAgreed, let's guard."))
        #expect(attachment.text.contains("Referenced code (L10–14):\n10: let x = value"))
    }

    @Test func parsesReviewThreadAndCommentPagination() throws {
        let pageJSON = """
        {
          "data": {
            "repository": {
              "pullRequest": {
                "reviewThreads": {
                  "pageInfo": { "hasNextPage": true, "endCursor": "cursor-threads-1" },
                  "nodes": [
                    {
                      "id": "t-long",
                      "isResolved": false,
                      "isOutdated": false,
                      "path": "Sources/App.swift",
                      "line": 10,
                      "diffSide": "RIGHT",
                      "comments": {
                        "pageInfo": { "hasNextPage": true, "endCursor": "cursor-comments-1" },
                        "nodes": [
                          { "id": "c1", "body": "First comment", "author": { "__typename": "User", "login": "alice" } }
                        ]
                      }
                    }
                  ]
                }
              }
            }
          }
        }
        """
        let page = try GitHubReviewThread.parsePage(graphQLData: Data(pageJSON.utf8))
        #expect(page.threads.count == 1)
        #expect(page.nextCursor == "cursor-threads-1")
        #expect(page.truncatedCommentCursors == ["t-long": "cursor-comments-1"])

        let repo = GitHubRepository(remote: "origin", host: "github.com", owner: "o", name: "r")
        let nextArgs = GitHubReviewThread.fetchArguments(repository: repo, pullRequestNumber: 42, after: "cursor-threads-1")
        #expect(nextArgs.contains("after=cursor-threads-1"))

        let commentsArgs = GitHubReviewThread.fetchCommentsArguments(repository: repo, threadID: "t-long", after: "cursor-comments-1")
        #expect(commentsArgs.contains("id=t-long"))
        #expect(commentsArgs.contains("after=cursor-comments-1"))

        let commentsJSON = """
        {
          "data": {
            "node": {
              "comments": {
                "pageInfo": { "hasNextPage": false, "endCursor": "cursor-comments-2" },
                "nodes": [
                  { "id": "c2", "body": "Latest reply", "author": { "__typename": "Bot", "login": "reviewer" } }
                ]
              }
            }
          }
        }
        """
        let commentsPage = try GitHubReviewThread.parseCommentsPage(graphQLData: Data(commentsJSON.utf8))
        #expect(commentsPage.nextCursor == nil)
        #expect(commentsPage.comments.count == 1)
        #expect(commentsPage.comments[0].body == "Latest reply" && commentsPage.comments[0].isBot == true)
    }

    @Test func parsesRepositoryPRListIssuesAndConversationComments() throws {
        let prsJSON = """
        [
          {
            "number": 12,
            "title": "Add GitHub pane",
            "state": "OPEN",
            "isDraft": false,
            "url": "https://github.com/o/r/pull/12",
            "headRefName": "github-pane",
            "headRepositoryOwner": { "login": "contributor" },
            "baseRefName": "main",
            "author": { "login": "contributor" },
            "body": "Adds a dedicated GitHub pane.",
            "updatedAt": "2026-12-07T18:00:00Z",
            "statusCheckRollup": []
          }
        ]
        """
        let prs = try GitHubPullRequest.parseList(data: Data(prsJSON.utf8))
        #expect(prs.count == 1)
        #expect(prs[0].number == 12)
        #expect(prs[0].author == "contributor")
        #expect(prs[0].body == "Adds a dedicated GitHub pane.")

        let issuesJSON = """
        [
          {
            "number": 7,
            "title": "Support dark mode icons",
            "state": "OPEN",
            "url": "https://github.com/o/r/issues/7",
            "author": { "login": "alice" },
            "body": "Icons look dim in dark mode.",
            "labels": [{ "name": "ui", "color": "0e8a16" }],
            "updatedAt": "2026-12-07T17:00:00Z",
            "comments": [{ "id": "ic1" }, { "id": "ic2" }]
          }
        ]
        """
        let issues = try GitHubIssue.parseList(data: Data(issuesJSON.utf8))
        #expect(issues.count == 1)
        #expect(issues[0].number == 7)
        #expect(issues[0].author == "alice")
        #expect(issues[0].labels.map(\.name) == ["ui"])
        #expect(issues[0].commentsCount == 2)

        let conversationJSON = """
        {
          "data": {
            "repository": {
              "pullRequest": {
                "comments": {
                  "nodes": [
                    {
                      "id": "c1",
                      "body": "Looks promising!",
                      "createdAt": "2026-12-07T18:05:00Z",
                      "url": "https://github.com/o/r/pull/12#issuecomment-1",
                      "author": { "__typename": "User", "login": "bob" }
                    }
                  ]
                },
                "reviews": {
                  "nodes": [
                    {
                      "id": "r1",
                      "body": "",
                      "state": "COMMENTED",
                      "submittedAt": "2026-12-07T18:01:00Z",
                      "author": { "__typename": "User", "login": "bob" }
                    },
                    {
                      "id": "r2",
                      "body": "Ship it!",
                      "state": "APPROVED",
                      "submittedAt": "2026-12-07T18:10:00Z",
                      "url": "https://github.com/o/r/pull/12#pullrequestreview-2",
                      "author": { "__typename": "User", "login": "carol" }
                    }
                  ]
                },
                "reviewThreads": { "nodes": [] }
              }
            }
          }
        }
        """
        let page = try GitHubReviewThread.parsePage(graphQLData: Data(conversationJSON.utf8))
        #expect(page.conversationComments.count == 2)
        #expect(page.conversationComments[0].id == "c1" && page.conversationComments[0].reviewStateTitle == nil)
        #expect(page.conversationComments[1].id == "r2" && page.conversationComments[1].reviewStateTitle == "Approved")
    }

    @Test func partitionsRelatedPullRequestsAndIssuesForBranch() {
        let baseURL = URL(string: "https://github.com/o/r")!
        let currentPR = GitHubPullRequest(
            number: 108,
            title: "Fix sidebar scroll lag",
            state: .open,
            isDraft: false,
            url: baseURL.appending(path: "pull/108"),
            headRefName: "fix/42-sidebar-scroll",
            baseRefName: "main",
            checks: GitHubChecks(),
            body: "Fixes #42\nFollow-up to #99"
        )
        let stackedPR = GitHubPullRequest(
            number: 110,
            title: "Add sidebar scroll tests",
            state: .open,
            isDraft: true,
            url: baseURL.appending(path: "pull/110"),
            headRefName: "test/sidebar-scroll",
            baseRefName: "fix/42-sidebar-scroll",
            checks: GitHubChecks()
        )
        let referencedPR = GitHubPullRequest(
            number: 99,
            title: "Refactor layout engine",
            state: .open,
            isDraft: false,
            url: baseURL.appending(path: "pull/99"),
            headRefName: "refactor/layout",
            baseRefName: "main",
            checks: GitHubChecks()
        )
        let unrelatedPR = GitHubPullRequest(
            number: 105,
            title: "Update documentation links",
            state: .open,
            isDraft: false,
            url: baseURL.appending(path: "pull/105"),
            headRefName: "docs/links",
            baseRefName: "main",
            checks: GitHubChecks()
        )

        let context = GitHubBranchContext(
            branch: "fix/42-sidebar-scroll",
            defaultBranch: "main",
            currentPullRequest: currentPR,
            commitMessages: ["Fix scroll offset in sidebar (#42)"],
            changedPaths: ["Sources/Pre/SidebarView.swift"]
        )

        let prPartition = GitHubBranchRelevance.partitionPullRequests(
            [unrelatedPR, referencedPR, stackedPR, currentPR],
            context: context
        )
        #expect(prPartition.related.map(\.number) == [108, 110, 99])
        #expect(prPartition.others.map(\.number) == [105])

        let linkedIssue = GitHubIssue(
            number: 42,
            title: "Sidebar freezes when scrolling",
            state: .open,
            url: baseURL.appending(path: "issues/42"),
            author: "alice"
        )
        let fileIssue = GitHubIssue(
            number: 77,
            title: "Crash in SidebarView.swift on resize",
            state: .open,
            url: baseURL.appending(path: "issues/77"),
            author: "bob"
        )
        let topicIssue = GitHubIssue(
            number: 80,
            title: "Sidebar scroll position resets after filter",
            state: .open,
            url: baseURL.appending(path: "issues/80"),
            author: "carol"
        )
        let unrelatedIssue = GitHubIssue(
            number: 81,
            title: "Add dark mode theme",
            state: .open,
            url: baseURL.appending(path: "issues/81"),
            author: "dave"
        )

        let issuePartition = GitHubBranchRelevance.partitionIssues(
            [unrelatedIssue, topicIssue, fileIssue, linkedIssue],
            context: context
        )
        #expect(issuePartition.related.map(\.number) == [42, 77, 80])
        #expect(issuePartition.others.map(\.number) == [81])

        // Default branch with no local changes produces no related section.
        let mainContext = GitHubBranchContext(branch: "main", defaultBranch: "main")
        #expect(GitHubBranchRelevance.partitionPullRequests([unrelatedPR, currentPR], context: mainContext).related.isEmpty)
        #expect(GitHubBranchRelevance.partitionIssues([linkedIssue, unrelatedIssue], context: mainContext).related.isEmpty)

        // Single-keyword feature branch still matches items containing that keyword.
        let singleKeywordContext = GitHubBranchContext(branch: "feat/worktrees", defaultBranch: "main")
        let worktreeIssue = GitHubIssue(
            number: 12,
            title: "Support git worktrees in workspace",
            state: .open,
            url: baseURL.appending(path: "issues/12"),
            author: "alice"
        )
        let singlePartition = GitHubBranchRelevance.partitionIssues([unrelatedIssue, worktreeIssue], context: singleKeywordContext)
        #expect(singlePartition.related.map(\.number) == [12])
        #expect(singlePartition.others.map(\.number) == [81])

        // Fork PRs sharing a branch name (e.g. contributor's `develop`) must not match the repo's `develop`.
        let forkDevelopPR = GitHubPullRequest(
            number: 201,
            title: "Fix unrelated typos",
            state: .open,
            isDraft: false,
            url: baseURL.appending(path: "pull/201"),
            headRefName: "develop",
            headRepositoryOwner: "contributor",
            baseRefName: "main",
            checks: GitHubChecks()
        )
        let ownDevelopPR = GitHubPullRequest(
            number: 202,
            title: "Release candidate",
            state: .open,
            isDraft: false,
            url: baseURL.appending(path: "pull/202"),
            headRefName: "develop",
            headRepositoryOwner: "o",
            baseRefName: "main",
            checks: GitHubChecks()
        )
        let developContext = GitHubBranchContext(branch: "develop", repositoryOwner: "o", defaultBranch: "main")
        let developPartition = GitHubBranchRelevance.partitionPullRequests([forkDevelopPR, ownDevelopPR], context: developContext)
        #expect(developPartition.related.map(\.number) == [202])
        #expect(developPartition.others.map(\.number) == [201])

        // Version numbers in branch names must not match unrelated issues, while leading/explicit numbers still do.
        #expect(GitHubBranchRelevance.extractBranchNumbers(from: "swift-6-migration").isEmpty)
        #expect(GitHubBranchRelevance.extractBranchNumbers(from: "bump-node-20").isEmpty)
        #expect(GitHubBranchRelevance.extractBranchNumbers(from: "release/1.4").isEmpty)
        #expect(GitHubBranchRelevance.extractBranchNumbers(from: "42-fix-login") == [42])
        #expect(GitHubBranchRelevance.extractBranchNumbers(from: "fix/42-sidebar-scroll") == [42])
        #expect(GitHubBranchRelevance.extractBranchNumbers(from: "feat/issue-99-cache") == [99])
    }
}
