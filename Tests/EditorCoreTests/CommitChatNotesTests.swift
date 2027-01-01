import Foundation
import Testing
@testable import EditorCore
@testable import PreAgents
@testable import PreCore

@Suite struct CommitChatNotesTests {
    private typealias Turn = (asked: String, said: String, edits: [(path: String, before: String?, after: String?)])

    private func chat(_ turns: [Turn]) -> ChatSession {
        var session = ChatSession(id: "chat:1", title: "Chat", provider: .fixture)
        for turn in turns {
            session.messages.append(ChatMessage(role: .user, text: turn.asked))
            session.messages.append(ChatMessage(role: .assistant, text: turn.said))
            session.addReview(changes: turn.edits.map { edit in
                RunFileChange(path: edit.path, kind: edit.before == nil ? .created : edit.after == nil ? .deleted : .modified,
                              before: edit.before.map { .text($0) }, after: edit.after.map { .text($0) }, isReported: false)
            })
        }
        return session
    }

    private func file(_ path: String, _ committed: String?, _ current: String?) -> CommitFileVersions {
        func version(_ text: String?) -> CommitFileVersions.Version { text.map { CommitFileVersions.blob(Data($0.utf8)) } ?? .absent }
        return CommitFileVersions(path: path, committed: version(committed), current: version(current))
    }

    private func said(_ files: [CommitFileVersions], _ sessions: [ChatSession], folder: String = "") -> [String?] {
        CommitChatNotes.notes(for: files, in: sessions, folder: folder).map(\.reported)
    }

    @Test func followsTurnsBackToTheLastCommitOnly() {
        let session = chat([("Yes", "committed", [("a", "0", "1")]), ("Yes", "first", [("a", "1", "2")]), ("Yes", "second", [("a", "2", "3")])])
        #expect(said([file("a", "1", "3")], [session]) == ["first", "second"])
        // Nothing of it is left to commit.
        #expect(said([file("a", "3", "4")], [session]) == [])
    }

    @Test func leavesOutUndoneTurnsAndOtherWork() {
        let undone = chat([("Yes", "undone", [("a", "1", "x")])])
        let kept = chat([("Yes", "kept", [("a", "1", "2"), ("b", nil, "new"), ("c", "1", nil)])])
        let other = chat([("Yes", "aside", [("d", "1", "2")])])
        let files = [file("a", "1", "2"), file("b", nil, "new"), file("c", "1", nil), file("d", "1", "2")]
        #expect(said(files, [undone, kept, other]) == ["kept"])
    }

    @Test func handEditedFilesCountOnlyWhileTheTurnIsStillThere() {
        let wide = chat([("Yes", "wide", [("a", "1", "2"), ("b", "1", "2"), ("c", "1", "2")])])
        let narrow = chat([("Yes", "narrow", [("c", "2", "3"), ("d", "1", "2"), ("e", "1", "2")])])
        // Without its hand-edited files, the first turn would have too few to be kept.
        #expect(said([file("a", "1", "by hand"), file("b", "1", "by hand"), file("c", "1", "3"), file("d", "1", "2"), file("e", "1", "2")],
                     [wide, narrow]) == ["wide", "narrow"])
        // Its edit was discarded and another made by hand.
        #expect(said([file("a", "1", "by hand")], [wide]) == [])
    }

    @Test func stackedCardKeepsEveryTurn() {
        var session = chat([("Yes", "feature", [("a", "1", "2")]), ("Yes", "docs", [("b", "1", "2")])])
        let (earlier, later) = (session.reviews[0], session.reviews[1])
        let stacked = session.applyStack(RunReview.stacking(earlier, under: later), earlier: earlier, later: later)
        #expect(stacked)
        #expect(said([file("a", "1", "2")], [session]) == ["feature", "docs"])
    }

    @Test func localPathsStartInTheChatFolder() {
        let session = chat([("Yes", "turn", [("a", "1", "2")])])
        #expect(said([file("app/a", "1", "2")], [session], folder: "app/") == ["turn"])
        #expect(said([file("app/a", "1", "2")], [session]) == [])
    }

    @Test func shortRequestsAreLeftOut() {
        let session = chat([("Yes", "one", [("a", "1", "2")]), ("Make the sidebar icons smaller", "two", [("a", "2", "3")])])
        #expect(CommitChatNotes.notes(for: [file("a", "1", "3")], in: [session]).map(\.asked) == [nil, "Make the sidebar icons smaller"])
    }

    @Test func readsVersionsFromAPatch() {
        #expect(CommitFileVersions.blob(Data("hello\n".utf8)) == .blob("ce013625030ba8dba906f756967f9e9ca394464a"))
        let patch = """
        diff --git a/a.txt b/a.txt
        index ce01362..cc628cc 100644
        --- a/a.txt
        +++ b/a.txt
        @@ -1 +1 @@
        -hello
        +index 1..2
        diff --git a/new b/new
        new file mode 100644
        index 0000000..ce01362
        diff --git a/gone b/gone
        deleted file mode 100644
        index ce01362..0000000
        diff --git a/unhashed b/unhashed
        index ce01362..0000000 100644
        """
        #expect(CommitFileVersions.parse(patch: patch) == [
            CommitFileVersions(path: "a.txt", committed: .blob("ce01362"), current: .blob("cc628cc")),
            CommitFileVersions(path: "new", committed: .absent, current: .blob("ce01362")),
            CommitFileVersions(path: "gone", committed: .blob("ce01362"), current: .absent),
            CommitFileVersions(path: "unhashed", committed: .blob("ce01362"), current: .unknown)
        ])
    }
}
