import Foundation
import Testing
@testable import EditorCore

@Suite struct HistoryListTests {
    @Test func parsesCommitLog() {
        let hash1 = String(repeating: "a", count: 40), hash2 = String(repeating: "b", count: 40)
        let raw = "\(hash1)\0Fix parser\0Ada\01700000000\0\(hash2)\0\0Bob\01600000000\0"
        let commits = HistoryCommit.parse(Data(raw.utf8))
        #expect(commits.count == 2)
        #expect(commits[0].subject == "Fix parser")
        #expect(commits[0].author == "Ada")
        #expect(commits[0].date == Date(timeIntervalSince1970: 1_700_000_000))
        #expect(commits[0].entry.id == "git-commit/" + hash1)
        #expect(commits[1].entry.title == "Untitled commit")
        #expect(HistoryCommit.parse(Data()).isEmpty)
    }

    @Test func filterNeedsEveryWord() {
        #expect(HistoryFilter.matches("", ["anything"]))
        #expect(HistoryFilter.matches("fix ADA", ["Fix parser", "Ada"]))
        #expect(!HistoryFilter.matches("fix bob", ["Fix parser", "Ada"]))
        #expect(HistoryFilter.matches("cafe", ["Café", nil]))
        #expect(HistoryFilter.matches("05AB", ["Fix"], prefixes: ["05ab12"]))
        #expect(!HistoryFilter.matches("ab12", ["Fix"], prefixes: ["05ab12"]))
    }

    @Test func segmentsForPastItems() {
        #expect(HistorySegment(SmartEntry(id: "c", kind: .chat, title: "Chat")) == .chats)
        #expect(HistorySegment(SmartEntry(id: "git-commit/x", kind: .commit, title: "x")) == .commits)
        #expect(HistorySegment(SmartEntry(id: TerminalHistory.idPrefix + "1", kind: .terminal, title: "zsh")) == .terminals)
        #expect(HistorySegment(SmartEntry(id: "terminal-1", kind: .terminal, title: "zsh")) == nil)
        #expect(HistorySegment(SmartEntry(id: "file:/a", kind: .file, title: "a")) == nil)
    }
}
