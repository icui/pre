import Foundation
import Testing
@testable import EditorCore

@Suite struct RunRevertTests {
    private func change(_ before: String?, _ after: String?, path: String = "f.txt") -> RunFileChange {
        let kind: RunFileChange.Kind = before == nil ? .created : after == nil ? .deleted : .modified
        return RunFileChange(path: path, kind: kind, before: before.map(RunFileChange.Content.text),
                             after: after.map(RunFileChange.Content.text), isReported: true)
    }

    private let pre = "a\nb\nc\nd\ne\nf\ng\nh\ni\nj\n"
    /// The run changed line 2.
    private var post: String { pre.replacingOccurrences(of: "b\n", with: "B (agent)\n") }

    // MARK: Clean revert

    @Test func cleanRevertRestoresDeletesAndRecreates() {
        let modified = RunRevertPlan(change: change(pre, post), current: post)
        #expect(modified.status == .clean)
        #expect(modified.action() == .write(pre))
        let created = RunRevertPlan(change: change(nil, "new\n"), current: "new\n")
        #expect(created.action() == .delete)
        let deleted = RunRevertPlan(change: change("old\n", nil), current: nil)
        #expect(deleted.action() == .write("old\n"))
    }

    @Test func alreadyRevertedAndUnavailableDoNothing() {
        #expect(RunRevertPlan(change: change(pre, post), current: pre).status == .alreadyReverted)
        #expect(RunRevertPlan(change: change(nil, "x\n"), current: nil).status == .alreadyReverted)
        let binary = RunFileChange(path: "i.bin", kind: .modified, before: .unavailable, after: .unavailable, isReported: true)
        let plan = RunRevertPlan(change: binary, current: nil, currentIsText: false)
        guard case .unavailable = plan.status else { Issue.record("expected unavailable"); return }
        #expect(plan.action() == nil)
        guard case .unavailable = RunRevertPlan(change: change(pre, post), current: nil, currentIsText: false).status
        else { Issue.record("expected unavailable"); return }
    }

    // MARK: Overlap detection

    /// Edits after the run away from the run's lines are kept; only the run's change goes.
    @Test func laterEditsElsewhereAreKept() {
        let current = post.replacingOccurrences(of: "i\n", with: "I (mine)\n")
        let plan = RunRevertPlan(change: change(pre, post), current: current)
        #expect(plan.status == .merged)
        #expect(plan.conflicts.isEmpty)
        #expect(plan.action() == .write(pre.replacingOccurrences(of: "i\n", with: "I (mine)\n")))
    }

    @Test func editingTheRunsLinesIsAnOverlap() {
        let current = post.replacingOccurrences(of: "B (agent)\n", with: "B (agent, then mine)\n")
        let plan = RunRevertPlan(change: change(pre, post), current: current)
        #expect(plan.status == .overlaps)
        #expect(plan.conflicts.count == 1)
        let conflict = plan.conflicts[0]
        #expect(conflict.baseText == "B (agent)\n")
        #expect(conflict.mineText == "B (agent, then mine)\n")
        #expect(conflict.theirsText == "b\n")
        #expect(conflict.mineLine == 2)
    }

    /// Touching lines (an edit right next to the run's) count as an overlap, as in Git.
    @Test func adjacentEditIsAnOverlap() {
        let current = post.replacingOccurrences(of: "c\n", with: "C (mine)\n")
        let plan = RunRevertPlan(change: change(pre, post), current: current)
        #expect(plan.status == .overlaps)
        #expect(plan.conflicts[0].baseText == "B (agent)\nc\n")
        #expect(plan.conflicts[0].theirsText == "b\nc\n")
    }

    // MARK: Three-way merge

