import Foundation
import PreCore
import Testing
@testable import EditorCore
@testable import PreAgents

@Suite struct RunStackTests {
    private func change(_ path: String, _ before: String?, _ after: String?, reported: Bool = true) -> RunFileChange {
        let kind: RunFileChange.Kind = before == nil ? .created : after == nil ? .deleted : .modified
        return RunFileChange(path: path, kind: kind, before: before.map { .text($0) }, after: after.map { .text($0) },
                             isReported: reported)
    }

    @Test func spansBothRunsPerFile() {
        let earlier = RunReview(afterMessageID: nil, changes: [
            change("a", "1\n", "2\n"), change("tmp", nil, "x\n"), change("only-first", "a\n", "b\n"),
        ])
        let later = RunReview(afterMessageID: UUID(), changes: [
            change("a", "2\n", "3\n"), change("tmp", "x\n", nil), change("new", nil, "n\n"),
        ])
        let stacked = RunReview.stacking(earlier, under: later)
        #expect(stacked.id == later.id)
        #expect(stacked.afterMessageID == later.afterMessageID)
        #expect(stacked.changes.map(\.path) == ["a", "only-first", "new"])
        let a = stacked.changes[0]
        #expect(a.before == .text("1\n") && a.after == .text("3\n") && a.kind == .modified && a.isReported)
    }

    @Test func dropsAFileTheSecondRunPutBack() {
        let earlier = RunReview(afterMessageID: nil, changes: [change("a", "1\n", "2\n")])
        let later = RunReview(afterMessageID: nil, changes: [change("a", "2\n", "1\n")])
        #expect(RunReview.stacking(earlier, under: later).changes.isEmpty)
    }

    @Test func editsBetweenRunsBlockStacking() {
        let earlier = RunReview(afterMessageID: nil, changes: [change("a", "1\n", "2\n"), change("b", "1\n", "2\n")])
        let later = RunReview(afterMessageID: nil, changes: [change("a", "2 mine\n", "3\n"), change("b", "2\n", "3\n")])
        #expect(RunReview.stackConflicts(earlier, under: later) == ["a"])
    }

    @Test func revertedSharedFilesBlockStacking() {
        let earlier = RunReview(afterMessageID: nil, changes: [change("a", "A\n", "B\n")])
        var later = RunReview(afterMessageID: nil, changes: [change("a", "B\n", "C\n")])
        later.revertedPaths = ["a"]
        #expect(RunReview.stackConflicts(earlier, under: later) == ["a"])
    }

    @Test func revertedAndReviewedFollowTheRuns() {
        var earlier = RunReview(afterMessageID: nil, changes: [change("a", "1\n", "2\n"), change("b", "1\n", "2\n")])
        earlier.revertedPaths = ["b"]
        earlier.isReviewed = true
        let later = RunReview(afterMessageID: nil, changes: [change("a", "2\n", "5\n")])
        #expect(RunReview.stackConflicts(earlier, under: later).isEmpty)
        let stacked = RunReview.stacking(earlier, under: later)
        #expect(stacked.revertedPaths == ["b"])
        #expect(stacked.isReviewed == false)
    }

    @Test func sessionReplacesBothCards() {
        var session = ChatSession(id: "chat:1", title: "t", provider: .claude)
        session.addReview(changes: [change("a", "1\n", "2\n")])
        session.addReview(changes: [change("a", "2\n", "3\n")])
        let earlier = session.reviews[0], later = session.reviews[1]
        let stacked = RunReview.stacking(earlier, under: later)
        let applied = session.applyStack(stacked, earlier: earlier, later: later)
        #expect(applied)
        #expect(session.reviews.map { $0.id } == [later.id])
        let again = session.applyStack(stacked, earlier: earlier, later: later)
        #expect(!again)
    }

    @Test func filesTheHostDidNotSendStackByPath() {
        func omit(_ path: String, _ reason: WorktreeChanges.Omission.Reason) -> WorktreeChanges.Omission { .init(path: path, reason: reason) }
        let earlier = RunReview(afterMessageID: nil, changes: [change("a", "1\n", "2\n")], omitted: [omit("logo.png", .binary), omit("big", .tooLarge)])
        let later = RunReview(afterMessageID: nil, changes: [change("a", "2\n", "3\n")], omitted: [omit("logo.png", .tooLarge)])
        #expect(RunReview.canStack(earlier, under: later) && RunReview.stackConflicts(earlier, under: later).isEmpty)
        let stacked = RunReview.stacking(earlier, under: later)
        #expect(stacked.omitted == [omit("big", .tooLarge), omit("logo.png", .tooLarge)] && stacked.changedCount == 3)

        // A diff on one card only can't span both runs.
        let shrunk = RunReview(afterMessageID: nil, changes: [change("big", "1\n", "2\n")])
        #expect(RunReview.stackConflicts(earlier, under: shrunk) == ["big"])
        #expect(RunReview.stackConflicts(shrunk, under: earlier) == ["big"])
    }

    @Test func omittedFilesFollowTheirChat() {
        var changes = WorktreeChanges(baseline: "a", revision: "b")
        changes.omitted = [.init(path: "mine.png", reason: .binary), .init(path: "theirs.png", reason: .binary)]
        let review = RunReview(host: changes, afterMessageID: nil, reported: ["mine.png"], elsewhere: ["mine.png", "theirs.png"])
        #expect(review.omitted?.map(\.path) == ["mine.png"])
        #expect(ChatAttachment.runChanges(review).text.contains("mine.png (changed, not included: Not UTF-8 text)"))
    }
}
