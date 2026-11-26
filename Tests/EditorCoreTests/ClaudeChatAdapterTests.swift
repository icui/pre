import Foundation
import Testing
@testable import EditorCore

/// Replays recorded Claude Code streams through the real adapter and process runner, using
/// `fake-claude.sh` in place of the CLI (tests never start a real agent CLI).
@Suite("Claude chat adapter")
struct ClaudeChatAdapterTests {
    private static let fixtures = URL(filePath: #filePath).deletingLastPathComponent()
        .appending(path: "Fixtures/AgentSpike", directoryHint: .isDirectory)
    private static let fakeClaude = fixtures.appending(path: "fake-claude.sh").path

    private func scratch() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "claude-adapter-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func adapter(fixture: String, folder: URL, log: URL? = nil, executable: String = fakeClaude,
                         references: [URL] = []) -> ClaudeChatAdapter {
        var environment = ProcessInfo.processInfo.environment
        environment["FAKE_CLAUDE_FIXTURE"] = Self.fixtures.appending(path: fixture).path
        environment["FAKE_CLAUDE_DELAY"] = "0"
        if let log { environment["FAKE_CLAUDE_ARGS_LOG"] = log.path }
        let resolved = environment
        return ClaudeChatAdapter(executable: executable, workingDirectory: folder, additionalDirectories: references,
                                 environment: { resolved })
    }

    /// Sends one message the way the window does and returns the chat afterwards.
    private func send(_ text: String, in session: inout ChatSession, with adapter: ClaudeChatAdapter) async {
        let history = session.messages
        let draft = ChatDraft(text: text)
        session.send(draft)
        let request = ChatTurnRequest(history: history, message: draft, resumeSessionID: session.agentSessionID)
        for await event in adapter.stream(request) { session.apply(event) }
    }

    private func loggedRuns(_ log: URL) throws -> [[String]] {
        let lines = try String(contentsOf: log, encoding: .utf8).split(separator: "\n", omittingEmptySubsequences: false)
        var runs: [[String]] = [[]]
        for line in lines {
            if line == "--end--" { runs.append([]) } else if !line.isEmpty { runs[runs.count - 1].append(String(line)) }
        }
        return runs.filter { !$0.isEmpty }
    }

    @Test func recordedEditStreamBecomesATranscriptAndFollowUpResumes() async throws {
        let folder = try scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        let log = folder.appending(path: "args.log")
        let reference = try scratch()
        defer { try? FileManager.default.removeItem(at: reference) }
        // The recorded paths are under /workspace/repo, outside this run's folder, so they stay absolute.
        let runner = adapter(fixture: "claude-edit-and-resume.jsonl", folder: folder, log: log, references: [reference])
        var session = ChatSession(id: "chat:1", title: "New Chat", provider: .claude, profile: ChatProfile.claudeName)

        await send("Add spike to hello.txt", in: &session, with: runner)
        #expect(session.agentSessionID == "28b77b21-ea4a-48ae-9561-b3406a74bb4e")
        #expect(session.messages.map(\.role) == [.user, .assistant, .notice, .notice, .assistant])
        #expect(session.messages[1].text == "I will add spike to hello.txt.")
        #expect(session.messages[3].text == "Edited /workspace/repo/hello.txt")
        #expect(session.messages[4].text == "Added spike as the third line of hello.txt.")
        #expect(session.run.badge == .review)
        #expect(!session.isRunning)

        await send("Now add another line", in: &session, with: runner)
        let runs = try loggedRuns(log)
        #expect(runs.count == 2)
        #expect(Array(runs[0].prefix(4)) == ["-p", "--output-format", "stream-json", "--verbose"])
        #expect(runs[0].contains("--permission-prompts") && runs[0][runs[0].firstIndex(of: "--permission-prompts")! + 1] == "none")
        #expect(runs[0].contains(reference.path))
        #expect(!runs[0].contains("--resume"))
        #expect(runs[0].last == "Add spike to hello.txt")
        let resume = try #require(runs[1].firstIndex(of: "--resume"))
        #expect(runs[1][resume + 1] == "28b77b21-ea4a-48ae-9561-b3406a74bb4e")
        // A resumed turn sends only the new message; the CLI keeps the conversation.
        #expect(runs[1].last == "Now add another line")
    }