    @Test func resolvingTakesTheChosenSidePerOverlap() {
        // The run changed lines 2 and 8; the person then edited both.
        let post = pre.replacingOccurrences(of: "b\n", with: "B\n").replacingOccurrences(of: "h\n", with: "H\n")
        let current = post.replacingOccurrences(of: "B\n", with: "B2\n").replacingOccurrences(of: "H\n", with: "H2\n")
            .replacingOccurrences(of: "e\n", with: "E (mine)\n")
        let plan = RunRevertPlan(change: change(pre, post), current: current)
        #expect(plan.conflicts.count == 2)
        #expect(plan.action(choosing: [.theirs, .mine])
            == .write("a\nb\nc\nd\nE (mine)\nf\ng\nH2\ni\nj\n"))
        #expect(plan.action(choosing: [.mine, .mine]) == nil) // keeping yours everywhere leaves the file as is
        #expect(plan.action(choosing: [.theirs, .theirs]) == .write(pre.replacingOccurrences(of: "e\n", with: "E (mine)\n")))
    }

    @Test func sameChangeOnBothSidesIsNotAConflict() {
        let merge = ThreeWayMerge(base: "x\ny\n", mine: "x\nz\n", theirs: "x\nz\n")
        #expect(!merge.hasConflicts)
        #expect(merge.text() == "x\nz\n")
    }

    @Test func insertionsAndDeletionsMerge() {
        let merge = ThreeWayMerge(base: "1\n2\n3\n4\n5\n6\n", mine: "0\n1\n2\n3\n4\n5\n6\n", theirs: "1\n2\n3\n4\n6\n")
        #expect(!merge.hasConflicts)
        #expect(merge.text() == "0\n1\n2\n3\n4\n6\n")
    }

    /// A file the run created and the person then edited: removing it would drop their lines.
    @Test func createdFileEditedAfterwardsOverlaps() {
        let plan = RunRevertPlan(change: change(nil, "one\ntwo\n"), current: "one\ntwo (mine)\n")
        #expect(plan.status == .overlaps)
        #expect(plan.action(choosing: [.theirs]) == .delete)
        #expect(plan.action(choosing: [.mine]) == nil)
    }
}

@Suite struct RunRevertDiskTests {
    @Test func applyWritesDeletesAndRefusesAFileChangedSincePlanning() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "run-revert-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Data("after\n".utf8).write(to: root.appending(path: "m.txt"))
        try Data("new\n".utf8).write(to: root.appending(path: "c.txt"))
        let modified = RunFileChange(path: "m.txt", kind: .modified, before: .text("before\n"), after: .text("after\n"), isReported: true)
        let created = RunFileChange(path: "c.txt", kind: .created, before: nil, after: .text("new\n"), isReported: true)
        let deleted = RunFileChange(path: "sub/d.txt", kind: .deleted, before: .text("gone\n"), after: nil, isReported: true)
        let plans = [modified, created, deleted].map { RunRevertPlan.make(for: $0, root: root) }
        #expect(plans.map(\.status) == [.clean, .clean, .clean])
        try Data("after, edited again\n".utf8).write(to: root.appending(path: "m.txt"))
        #expect(throws: RunRevertPlan.ApplyError.changedSincePlanned) { try plans[0].apply(root: root) }
        #expect(try plans[1].apply(root: root))
        #expect(try plans[2].apply(root: root))
        #expect(!FileManager.default.fileExists(atPath: root.appending(path: "c.txt").path))
        #expect(try String(contentsOf: root.appending(path: "sub/d.txt"), encoding: .utf8) == "gone\n")
    }
}

@Suite struct RunRevertReviewFixTests {
    /// CRLF lines are split one by one, so a later edit elsewhere isn't one big overlap.
    @Test func crlfLaterEditElsewhereIsKept() {
        let pre = (1...20).map { "line \($0)\r\n" }.joined()
        let post = pre.replacingOccurrences(of: "line 2\r\n", with: "line 2 (agent)\r\n")
        let current = post.replacingOccurrences(of: "line 20\r\n", with: "line 20 (mine)\r\n")
        let change = RunFileChange(path: "w.txt", kind: .modified, before: .text(pre), after: .text(post), isReported: true)
        let plan = RunRevertPlan(change: change, current: current)
        #expect(plan.status == .merged)
        #expect(plan.action() == .write(pre.replacingOccurrences(of: "line 20\r\n", with: "line 20 (mine)\r\n")))
        #expect(LineDiff.hunks(old: pre, new: post).count == 1)
    }

    /// A folder replaced by a link out of the workspace is refused, so nothing outside is deleted.
    @Test func symlinkedFolderOutsideTheWorkspaceIsRefused() throws {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appending(path: "run-revert-link-\(UUID().uuidString)")
        let root = base.appending(path: "ws"), outside = base.appending(path: "outside")
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        try fm.createDirectory(at: outside, withIntermediateDirectories: true)
        try Data("report\n".utf8).write(to: outside.appending(path: "report.txt"))
        try fm.createSymbolicLink(at: root.appending(path: "output"), withDestinationURL: outside)
        let created = RunFileChange(path: "output/report.txt", kind: .created, before: nil, after: .text("report\n"), isReported: true)
        let plan = RunRevertPlan.make(for: created, root: root)
        guard case .unavailable = plan.status else { Issue.record("expected unavailable, got \(plan.status)"); return }
        #expect(fm.fileExists(atPath: outside.appending(path: "report.txt").path))
        // A file the run deleted in a missing folder is still recreated inside the workspace.
        let deleted = RunFileChange(path: "new/dir/a.txt", kind: .deleted, before: .text("a\n"), after: nil, isReported: true)
        #expect(RunRevertPlan.make(for: deleted, root: root).status == .clean)
    }
}
