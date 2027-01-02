import Foundation
import Testing
@testable import EditorCore
@testable import PreAgents

struct ChatSessionsTests {
    @Test func waitingFirstMessageKeepsChatWhenFinished() {
        var session = ChatSession(id: "chat:1", title: "New Chat", provider: .fixture)
        #expect(session.isEmptyForFinish)
        session.queue.append(ChatDraft(text: "Edit this file", permission: .acceptEdits))
        session.writeWait = ChatWriteWait(holderID: "chat:2", holderTitle: "Editing")
        #expect(!session.isEmptyForFinish)
    }

    @Test func releasingWaitTakesOnlyTheHeldDraft() {
        var session = ChatSession(id: "chat:1", title: "New Chat", provider: .fixture)
        session.queue = [ChatDraft(text: "First"), ChatDraft(text: "Second")]
        session.writeWait = ChatWriteWait(holderID: "chat:2", holderTitle: "Editing")
        let early = session.dequeue()
        #expect(early == nil)
        let first = session.dequeue(releasingWait: true)
        #expect(first?.text == "First")
        #expect(session.writeWait == nil)
        let repeated = session.dequeue(releasingWait: true)
        #expect(repeated == nil)
        let second = session.dequeue()
        #expect(second?.text == "Second")
        #expect(session.queue.isEmpty)
    }

    @Test func queuedPermissionAndSkillsSurviveComposerChange() throws {
        var session = ChatSession(id: "chat", title: "Test", provider: .codex)
        session.send(ChatDraft(text: "Run", permission: .ask))
        session.permission = .plan
        session.pinSkill("plan")
        session.send(ChatDraft(text: "Review", permission: .plan, skills: ["plan"]))
        session.permission = .acceptEdits
        session.unpinSkill("plan")
        session.apply(.turnCompleted(summary: nil, usage: nil))
        let next = session.dequeue()
        let queued = try #require(next)
        #expect(queued.permission == .plan)
        #expect(queued.skills == ["plan"])
        session.send(queued)
        #expect(session.messages.last?.permission == .plan)
        #expect(session.messages.last?.skills == ["plan"])
    }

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
        var session = ChatSession(id: "chat:1", title: "t", provider: .claude)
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

