import Foundation
import Testing
@testable import EditorCore
@testable import PreAgents
import PreCore
import PreHostClient

struct ChatArchiveTests {
    private func scratch() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "chat-archive-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test func runReviewsComeBackWithReverts() throws {
        var session = ChatSession(id: "chat:3", title: "Edit", provider: .claude, permission: .acceptEdits)
        session.send(ChatDraft(text: "edit files", permission: .acceptEdits))
        session.apply(.turnCompleted(summary: nil, usage: nil))
        session.addReview(changes: [
            RunFileChange(path: "notes.txt", kind: .modified, before: .text("a\nb\n"), after: .text("a\nc\n"), isReported: true),
            RunFileChange(path: "logo.png", kind: .created, before: nil, after: .unavailable, isReported: false),
        ])
        session.addReview(changes: [RunFileChange(path: "x.txt", kind: .deleted, before: .text("x"), after: nil, isReported: true)])
        let first = session.reviews[0].id
        session.markReverted(["notes.txt"], in: first)
        session.markReviewed(session.reviews[1].id)

        let loaded = try #require(ChatArchive.decode(ChatArchive.encode(session)))
        #expect(loaded.reviews == session.reviews)
        #expect(loaded.reviews[0].changes[0].hunks.count == 1)
        #expect(loaded.run.hasUnreviewedEdits)
        #expect(!ChatArchive.sameStoredContent(loaded, { var s = loaded; s.markReviewed(); return s }()))
    }

    /// Quitting mid-reply: plan access and unsynced edits must outlast it, as neither is sent again.
    @Test func aReplyRunningOnAHostKeepsItsPlanAccessAndEdits() throws {
        var session = ChatSession(id: "chat:4", title: "Host", provider: .claude, permission: .acceptEdits)
        session.send(ChatDraft(text: "edit files", permission: .acceptEdits))
        let record = HostTaskRecord(hostID: UUID(), hostName: "nuc", instance: UUID(), run: ExecutionRun(worktree: Worktree(workspace: .init(), host: .init()), kind: .agent),
                                    worktreePath: "/w", label: "Chat", command: "")
        session.hostRun = HostChatRun(record: record, cursor: 7, planSession: UUID())
        let edited = Date(timeIntervalSince1970: 1_800_000_000.9)
        session.hostEdits = ["notes.txt": edited]

        let loaded = try #require(ChatArchive.decode(ChatArchive.encode(session)))
        #expect(loaded.hostRun?.planSession == session.hostRun?.planSession && loaded.hostRun?.cursor == 7)
        // A sync earlier in the same second hasn't seen the edit.
        var sync = HostSyncRecord()
        sync.synced = edited.addingTimeInterval(-0.4)
        #expect(sync.mayDiffer("notes.txt", editedAt: loaded.hostEdits["notes.txt"]))
        sync.synced = edited.addingTimeInterval(0.4)
        #expect(!sync.mayDiffer("notes.txt", editedAt: loaded.hostEdits["notes.txt"]))
    }

    @Test func savedChatsComeBackWithTranscriptsAndFinishedState() throws {
        let main = try scratch()
        defer { try? FileManager.default.removeItem(at: main) }
        var chats = ChatSessions()
        let first = chats.add(provider: .claude, permission: .plan, pinnedSkills: ["plan"])
        chats.update(first.id) { session in
            session.send(ChatDraft(text: "Plan a notes app", attachments: [.file("let x = 1", path: "Main.swift")],
                                   permission: .plan, skills: ["plan"]),
                         helpTopic: "Chats › Plan your project")
            session.apply(.assistantTextDelta(messageID: nil, text: "Goal: notes"))
            session.apply(.turnCompleted(summary: nil, usage: nil))
        }
        let finishedAt = Date(timeIntervalSince1970: 1_800_000_000)
        chats.finish(first.id, at: finishedAt)
        let second = chats.add(provider: .fixture, permission: .acceptEdits)
        chats.update(second.id) { $0.send(ChatDraft(text: "Still streaming", permission: .acceptEdits)) }
        _ = chats.add(provider: .claude) // empty: not written

        let saved = ChatArchive.sync(chats, saved: [:], main: main)
        #expect(Set(saved.keys) == [first.id, second.id])
        #expect(FileManager.default.fileExists(atPath: main.appending(path: ".pre/.gitignore").path))

        let loaded = ChatArchive.load(main: main)
        #expect(loaded.map(\.id) == [first.id, second.id])
        #expect(loaded[0].messages == chats.session(first.id)!.messages)
        #expect(loaded[0].finished == finishedAt)
        #expect(loaded[0].permission == .plan)
        #expect(loaded[0].pinnedSkills == ["plan"])
        #expect(loaded[0].messages[0].attachments.first?.title == "Main.swift")
        #expect(loaded[1].permission == .acceptEdits)
        #expect(!loaded[1].isRunning)
        #expect(loaded[1].messages.last?.text == ChatArchive.interruptedNotice)

        var restored = ChatSessions()
        restored.restore(loaded)
        #expect(restored.past.map(\.id) == [first.id])
        #expect(restored.active.map(\.id) == [second.id])
        let third = restored.add(provider: .claude)
        #expect(third.id.hasPrefix(ChatSessions.idPrefix))
        #expect(third.id != first.id && third.id != second.id)
    }

    @Test func newChatsNeverReuseRestoredOrDeletedIDs() throws {
        let main = try scratch()
        defer { try? FileManager.default.removeItem(at: main) }
        var chats = ChatSessions()
        var session = ChatSession(id: "chat:7", title: "Old", provider: .claude)
        session.send(ChatDraft(text: "Old"))
        session.apply(.turnCompleted(summary: nil, usage: nil))
        chats.restore([session])
        let added = chats.add(provider: .claude)
        #expect(added.id != "chat:7")

        var saved = ChatArchive.sync(chats, saved: [:], main: main)
        #expect(saved.keys.sorted() == ["chat:7"])
        chats.remove("chat:7")
        saved = ChatArchive.sync(chats, saved: saved, main: main)
        #expect(saved.isEmpty)
        #expect(ChatArchive.load(main: main).isEmpty)

        var fresh = ChatSessions()
        let next = fresh.add(provider: .claude)
        #expect(next.id != "chat:7" && next.id != added.id)
    }

    @Test func pinsAreSavedBeforeTheFirstMessageAndCanBeRemoved() throws {
        let main = try scratch()
        defer { try? FileManager.default.removeItem(at: main) }
        var chats = ChatSessions()
        let session = chats.add(provider: .fixture)
        let pin = PinnedChatContext(attachment: .file("let x = 1", path: "Main.swift"), source: "file:/Main.swift")
        chats.update(session.id) { $0.pinnedContext = [pin] }
        let saved = ChatArchive.sync(chats, saved: [:], main: main)
        #expect(ChatArchive.load(main: main).first?.pinnedContext == [pin])
        chats.update(session.id) { $0.pinnedContext = [] }
        _ = ChatArchive.sync(chats, saved: saved, main: main)
        #expect(ChatArchive.load(main: main).first?.pinnedContext == [])
    }

    @Test func stepIDPersistsInLocalChatArchiveAndFiltersByStep() throws {
        let main = try scratch()
        defer { try? FileManager.default.removeItem(at: main) }
        var chats = ChatSessions()
        let linked = chats.add(provider: .fixture, stepID: "19f")
        let other = chats.add(provider: .fixture, stepID: "19g")
        _ = chats.add(provider: .fixture) // unlinked & empty: not written

        let saved = ChatArchive.sync(chats, saved: [:], main: main)
        #expect(Set(saved.keys) == [linked.id, other.id])

        let loaded = ChatArchive.load(main: main)
        #expect(loaded.first { $0.id == linked.id }?.stepID == "19f")
        #expect(loaded.first { $0.id == other.id }?.stepID == "19g")

        var restored = ChatSessions()
        restored.restore(loaded)
        #expect(restored.sessions(forStep: "19f").map(\.id) == [linked.id])
        #expect(restored.sessions(forStep: "19g").map(\.id) == [other.id])
        #expect(restored.sessions(forStep: "none").isEmpty)
    }

    @Test func unreadAndFailureStateSurviveRoundTrip() throws {
        var session = ChatSession(id: "chat:8", title: "Failed", provider: .claude)
        session.send(ChatDraft(text: "run something"))
        session.apply(.failed(kind: .protocolError, message: "CLI crashed"), isShown: false)

        let loaded = try #require(ChatArchive.decode(ChatArchive.encode(session)))
        #expect(loaded.isUnread)
        #expect(loaded.run.lastFailure?.kind == .protocolError)
        #expect(loaded.run.lastFailure?.message == "CLI crashed")
        #expect(loaded.run.badge == .failed)
        #expect(!ChatAutoArchiveTracker.isEligible(
            session: loaded, isShown: false, isPinned: false,
            hasDraft: false, hasBackgroundTasks: false, hasRunningReview: false
        ))
        #expect(!ChatArchive.sameStoredContent(loaded, { var s = loaded; s.isUnread = false; return s }()))
    }

    @Test func unreadableFilesAreSkipped() throws {
        let main = try scratch()
        defer { try? FileManager.default.removeItem(at: main) }
        let folder = ChatArchive.folder(main: main)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("not json".utf8).write(to: folder.appending(path: "1.json"))
        try Data(#"{"version":99}"#.utf8).write(to: folder.appending(path: "2.json"))
        #expect(ChatArchive.load(main: main).isEmpty)
    }
}