    @Test func editsInsideTheMainFolderAreRelative() {
        let event = ClaudeChatAdapter.relativize(.fileEdited([AgentFileEdit(path: "/w/repo/a.txt", kind: .update)]),
                                                 to: "/w/repo/", executable: "claude")
        #expect(event == .fileEdited([AgentFileEdit(path: "a.txt", kind: .update)]))
    }

    @Test func signedOutRunFailsWithMissingLogin() async throws {
        let folder = try scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        var session = ChatSession(id: "chat:1", title: "New Chat", provider: .claude, profile: ChatProfile.claudeName)
        await send("Hello", in: &session, with: adapter(fixture: "claude-missing-login.jsonl", folder: folder))
        #expect(session.run.lastFailure?.kind == .missingLogin)
        #expect(session.run.badge == .failed)
        #expect(session.messages.filter { $0.role == .notice }.count == 1)
    }

    @Test func missingExecutableSaysHowToFixIt() async throws {
        let folder = try scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        var session = ChatSession(id: "chat:1", title: "New Chat", provider: .claude, profile: ChatProfile.claudeName)
        await send("Hello", in: &session, with: adapter(fixture: "claude-missing-login.jsonl", folder: folder,
                                                        executable: "pre-no-such-claude"))
        #expect(session.run.lastFailure?.kind == .missingExecutable)
        #expect(session.messages.last?.text == ClaudeChatAdapter.missingExecutableMessage("pre-no-such-claude"))
    }

    @Test func stoppingTheConsumerEndsTheRunAsStopped() async throws {
        let folder = try scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        var slow = adapter(fixture: "claude-edit-and-resume.jsonl", folder: folder)
        let base = await slow.environment()
        slow.environment = { base.merging(["FAKE_CLAUDE_DELAY": "1"]) { $1 } }
        let stream = slow.stream(ChatTurnRequest(history: [], message: ChatDraft(text: "Hi")))
        let consumer = Task { () -> [AgentEvent] in
            var events: [AgentEvent] = []
            for await event in stream { events.append(event) }
            return events
        }
        try await Task.sleep(for: .milliseconds(300))
        consumer.cancel()
        let events = await consumer.value
        #expect(!events.contains { if case .turnCompleted = $0 { true } else { false } })
    }

    @Test func promptCarriesInstructionsHistoryAndContextOnlyWithoutResume() {
        let profile = ChatProfile(name: "Reviewer", provider: .claude, instructions: "Point out bugs first.")
        let history = [ChatMessage(role: .user, text: "Earlier question"), ChatMessage(role: .notice, text: "Read: x")]
        let draft = ChatDraft(text: "Review this", attachments: [.selection("let a = 1", path: "A.swift", firstLine: 3, lastLine: 3)])
        let fresh = AgentPromptBuilder.prompt(for: ChatTurnRequest(history: history, message: draft, profile: profile))
        #expect(fresh.hasPrefix("Instructions for this chat:\nPoint out bugs first."))
        #expect(fresh.contains("User: Earlier question"))
        #expect(!fresh.contains("Read: x"))
        #expect(fresh.contains("```\nlet a = 1\n```"))
        let resumed = AgentPromptBuilder.prompt(for: ChatTurnRequest(history: history, message: draft, profile: profile,
                                                                     resumeSessionID: "abc"))
        #expect(resumed.hasPrefix("Review this"))
        #expect(!resumed.contains("Earlier question"))
    }

    @Test func archiveKeepsTheCLISessionForResume() throws {
        var session = ChatSession(id: "chat:4", title: "Edit", provider: .claude, profile: ChatProfile.claudeName)
        session.send(ChatDraft(text: "Edit"))
        session.apply(.sessionStarted(sessionID: "sess-1", model: nil, permissionMode: nil))
        session.apply(.turnCompleted(summary: nil, usage: nil))
        let loaded = try #require(ChatArchive.decode(try ChatArchive.encode(session)))
        #expect(loaded.agentSessionID == "sess-1")
        #expect(loaded.provider == .claude)
    }
}
