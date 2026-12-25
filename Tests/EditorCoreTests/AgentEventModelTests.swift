import Darwin
import Foundation
import Testing
@testable import EditorCore
@testable import PreAgents

@Suite("Agent spike fixtures and common event model")
struct AgentEventModelTests {

    private func fixtureData(_ name: String) throws -> Data {
        let url = try #require(
            Bundle.module.url(forResource: name, withExtension: nil, subdirectory: "Fixtures/AgentSpike"),
            "Missing fixture \(name)"
        )
        return try Data(contentsOf: url)
    }

    private func fixtureText(_ name: String) throws -> String {
        let data = try fixtureData(name)
        return try #require(String(data: data, encoding: .utf8))
    }

    private func replayLines<P: AgentStreamParser>(
        parser: P,
        stdout: String,
        stderr: String = "",
        outcome: ProcessOutcome
    ) -> [AgentEvent] {
        var parser = parser
        var events: [AgentEvent] = []
        for line in stdout.split(separator: "\n", omittingEmptySubsequences: false) {
            events.append(contentsOf: parser.parseStdoutLine(String(line)))
        }
        for line in stderr.split(separator: "\n", omittingEmptySubsequences: false) {
            events.append(contentsOf: parser.parseStderrLine(String(line)))
        }
        events.append(contentsOf: parser.finish(outcome: outcome))
        return events
    }

    private func replayChunked<P: AgentStreamParser>(
        parser: P,
        stdout: Data,
        stderr: Data = Data(),
        chunkSize: Int,
        outcome: ProcessOutcome
    ) -> [AgentEvent] {
        var decoder = AgentStreamDecoder(parser: parser)
        var events: [AgentEvent] = []
        var offset = 0
        while offset < stdout.count {
            let end = min(offset + chunkSize, stdout.count)
            events.append(contentsOf: decoder.appendStdout(stdout[offset..<end]))
            offset = end
        }
        offset = 0
        while offset < stderr.count {
            let end = min(offset + chunkSize, stderr.count)
            events.append(contentsOf: decoder.appendStderr(stderr[offset..<end]))
            offset = end
        }
        events.append(contentsOf: decoder.finish(outcome: outcome))
        return events
    }

    // MARK: - Codex live fixtures

    @Test("Replays live Codex start, command, file edit and usage")
    func codexStartEdit() throws {
        let events = replayLines(
            parser: CodexExecEventParser(),
            stdout: try fixtureText("codex-start-edit.jsonl"),
            outcome: .exited(0)
        )

        #expect(events.contains(.sessionStarted(
            sessionID: "01a20976-3548-7bf3-aec3-430d76b25fb5",
            model: nil,
            permissionMode: nil
        )))
        #expect(events.contains(.turnStarted(turnID: nil)))
        #expect(events.contains(.toolCompleted(AgentToolActivity(
            id: "item_1",
            name: "command_execution",
            summary: "/bin/zsh -lc 'cat hello.txt'",
            status: .completed,
            output: "hello\nworld\n",
            exitCode: 0,
            isError: false
        ))))
        #expect(events.contains(.fileEdited([
            AgentFileEdit(path: "/workspace/repo/hello.txt", kind: .update)
        ])))
        #expect(events.contains(.assistantMessage(
            messageID: "item_3",
            text: "Added `spike` as the third line in hello.txt."
        )))
        #expect(events.contains(.turnCompleted(
            summary: nil,
            usage: AgentUsage(inputTokens: 50084, outputTokens: 140, cachedInputTokens: 41216, costUSD: nil)
        )))

        var state = AgentRunState()
        state.apply(events)
        #expect(state.sessionID == "01a20976-3548-7bf3-aec3-430d76b25fb5")
        #expect(!state.isRunning)
        #expect(state.touchedFiles == ["/workspace/repo/hello.txt"])
        #expect(state.badge == .review)
        state.markEditsReviewed()
        #expect(state.badge == .done)
    }

    @Test("Replays live Codex resume on existing thread ID")
    func codexResume() throws {
        let events = replayLines(
            parser: CodexExecEventParser(),
            stdout: try fixtureText("codex-resume.jsonl"),
            outcome: .exited(0)
        )

        #expect(events.contains(.sessionStarted(
            sessionID: "01a20976-3548-7bf3-aec3-430d76b25fb5",
            model: nil,
            permissionMode: nil
        )))
        #expect(events.contains(.assistantMessage(messageID: "item_0", text: "spike")))

        var state = AgentRunState()
        state.apply(events)
        #expect(state.badge == .done)
        #expect(state.touchedFiles.isEmpty)
    }

    @Test("Replays live Codex failed command execution")
    func codexToolFail() throws {
        let events = replayLines(
            parser: CodexExecEventParser(),
            stdout: try fixtureText("codex-tool-fail.jsonl"),
            outcome: .exited(0)
        )

        #expect(events.contains(.toolCompleted(AgentToolActivity(
            id: "item_1",
            name: "command_execution",
            summary: "/bin/zsh -lc 'ls nonexistent-spike-file'",
            status: .failed,
            output: "ls: nonexistent-spike-file: No such file or directory\n",
            exitCode: 1,
            isError: true
        ))))

        var state = AgentRunState()
        state.apply(events)
        #expect(state.badge == .done)
    }

    @Test("Replays live Codex read-only sandbox refusal")
    func codexSandboxDenied() throws {
        let events = replayLines(
            parser: CodexExecEventParser(),
            stdout: try fixtureText("codex-sandbox-denied.jsonl"),
            outcome: .exited(0)
        )

        #expect(events.contains(.assistantMessage(
            messageID: "item_1",
            text: "The command failed with “operation not permitted,” so blocked.txt was not created."
        )))
        #expect(events.last == .turnCompleted(
            summary: nil,
            usage: AgentUsage(inputTokens: 32578, outputTokens: 70, cachedInputTokens: 28416, costUSD: nil)
        ))
    }

    @Test("Replays live Codex missing login with stderr and classifies 401 as missingLogin")
    func codexMissingLogin() throws {
        let events = replayLines(
            parser: CodexExecEventParser(),
            stdout: try fixtureText("codex-missing-login.jsonl"),
            stderr: try fixtureText("codex-missing-login.stderr"),
            outcome: .exited(1)
        )

        let failures = events.compactMap { event -> (AgentFailureKind, String)? in
            if case let .failed(kind, message) = event { return (kind, message) }
            return nil
        }
        #expect(failures.count == 1)
        #expect(failures.first?.0 == .missingLogin)
        #expect(failures.first?.1.contains("401 Unauthorized") == true)

        var state = AgentRunState()
        state.apply(events)
        #expect(state.badge == .failed)
        #expect(state.stderrLines.count == 7)
        #expect(!state.warnings.isEmpty)
    }

    @Test("Replays live Codex cancellation on SIGTERM mid-command")
    func codexCancellation() throws {
        let stdout = try fixtureText("codex-cancel.jsonl")
        for outcome in [ProcessOutcome.signaled(SIGTERM), ProcessOutcome.cancelled] {
            let events = replayLines(parser: CodexExecEventParser(), stdout: stdout, outcome: outcome)
            #expect(events.contains(.toolStarted(AgentToolActivity(
                id: "item_1",
                name: "command_execution",
                summary: "/bin/zsh -lc 'sleep 10 && echo done'",
                status: .running
            ))))
            #expect(events.last == .cancelled(message: nil))

            var state = AgentRunState()
            state.apply(events)
            #expect(!state.isRunning)
            #expect(state.wasCancelled)
            #expect(state.badge == .done)
        }
    }

    @Test("Replays live Codex app-server approval request, resolution, streaming deltas and completion")
    func codexAppServerApproval() throws {
        let stdout = try fixtureText("codex-appserver-approval.jsonl")
        let events = replayLines(parser: CodexAppServerEventParser(), stdout: stdout, outcome: .exited(0))

        var state = AgentRunState()
        var sawNeedsYou = false
        var sawRunningAfterResolve = false
        var streamedText = ""

        for event in events {
            state.apply(event)
            if case .approvalRequested(let req) = event {
                #expect(req.id == "0")
                #expect(req.kind == .command)
                #expect(req.toolName == "Command")
                #expect(req.summary == "/bin/zsh -lc 'echo approved-ok'")
                #expect(state.badge == .needsYou)
                sawNeedsYou = true
            }
            if case .approvalResolved(let id) = event {
                #expect(id == "0")
                #expect(state.badge == .running)
                sawRunningAfterResolve = true
            }
            if case .assistantTextDelta(_, let text) = event {
                streamedText += text
            }
        }

        #expect(sawNeedsYou)
        #expect(sawRunningAfterResolve)
        #expect(streamedText == "approved-ok")
        #expect(state.sessionID == "01a20978-48a7-7303-ad1b-1d47382ab26b")
        #expect(state.badge == .done)
    }

    // MARK: - Claude fixtures

    @Test("Replays live Claude missing login and emits single missingLogin failure")
    func claudeMissingLogin() throws {
        let events = replayLines(
            parser: ClaudeStreamEventParser(),
            stdout: try fixtureText("claude-missing-login.jsonl"),
            outcome: .exited(1)
        )

        #expect(events.contains(.sessionStarted(
            sessionID: "8e0981bc-74d3-40a3-a1b1-b7de3cb02daf",
            model: "claude-opus-5-5",
            permissionMode: "default"
        )))
        let failures = events.compactMap { event -> (AgentFailureKind, String)? in
            if case let .failed(kind, message) = event { return (kind, message) }
            return nil
        }
        #expect(failures.count == 1)
        #expect(failures.first?.0 == .missingLogin)
        #expect(failures.first?.1 == "Not logged in · Please run /login")

        var state = AgentRunState()
        state.apply(events)
        #expect(state.badge == .failed)
    }

    @Test("Replays live Claude tool use (Read) followed by 429 rate limit")
    func claudeToolAndRateLimit() throws {
        let events = replayLines(
            parser: ClaudeStreamEventParser(),
            stdout: try fixtureText("claude-tool-and-rate-limit.jsonl"),
            outcome: .exited(1)
        )

        #expect(events.contains(.sessionStarted(
            sessionID: "28b77b21-ea4a-48ae-9561-b3406a74bb4e",
            model: "claude-opus-5-5",
            permissionMode: "acceptEdits"
        )))
        #expect(events.contains(.toolStarted(AgentToolActivity(
            id: "toolu_01UgWZf1SdxxERcmLW4etb1p",
            name: "Read",
            summary: "/workspace/repo/hello.txt",
            status: .running
        ))))
        #expect(events.contains(.toolCompleted(AgentToolActivity(
            id: "toolu_01UgWZf1SdxxERcmLW4etb1p",
            name: "Read",
            summary: "/workspace/repo/hello.txt",
            status: .completed,
            output: "1\thello\n2\tworld\n3\t",
            isError: false
        ))))
        #expect(events.contains(.warning("Claude rate limit warning (99% of window used).")))

        let failures = events.compactMap { event -> (AgentFailureKind, String)? in
            if case let .failed(kind, message) = event { return (kind, message) }
            return nil
        }
        #expect(failures.count == 1)
        #expect(failures.first?.0 == .rateLimited)
    }

    @Test("Replays live Claude initialize control_response followed by SIGTERM exit 143")
    func claudeInitAndCancel() throws {
        let stdout = try fixtureText("claude-init-cancel.jsonl")
        for outcome in [ProcessOutcome.exited(143), ProcessOutcome.cancelled] {
            let events = replayLines(parser: ClaudeStreamEventParser(), stdout: stdout, outcome: outcome)
            // The initialize response reports the installed models, then the stop.
            guard case let .modelsReported(models)? = events.first else {
                Issue.record("Expected modelsReported first, got \(events)")
                continue
            }
            #expect(!models.isEmpty)
            #expect(Array(events.dropFirst()) == [.cancelled(message: nil)])

            var state = AgentRunState()
            state.apply(events)
            #expect(state.wasCancelled)
            #expect(state.badge == .done)
        }
    }

    @Test("Replays Claude edit, streaming text deltas, usage and review badge")
    func claudeEditAndResume() throws {
        let events = replayLines(
            parser: ClaudeStreamEventParser(),
            stdout: try fixtureText("claude-edit-and-resume.jsonl"),
            outcome: .exited(0)
        )

        let deltas = events.compactMap { event -> String? in
            if case let .assistantTextDelta(_, text) = event { return text }
            return nil
        }.joined()
        #expect(deltas == "I will add spike to hello.txt.")
        #expect(events.contains(.fileEdited([
            AgentFileEdit(path: "/workspace/repo/hello.txt", kind: .update)
        ])))
        #expect(events.contains(.turnCompleted(
            summary: "Added spike as the third line of hello.txt.",
            usage: AgentUsage(inputTokens: 120, outputTokens: 45, cachedInputTokens: 800, costUSD: 0.0125)
        )))

        var state = AgentRunState()
        state.apply(events)
        #expect(state.badge == .review)
        #expect(state.touchedFiles == ["/workspace/repo/hello.txt"])
    }

    @Test("Replays Claude host permission request and permission_denials")
    func claudePermissionRequest() throws {
        let events = replayLines(
            parser: ClaudeStreamEventParser(),
            stdout: try fixtureText("claude-permission-request.jsonl"),
            outcome: .exited(0)
        )

        #expect(events.contains(.approvalRequested(AgentApprovalRequest(
            id: "perm_req_01",
            kind: .command,
            toolName: "Bash",
            summary: "echo hello-perm",
            detail: "Bash command requires approval in manual mode",
            allowsSessionGrant: false
        ))))
        #expect(events.contains(.toolCompleted(AgentToolActivity(
            id: "toolu_bash_01",
            name: "Bash",
            summary: "echo hello-perm",
            status: .declined,
            output: "The user rejected this tool use.",
            isError: true
        ))))
        #expect(events.contains(.permissionDenied(AgentPermissionDenial(
            toolName: "Bash",
            toolUseID: "toolu_bash_01",
            summary: "echo hello-perm"
        ))))

        // Live approval with permission_suggestions offers a session grant.
        let liveEvents = replayLines(
            parser: ClaudeStreamEventParser(),
            stdout: try fixtureText("claude-live-approval-edit.jsonl"),
            outcome: .exited(0)
        )
        let liveApproval = try #require(liveEvents.compactMap { event -> AgentApprovalRequest? in
            if case let .approvalRequested(req) = event { return req }
            return nil
        }.first)
        #expect(liveApproval.allowsSessionGrant)
    }

    @Test("Classifies missing sessions and Codex app-server display names and session grants")
    func sessionNotFoundAndAppServerDisplayNames() {
        var claude = ClaudeStreamEventParser()
        let claudeEvents = claude.parseStdoutLine(#"{"type":"result","subtype":"error_during_execution","is_error":true,"result":"No conversation found with session ID: abc"}"#)
        #expect(claudeEvents == [.failed(kind: .sessionNotFound, message: "No conversation found with session ID: abc")])

        #expect(classifyCodexError("thread not found: th-1", fallback: .protocolError) == .sessionNotFound)
        #expect(classifyCodexError("no rollout found for thread", fallback: .protocolError) == .sessionNotFound)

        var appServer = CodexAppServerEventParser()
        let amendmentOnly = appServer.parseStdoutLine(#"{"method":"item/commandExecution/requestApproval","id":1,"params":{"command":"echo hi","availableDecisions":["accept",{"acceptWithExecpolicyAmendment":{"execpolicy_amendment":["echo"]}},"cancel"]}}"#)
        guard case let .approvalRequested(cmdReq)? = amendmentOnly.first else {
            Issue.record("Expected approvalRequested, got \(amendmentOnly)")
            return
        }
        #expect(cmdReq.toolName == "Command" && !cmdReq.allowsSessionGrant)

        let editApproval = appServer.parseStdoutLine(#"{"method":"item/fileChange/requestApproval","id":2,"params":{"reason":"Edit hello.txt"}}"#)
        guard case let .approvalRequested(editReq)? = editApproval.first else {
            Issue.record("Expected fileChange approvalRequested, got \(editApproval)")
            return
        }
        #expect(editReq.toolName == "Edit")

        let permApproval = appServer.parseStdoutLine(#"{"method":"item/permissions/requestApproval","id":3,"params":{"reason":"Network"}}"#)
        guard case let .approvalRequested(permReq)? = permApproval.first else {
            Issue.record("Expected permissions approvalRequested, got \(permApproval)")
            return
        }
        #expect(permReq.toolName == "Permissions" && permReq.allowsSessionGrant)
    }

    // MARK: - Fragmented streams, stderr, and process failures

    @Test("Fragmented byte chunks (including split UTF-8 and CRLF) match line-by-line replay")
    func fragmentedChunkReplayMatchesLineReplay() throws {
        // Test across all three parsers with 7-byte chunks so JSON objects and multibyte UTF-8
        // characters (e.g. U+2019 right single quote, U+00B7 middle dot) split across boundaries.
        let codexData = try fixtureData("codex-start-edit.jsonl")
        let codexExpected = replayLines(
            parser: CodexExecEventParser(),
            stdout: try fixtureText("codex-start-edit.jsonl"),
            outcome: .exited(0)
        )
        let codexChunked = replayChunked(
            parser: CodexExecEventParser(),
            stdout: codexData,
            chunkSize: 7,
            outcome: .exited(0)
        )
        #expect(codexChunked == codexExpected)

        let claudeData = try fixtureData("claude-tool-and-rate-limit.jsonl")
        let claudeExpected = replayLines(
            parser: ClaudeStreamEventParser(),
            stdout: try fixtureText("claude-tool-and-rate-limit.jsonl"),
            outcome: .exited(1)
        )
        let claudeChunked = replayChunked(
            parser: ClaudeStreamEventParser(),
            stdout: claudeData,
            chunkSize: 11,
            outcome: .exited(1)
        )
        #expect(claudeChunked == claudeExpected)

        let appServerData = try fixtureData("codex-appserver-approval.jsonl")
        let appServerExpected = replayLines(
            parser: CodexAppServerEventParser(),
            stdout: try fixtureText("codex-appserver-approval.jsonl"),
            outcome: .exited(0)
        )
        let appServerChunked = replayChunked(
            parser: CodexAppServerEventParser(),
            stdout: appServerData,
            chunkSize: 13,
            outcome: .exited(0)
        )
        #expect(appServerChunked == appServerExpected)

        // Also test CRLF + missing trailing newline on final line.
        let crlfNoTrailingNewline = Data(
            "{\"type\":\"thread.started\",\"thread_id\":\"t1\"}\r\n{\"type\":\"turn.completed\"}".utf8
        )
        let crlfEvents = replayChunked(
            parser: CodexExecEventParser(),
            stdout: crlfNoTrailingNewline,
            chunkSize: 5,
            outcome: .exited(0)
        )
        #expect(crlfEvents == [
            .sessionStarted(sessionID: "t1", model: nil, permissionMode: nil),
            .turnCompleted(summary: nil, usage: nil)
        ])
    }

    @Test("Handles non-JSON stdout noise, stderr lines, missing binary, and unexpected non-zero exits")
    func malformedLinesStderrAndFailures() {
        var claude = ClaudeStreamEventParser()
        #expect(claude.parseStdoutLine("not-json-banner") == [.warning("Unparsed Claude output: not-json-banner")])
        #expect(claude.parseStderrLine("warning: experimental flag") == [.stderr("warning: experimental flag")])
        #expect(claude.finish(outcome: .failedToLaunch("No such file or directory")) == [
            .failed(kind: .processFailed, message: "No such file or directory")
        ])

        var codex = CodexExecEventParser()
        #expect(codex.parseStdoutLine("{broken") == [.warning("Unparsed Codex output: {broken")])
        #expect(codex.parseStderrLine("fatal error") == [.stderr("fatal error")])
        #expect(codex.finish(outcome: .exited(2)) == [
            .failed(kind: .processFailed, message: "Codex exited with status 2.")
        ])

        var appServer = CodexAppServerEventParser()
        #expect(appServer.finish(outcome: .exited(1)) == [
            .failed(kind: .processFailed, message: "Codex app-server exited with status 1.")
        ])
    }

    // MARK: - Auth probes and command / control codecs

    @Test("Parses claude auth status and codex login status")
    func authStatusProbes() {
        let claudeIn = AgentAuthProbe.parseClaudeStatus(
            stdout: #"{"loggedIn":true,"authMethod":"claude.ai","planTier":"pro"}"#,
            exitCode: 0
        )
        #expect(claudeIn == .authenticated(detail: "claude.ai · pro"))

        let claudeOut = AgentAuthProbe.parseClaudeStatus(
            stdout: #"{"loggedIn":false,"authMethod":"none"}"#,
            exitCode: 1
        )
        #expect(claudeOut == .unauthenticated(
            signInCommand: ["claude", "auth", "login"],
            message: "Not logged in to Claude Code."
        ))

        let codexIn = AgentAuthProbe.parseCodexStatus(stdout: "Logged in using ChatGPT\n", exitCode: 0)
        #expect(codexIn == .authenticated(detail: "Logged in using ChatGPT"))

        let codexOut = AgentAuthProbe.parseCodexStatus(stdout: "Not logged in\n", exitCode: 1)
        #expect(codexOut == .unauthenticated(
            signInCommand: ["codex", "login"],
            message: "Not logged in"
        ))
    }

    @Test("Builds provider launch arguments and control messages without bypass flags")
    func launchArgumentsAndControlCodecs() throws {
        let refDir = URL(fileURLWithPath: "/workspace/ref lib")
        let claudeArgs = ClaudeLaunchOptions(
            model: "sonnet",
            permissionMode: .acceptEdits,
            interactiveHostPrompts: false,
            resumeSessionID: "sess-1",
            additionalDirectories: [refDir],
            effort: "medium"
        ).arguments(prompt: "-p look like a flag")
        #expect(!claudeArgs.contains("--dangerously-skip-permissions"))
        #expect(claudeArgs.contains("--add-dir"))
        #expect(claudeArgs.contains("/workspace/ref lib"))
        #expect(claudeArgs.contains("--resume"))
        #expect(claudeArgs.suffix(2) == ["--", "-p look like a flag"])

        let codexStartArgs = CodexLaunchOptions(
            model: "o3",
            sandbox: .workspaceWrite,
            profile: "work",
            additionalDirectories: [refDir]
        ).execArguments(prompt: "-m prompt")
        #expect(!codexStartArgs.contains("--dangerously-bypass-approvals-and-sandbox"))
        #expect(codexStartArgs.contains("--sandbox"))
        #expect(codexStartArgs.contains("workspace-write"))
        #expect(codexStartArgs.contains("--add-dir"))
        #expect(codexStartArgs.suffix(2) == ["--", "-m prompt"])

        let codexResumeArgs = CodexLaunchOptions(
            resumeSessionID: "01a20976-3548-7bf3-aec3-430d76b25fb5"
        ).execArguments(prompt: "Follow up")
        #expect(codexResumeArgs.prefix(3) == ["exec", "resume", "--json"])
        #expect(codexResumeArgs.suffix(3) == ["--", "01a20976-3548-7bf3-aec3-430d76b25fb5", "Follow up"])

        let claudeAllow = try #require(ClaudeControlCodec.approvalResponse(requestID: "req-1", decision: .approveOnce))
        let claudeObj = try #require(AgentJSON.parseObject(String(decoding: claudeAllow, as: UTF8.self)))
        #expect(AgentJSON.string(claudeObj, "type") == "control_response")

        let codexAllow = try #require(CodexAppServerCodec.approvalResponse(requestID: "0", decision: .approveOnce))
        let codexObj = try #require(AgentJSON.parseObject(String(decoding: codexAllow, as: UTF8.self)))
        #expect(AgentJSON.int(codexObj, "id") == 0)
        #expect(AgentJSON.dict(codexObj, "result").flatMap { AgentJSON.string($0, "decision") } == "accept")
    }
}
