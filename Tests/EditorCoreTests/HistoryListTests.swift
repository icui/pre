import Foundation
import Testing
@testable import EditorCore
@testable import PreAgents

@Suite struct HistoryListTests {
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
        #expect(HistorySegment(SmartEntry(id: "git-commit/x", kind: .commit, title: "x")) == nil)
        #expect(HistorySegment(SmartEntry(id: TerminalHistory.idPrefix + "1", kind: .terminal, title: "zsh")) == .terminals)
        #expect(HistorySegment(SmartEntry(id: "terminal-1", kind: .terminal, title: "zsh")) == nil)
        #expect(HistorySegment(SmartEntry(id: "file:/a", kind: .file, title: "a")) == nil)
    }
}