    @Test func sessionEqualityIncludesCodexSandboxAndEffortLevelsMatchProvider() {
        let a = ChatSession(id: "chat:1", title: "t", provider: .codex)
        var b = a
        #expect(a == b)
        b.codexSandbox = .readOnly
        #expect(a != b)

        #expect(AgentModelOption.effortLevels(for: .claude) == ["low", "medium", "high", "xhigh", "max"])
        #expect(AgentModelOption.effortLevels(for: .codex) == ["low", "medium", "high", "xhigh"])
        #expect(AgentModelOption.effortLevels(for: .antigravity) == ["low", "medium", "high", "xhigh"])
        #expect(AgentModelOption.effortLevels(for: nil) == ["low", "medium", "high", "xhigh", "max"])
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

    @Test func pickerFilesKeepTheLinkTheProjectWasOpenedThrough() throws {
        let base = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: base) }
        let link = base.appending(path: "link")
        try FileManager.default.createDirectory(at: base.appending(path: "real/Sources"), withIntermediateDirectories: true)
        try Data().write(to: base.appending(path: "real/Sources/A.swift"))
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: base.appending(path: "real"))
        let found = QuickOpenFile.collect([link], folders: true).sorted { $0.path < $1.path }
        #expect(found.map(\.path) == ["Sources/", "Sources/A.swift"])
        #expect(found.map { FileNode.relativePath(of: $0.url, from: link) } == ["Sources", "Sources/A.swift"])
    }

    @Test func attachingAgainReplacesTheEarlierCopyOnly() {
        var session = ChatSession(id: "chat:1", title: "t", provider: .fixture)
        let unsaved = ChatAttachment.file("a", path: "A.swift").from("unsaved edits")
        session.pinContext(unsaved, source: "file:A")
        session.pinContext(.selection("one", path: "A.swift", firstLine: 1, lastLine: 1))
        session.pinContext(.selection("two", path: "A.swift", firstLine: 1, lastLine: 1))
        #expect(session.pinnedContext.count == 3)
        session.pinContext(ChatAttachment.file("a", path: "A.swift").from("saved"))
        #expect(session.pinnedContext.map(\.attachment.origin) == ["saved", nil, nil])
        #expect(session.pinnedContext.first?.source == "file:A")
        #expect(ChatAttachment.file("b", path: "A.swift").replaces(unsaved))
        #expect(!ChatAttachment.file("a", path: "B.swift").replaces(unsaved))
    }

    /// A host's paths open only as the local copy of the same file, never as a path on this Mac.
    @Test func hostLinksMapIntoTheLocalFolder() throws {
        let root = URL(fileURLWithPath: "/Users/me/app"), folder = "/home/me/worktrees/app"
        func local(_ link: String) throws -> String? {
            guard case .local(let link, let path)? = ChatFileLink.fromHost(try #require(URL(string: link)), folder: folder, root: root) else { return nil }
            return "\(link.fileURL.path) \(path) \(link.line ?? 0)"
        }
        #expect(try local("Sources/A.swift:42") == "/Users/me/app/Sources/A.swift Sources/A.swift 42")
        #expect(try local("/home/me/worktrees/app/Sources/A.swift:7") == "/Users/me/app/Sources/A.swift Sources/A.swift 7")
        for outside in ["/etc/hosts", "~/notes.txt", "../other/a.txt", "/home/me/worktrees/app-2/a.txt", "/home/me/worktrees/app/../../x", "/Users/me/app/a.txt"] {
            #expect(try local(outside) == nil, "\(outside)")
        }
        func outside(_ link: String) throws -> ChatFileLink.FromHost? { ChatFileLink.fromHost(try #require(URL(string: link)), folder: folder, root: root) }
        #expect(try outside("/var/log/app.log:12") == .elsewhere("/var/log/app.log", line: 12))
        #expect(try outside("~/notes.txt#L3") == .elsewhere("~/notes.txt", line: 3))
    }

    @Test func hostTerminalPathsAreReadFromTheText() {
        /// The link under `marker`'s first character.
        func link(_ text: String, at marker: String) -> HostPathLink? {
            let column = text.distance(from: text.startIndex, to: text.range(of: marker)!.lowerBound)
            return HostPathLink.link(atColumn: column, in: text)
        }
        #expect(link("src/App.swift:12:5: error: no", at: "App") == .init(path: "src/App.swift", line: 12, column: 5))
        #expect(link("src/a.c:7:int main()", at: "a.c") == .init(path: "src/a.c", line: 7))
        #expect(link("src/a.c:7:int main()", at: "int") == nil)
        #expect(link("See (/var/log/app.log).", at: "log/") == .init(path: "/var/log/app.log"))
        #expect(link("notes.txt  README.md", at: "README") == .init(path: "README.md", isCertain: false))
        #expect(link("Makefile:3: *** missing", at: "Make") == .init(path: "Makefile", line: 3, isCertain: false))
        #expect(link("cat 日\0本\0.txt:2", at: "本") == .init(path: "日本.txt", line: 2))
        // Quotes keep spaces, but don't join a sentence or start at an apostrophe.
        #expect(link("open \"My Project/src/App.swift:12\" now", at: "App") == .init(path: "My Project/src/App.swift", line: 12))
        #expect(link("'a b.txt'  'c d.txt'", at: "d.txt") == .init(path: "c d.txt", isCertain: false))
        #expect(link("don't edit src/a.c, it's old", at: "a.c") == .init(path: "src/a.c"))
        #expect(link("'error: src/a.c:3 failed'", at: "a.c") == .init(path: "src/a.c", line: 3))
        for (text, marker) in [("https://example.com/a.html", "example"), ("me@nuc:~/app$ ls", "app"), ("me@nuc.lan:~/app$", "nuc"),
                               ("at 12:30:45 done", "30"), ("localhost:8080", "local"), ("127.0.0.1:80", "127"), ("v 1.2.3", "2"),
                               ("done.", "done"), ("a  b", " ")] {
            #expect(link(text, at: marker) == nil, "\(text)")
        }

        let folder = "/home/me/pre/app-worktrees/main"
        func target(_ path: String, in directory: String = folder + "/src", worktree: String? = folder) -> HostPathLink.Target {
            HostPathLink(path: path).target(in: directory, worktree: worktree)
        }
        #expect(target("a.c") == .inWorktree("src/a.c") && target("../b.c") == .inWorktree("b.c") && target(folder + "/x/./b.c") == .inWorktree("x/b.c"))
        #expect(target("../../../app-2/b.c") == .outside("/home/me/pre/app-2/b.c") && target("~/n.txt") == .outside("~/n.txt"))
        #expect(target("a.c", in: "/tmp", worktree: nil) == .outside("/tmp/a.c"))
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

    @Test func taskQuestionGetsTheTasksExampleAndCodingQuestionGetsNothing() throws {
        let selector = HelpContextSelector(folder: helpFolder)
        let passage = try #require(selector.passage(for: "How do I configure a build task for my Swift package?"))
        #expect(passage.topicID == "04-terminal-and-tasks")
        #expect(passage.heading == "Define a task")
        #expect(passage.text.contains("\"tasks\""))

        #expect(selector.passage(for: "Write a Swift function that reverses a linked list") == nil)
        #expect(selector.passage(for: "Why does this loop never terminate?") == nil)
        // One shared word ("task" in heading and text) isn't enough for a chat.
        #expect(selector.passage(for: "Why does this async task hang?") == nil)
        #expect(selector.passage(for: "How do I create a worktree?")?.topicID == "05-git")
    }

    @Test func instructionThatSharesWordsWithTheGuideGetsNoPassage() {
        let selector = HelpContextSelector(folder: helpFolder)
        // Recorded: this planning request got "Editing files › Find and replace".
        #expect(selector.passage(for: "Plan a small notes app: a list of notes, editing a note, and search.") == nil)
        // Questions, and requests that name Pre, still get one.
        #expect(selector.passage(for: "explain how chat permissions and skills work")?.topicID == "08-chats")
        #expect(selector.passage(for: "Show me find and replace in Pre for editing files") != nil)
    }
}

struct ChatTitleTests {
    @Test func firstTurnIsNamedOnceAndStepChatsAreSkipped() throws {
        var session = ChatSession(id: "chat:a", title: "New Chat", provider: .fixture)
        #expect(session.titleRequest == nil)
        session.send(ChatDraft(text: "why does this crash when the file is empty"))
        #expect(session.titleRequest == nil) // still running
        session.apply(.assistantMessage(messageID: nil, text: "The lexer reads past the end."))
        session.apply(.turnCompleted(summary: nil, usage: nil))
        let request = session.titleRequest
        #expect(request?.firstMessage == "why does this crash when the file is empty")
        #expect(request?.replyExcerpt == "The lexer reads past the end.")

        session.title = "Fix lexer crash on empty file"
        #expect(session.titleRequest == nil)
        #expect(!session.hasFirstLineTitle)

        var step = ChatSession(id: "chat:b", title: "New Chat", provider: .fixture, stepID: "19c")
        step.send(ChatDraft(text: "Work on step 19c: Titles"))
        step.apply(.turnCompleted(summary: nil, usage: nil))
        #expect(step.titleRequest == nil)

        var steered = ChatSession(id: "chat:d", title: "New Chat", provider: .fixture)
        steered.send(ChatDraft(text: "why does this crash"))
        steered.steer(ChatDraft(text: "only on empty files"))
        steered.apply(.turnCompleted(summary: nil, usage: nil))
        #expect(steered.titleRequest?.firstMessage == "why does this crash")

        // A restored chat already had its first turn: its next turn isn't named.
        var restored = try #require(ChatArchive.decode(try ChatArchive.encode(steered)))
        restored.send(ChatDraft(text: "and on whitespace-only files"))
        restored.apply(.turnCompleted(summary: nil, usage: nil))
        #expect(restored.titleRequest == nil)

        var two = ChatSession(id: "chat:c", title: "New Chat", provider: .fixture)
        two.send(ChatDraft(text: "one"))
        two.apply(.turnCompleted(summary: nil, usage: nil))
        two.send(ChatDraft(text: "two"))
        two.apply(.turnCompleted(summary: nil, usage: nil))
        #expect(two.titleRequest == nil)
    }

    @Test func validatorCleansModelTitles() {
        #expect(ChatTitleValidator.format("\"Fix lexer crash.\"") == "Fix lexer crash")
        #expect(ChatTitleValidator.format("Title: Explain chat archive") == "Explain chat archive")
        #expect(ChatTitleValidator.format("  ") == nil)
        #expect(ChatTitleValidator.format("New Chat") == nil)
        #expect((ChatTitleValidator.format(String(repeating: "word ", count: 20)) ?? "").count <= ChatTitleValidator.maxLength + 1)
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

    @Test func findResultsAttachmentListsMatchedLinesAndBoundsFiles() {
        let root = URL(fileURLWithPath: "/w")
        func file(_ path: String, _ lines: [Int]) -> SearchFileResult {
            SearchFileResult(rootURL: root, rootLabel: "w", fileURL: root.appendingPathComponent(path), relativePath: path,
                             matches: lines.map { SearchMatch(line: $0, column: 1, utf16Length: 4, previewText: "let tasks = load()",
                                                              previewMatchStart: 4, previewMatchLength: 5) })
        }
        var query = SearchQuery(pattern: "tasks")
        query.includeGlobs = ["*.swift"]
        let attachment = ChatAttachment.findResults(query, results: [file("A.swift", [3, 9]), file("B.swift", [1])])
        #expect(attachment.kind == .findResults)
        #expect(attachment.title == "Find “tasks”")
        #expect(attachment.text.hasPrefix("Find in Files for “tasks” (include *.swift): 3 matches in 2 files."))
        #expect(attachment.text.contains("A.swift\n  3: let tasks = load()\n  9: let tasks = load()\n"))
        #expect(attachment.text.contains("B.swift\n  1: "))

        let many = (0..<50).map { file("F\($0).swift", [1, 2, 3]) }
        let bounded = ChatAttachment.findResults(query, results: many, limit: 600)
        #expect(bounded.text.count < 700)
        #expect(bounded.text.contains("more files not included"))
        #expect(!bounded.text.contains("F49.swift"))
    }

    @Test func problemsAttachmentPutsErrorsFirst() {
        func problem(_ id: String, _ severity: TaskProblem.Severity, line: Int, column: Int? = nil) -> TaskProblem {
            TaskProblem(id: id, taskRunID: "task:build", taskLabel: "Build", fileURL: URL(fileURLWithPath: "/w/A.swift"),
                        displayPath: "A.swift", line: line, column: column, severity: severity, message: "msg \(id)",
                        rawLine: "")
        }
        let attachment = ChatAttachment.problems([problem("w", .warning, line: 2), problem("e", .error, line: 5, column: 7)],
                                                 configurationErrors: ["Unknown key"])
        #expect(attachment.kind == .problems)
        #expect(attachment.title == "3 Problems")
        let lines = attachment.text.split(separator: "\n").map(String.init)
        #expect(lines == ["Problems: 3 problems.", "tasks.json: error: Unknown key",
                          "A.swift:5:7: error: msg e [Build]", "A.swift:2: warning: msg w [Build]"])
    }
}

struct ChatAttachmentPreviewTests {
    @Test func shortTextIsQuotedWhole() {
        #expect(ChatAttachment.preview(of: "  ls -la ") == "“ls -la”")
    }

    @Test func longOrMultilineTextIsCut() {
        #expect(ChatAttachment.preview(of: "swift build --configuration release") == "“swift build…”")
        #expect(ChatAttachment.preview(of: "ok\nnext line") == "“ok…”")
    }
}

struct NewChatCommandTests {
    @Test func titlesNameProviderAndModel() {
        #expect(NewChatCommand.title(provider: .claude) == "New Chat with Claude")
        #expect(NewChatCommand.title(provider: .claude, model: AgentModelOption(value: "opus", displayName: "Opus 5.5"))
                == "New Chat with Claude Opus 5.5")
        #expect(NewChatCommand.title(provider: .codex, model: AgentModelOption(value: "default", displayName: "Codex Default"))
                == "New Chat with Codex Default")
        #expect(NewChatCommand.title(provider: .claude, model: AgentModelOption(value: "default", displayName: "Default (recommended)"))
                == "New Chat with Claude Default")
    }

    @Test func lastChoiceFollowsUserActivityForProvider() throws {
        var chats = ChatSessions()
        #expect(chats.lastChoice(for: .claude) == nil)
        let first = chats.add(provider: .claude)
        chats.update(first.id) { $0.model = "opus"; $0.effort = "high" }
        let codex = chats.add(provider: .codex)
        chats.update(codex.id) { $0.model = "gpt" }
        #expect(chats.lastChoice(for: .claude)?.model == "opus")
        #expect(chats.lastChoice(for: .claude)?.effort == "high")
        let second = chats.add(provider: .claude)
        chats.update(second.id) { $0.model = "sonnet" }
        #expect(chats.lastChoice(for: .claude)?.model == "sonnet")
        #expect(chats.lastChoice(for: .claude)?.effort == nil)
        chats.update(first.id) { $0.send(ChatDraft(text: "Continue")) }
        chats.update(second.id) { $0.apply(.assistantMessage(messageID: nil, text: "Done")) }
        #expect(chats.lastChoice(for: .claude)?.model == "opus")
        var restored = ChatSessions()
        restored.restore(try chats.sessions.compactMap { ChatArchive.decode(try ChatArchive.encode($0)) })
        #expect(restored.lastChoice(for: .claude)?.effort == "high")
    }

    @Test func turnEndingWhileHiddenMarksUnreadUntilShown() {
        var chats = ChatSessions()
        let id = chats.add(provider: .fixture).id
        chats.update(id) {
            $0.send(ChatDraft(text: "Edit"))
            $0.apply(.fileEdited([AgentFileEdit(path: "a.swift", kind: .update)]), isShown: false)
            $0.apply(.turnCompleted(summary: nil, usage: nil), isShown: false)
        }
        var entry = chats.session(id)!.entry
        #expect(entry.isUnread)
        #expect(entry.badge == .review)
        chats.markRead(["other"])
        #expect(chats.session(id)!.isUnread)
        chats.markRead([id])
        entry = chats.session(id)!.entry
        #expect(!entry.isUnread)
        #expect(entry.badge == .review)

        chats.update(id) {
            $0.send(ChatDraft(text: "Again"))
            $0.apply(.failed(kind: .protocolError, message: "Boom"), isShown: false)
        }
        #expect(chats.session(id)!.isUnread)
        chats.markRead([id])

        chats.update(id) {
            $0.send(ChatDraft(text: "Visible"))
            $0.apply(.turnCompleted(summary: nil, usage: nil), isShown: true)
        }
        #expect(!chats.session(id)!.isUnread)

        chats.update(id) {
            $0.send(ChatDraft(text: "Stop"))
            $0.apply(.cancelled(message: nil), isShown: false)
        }
        #expect(!chats.session(id)!.isUnread)
    }

    @Test func shownEntriesIncludePanesAndPopup() {
        var area = MainAreaState()
        area.openPopup(SmartEntry(id: "chat:1", kind: .chat, title: "Chat"))
        #expect(area.shownEntries == ["chat:1"])
        area.closePopup()
        #expect(area.shownEntries.isEmpty)
    }
}
