import Foundation
import Testing
@testable import EditorCore

struct ChatSessionsTests {
    private var helpFolder: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("docs/help")
    }

    @Test func activeChatIsPersistentAndFinishedChatIsPast() {
        var chats = ChatSessions()
        let id = chats.add(provider: .fixture).id
        chats.update(id) { $0.send(ChatDraft(text: "Fix the parser crash on empty input\nmore detail")) }
        var entry = chats.session(id)!.entry
        #expect(entry.isPersistent)
        #expect(entry.kind == .chat)
        #expect(entry.title == "Fix the parser crash on empty input")
        #expect(entry.badge == .running)

        chats.update(id) { $0.apply(.turnCompleted(summary: nil, usage: nil)) }
        #expect(chats.session(id)!.entry.badge == nil)

        chats.finish(id, at: Date(timeIntervalSinceNow: -60))
        entry = chats.session(id)!.entry
        #expect(!entry.isPersistent)
        #expect(entry.badge == nil)
        #expect(entry.detail?.hasPrefix("Finished") == true)
        #expect(chats.active.isEmpty && chats.past.count == 1)
    }

    @Test func chatLauncherShowsWhileNoChatIsActive() {
        var chats = ChatSessions()
        #expect(chats.sidebarEntries.map(\.id) == [SmartEntry.chatLauncherID])
        #expect(SmartEntry.chatLauncher.isPersistent && SmartEntry.chatLauncher.kind == .chat)
        let id = chats.add(provider: .fixture).id
        #expect(chats.sidebarEntries.map(\.id) == [id])
        chats.finish(id)
        #expect(chats.sidebarEntries.map(\.id) == [SmartEntry.chatLauncherID, id])
        #expect(chats.entries.map(\.id) == [id])
    }

    @Test func badgeFollowsApprovalEditsAndFailure() {
        var session = ChatSession(id: "chat:1", title: "t", provider: .fixture)
        session.send(ChatDraft(text: "edit it"))
        session.apply(.approvalRequested(AgentApprovalRequest(id: "a", kind: .command, toolName: "Bash", summary: "ls")))
        #expect(session.entry.badge == .needsYou)
        session.apply(.approvalResolved(id: "a"))
        session.apply(.fileEdited([AgentFileEdit(path: "A.swift", kind: .update)]))
        session.apply(.turnCompleted(summary: nil, usage: nil))
        #expect(session.entry.badge == .review)
        session.run.markEditsReviewed()
        #expect(session.entry.badge == nil)
        session.send(ChatDraft(text: "again"))
        session.apply(.failed(kind: .other, message: "Boom"))
        #expect(session.entry.badge == .failed)
        #expect(session.messages.last?.role == .notice)
        #expect(session.messages.last?.text == "Boom")
    }

    @Test func deltasStreamIntoOneMessageAndSnapshotsReplaceIt() {
        var session = ChatSession(id: "chat:1", title: "t", provider: .onDevice)
        session.send(ChatDraft(text: "hi"))
        session.apply(.assistantTextDelta(messageID: nil, text: "Hel"))
        session.apply(.assistantTextDelta(messageID: nil, text: "lo"))
        #expect(session.messages.map(\.role) == [.user, .assistant])
        #expect(session.messages.last?.text == "Hello")
        session.apply(.assistantMessage(messageID: nil, text: "Hello!"))
        #expect(session.messages.last?.text == "Hello!")
        session.apply(.turnCompleted(summary: nil, usage: nil))
        session.send(ChatDraft(text: "next"))
        session.apply(.assistantTextDelta(messageID: nil, text: "Second"))
        #expect(session.messages.map(\.role) == [.user, .assistant, .user, .assistant])
    }

    @Test func followUpsQueueWhileRunningAndStopKeepsTranscript() {
        var session = ChatSession(id: "chat:1", title: "t", provider: .fixture)
        let started = session.send(ChatDraft(text: "first"))
        let startedSecond = session.send(ChatDraft(text: "second"))
        #expect(started && !startedSecond)
        #expect(session.queue.count == 1)
        let early = session.dequeue()
        #expect(early == nil)
        session.apply(.assistantTextDelta(messageID: nil, text: "partial"))
        session.apply(.cancelled(message: nil))
        #expect(!session.isRunning)
        #expect(session.messages.map(\.text) == ["first", "partial", "Stopped."])
        let next = session.dequeue()
        #expect(next?.text == "second")
        #expect(session.queue.isEmpty)
    }

    @Test func titleShortensAtAWord() {
        #expect(ChatSession.title(for: "") == "New Chat")
        #expect(ChatSession.title(for: "Explain how the sidebar ranking decides which entries move", limit: 30)
                == "Explain how the sidebar…")
    }

    @Test func fixtureAdapterStreamsTextAndReportsEditForChanges() async {
        let adapter = FixtureChatAdapter(delay: .zero)
        var session = ChatSession(id: "chat:1", title: "t", provider: .fixture)
        let draft = ChatDraft(text: "Fix the build", attachments: [.selection("let x = 1", path: "A.swift", firstLine: 3, lastLine: 3)])
        session.send(draft)
        for await event in adapter.stream(ChatTurnRequest(history: [], message: draft)) {
            session.apply(event)
        }
        #expect(!session.isRunning)
        #expect(session.entry.badge == .review)
        #expect(session.messages.contains { $0.role == .assistant && $0.text.contains("A.swift:3") })
        #expect(session.messages.contains { $0.role == .notice && $0.text == "Read: A.swift:3" })
    }

    @Test func fixtureStreamStopsWhenCancelled() async {
        let adapter = FixtureChatAdapter(delay: .milliseconds(20))
        let task = Task {
            var count = 0
            for await _ in adapter.stream(ChatTurnRequest(history: [], message: ChatDraft(text: "hello"))) { count += 1 }
            return count
        }
        try? await Task.sleep(for: .milliseconds(70))
        task.cancel()
        let received = await task.value
        let total = adapter.events(for: ChatTurnRequest(history: [], message: ChatDraft(text: "hello"))).count
        #expect(received < total)
    }

    @Test func promptKeepsQuestionLastAndFitsTheContext() {
        let long = String(repeating: "let value = compute()\n", count: 2000)
        var history: [ChatMessage] = []
        for index in 0..<40 {
            history.append(ChatMessage(role: .user, text: "question \(index) " + String(repeating: "x", count: 600)))
            history.append(ChatMessage(role: .assistant, text: "answer \(index) " + String(repeating: "y", count: 600)))
        }
        let request = ChatTurnRequest(history: history,
            message: ChatDraft(text: "What does this do?", attachments: [.file(long, path: "Big.swift")]),
            help: HelpPassage(topicID: "t", topicTitle: "Topic", heading: "Heading", text: "Passage text"))
        for context in [4096, 8192] {
            let prompt = ChatPromptBuilder.prompt(for: request, contextTokens: context)
            let total = ChatPromptBuilder.estimatedTokens(prompt) + ChatPromptBuilder.estimatedTokens(ChatPromptBuilder.instructions)
            #expect(total + ChatPromptBuilder.responseTokens <= context)
            #expect(prompt.hasSuffix("Question:\nWhat does this do?"))
            #expect(prompt.contains("Pre User Guide — Topic › Heading"))
            #expect(prompt.contains("[file: Big.swift]"))
            #expect(prompt.contains("(truncated)"))
            // Newest turns are kept; the oldest fall off.
            #expect(prompt.contains("answer 39"))
            #expect(!prompt.contains("question 0 "))
        }
    }

    @Test func taskQuestionGetsTheTasksExampleAndCodingQuestionGetsNothing() throws {
        let selector = HelpContextSelector(folder: helpFolder)
        let passage = try #require(selector.passage(for: "How do I configure a build task for my Swift package?"))
        #expect(passage.topicID == "04-terminal-and-tasks")
        #expect(passage.heading == "Define a task")
        #expect(passage.text.contains("\"tasks\""))

        #expect(selector.passage(for: "Write a Swift function that reverses a linked list") == nil)
        #expect(selector.passage(for: "Why does this loop never terminate?") == nil)
        #expect(selector.passage(for: "How do I create a worktree?")?.topicID == "05-git")
    }
}

struct ChatSegmentTests {
    @Test func splitsProseAndFencedCode() {
        let segments = ChatSegment.parse("Use this:\n\n```swift\nlet a = 1\n\nlet b = 2\n```\nDone.")
        #expect(segments == [.prose("Use this:"), .code(language: "swift", text: "let a = 1\n\nlet b = 2"), .prose("Done.")])
    }

    @Test func unclosedFenceWhileStreamingIsCode() {
        #expect(ChatSegment.parse("Here\n```\nlet x") == [.prose("Here"), .code(language: nil, text: "let x")])
    }
}
