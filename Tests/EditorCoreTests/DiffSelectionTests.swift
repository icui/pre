import Foundation
import Testing
@testable import EditorCore

struct DiffSelectionTests {
    typealias P = DiffSelection.Position
    func file(_ patch: String) -> SplitDiffDocument.FileSection {
        SplitDiffDocument.parse(patch, insideFile: true).files[0]
    }

    @Test func plainPatchFileBoundaries() throws {
        let patch = "--- a/one\n+++ b/one\n@@ -1 +1 @@\n--- old\n+++ new\n"
            + "--- a/two\tdate\n+++ b/two\tdate\n@@ -0,0 +1,2 @@\n+x\n+y\n"
            + "--- a/three\n+++ b/three\n@@ -1 +0,0 @@\n-z\n"
        for inside in [true, false] {
            let files = SplitDiffDocument.parse(patch, insideFile: inside).files
            try #require(files.map(\.displayPath) == ["one", "two", "three"])
            #expect(files.map { DiffSelection.all($0, side: .unified)?.copy($0) }
                    == ["-- old\n++ new\n", "x\ny\n", "z\n"])
        }
    }

    @Test func endingsNotesAndReverseSelection() {
        let f = file("@@ -1,3 +1,4 @@\n \t👋🏽é  \r\n \n-old\n\\ No newline at end of file\n+new\r\n+extra\n")
        let h = f.hunks[0]
        let old = DiffColumn(h, side: .old)
        #expect(old.lines.map { $0.source.ending } == ["\r\n", "\n", ""])
        #expect(h.rows[2].left?.ending == "")
        #expect(h.rows[3].left?.kind == .note)
        let selection = DiffSelection(fileID: 0, side: .old, anchor: P(0, old.length), head: P(0, 1))
        #expect(selection.copy(f) == "👋🏽é  \r\n\nold")
        let new = DiffColumn(h, side: .new)
        #expect(new.lines.count == 4)
        #expect(new.lines[0].source.id == old.lines[0].source.id)
        #expect(new.lines[2].source.ending == "\r\n")
        let both = file("@@ -1 +1 @@\n x\n\\ No newline at end of file\n")
        #expect(both.hunks[0].rows[0].right?.ending == "")
        #expect(file("@@ -0,0 +1 @@\n+x").hunks[0].unifiedRows[0].ending == "")
    }

    @Test func fragmentsAndVersions() {
        let f = file("@@ -10,3 +10,4 @@\n greet\n-A\n+B\n+log\n print\n@@ -50 +51 @@\n end\n")
        #expect(f.omittedLines(before: 1) == 37)
        let s = DiffSelection(fileID: 0, side: .unified, anchor: P(1, 2), head: P(0, 1))
        #expect(s.copy(f) == "reet\nA\nB\nlog\nprint\nen")
        #expect(s.copy(f, as: .old) == "reet\nA\nprint\nen")
        #expect(s.copy(f, as: .new) == "reet\nB\nlog\nprint\nen")
        #expect(s.range(file: 1, hunk: 0, length: 20) == nil)
        #expect(s.mapped(f, split: true) == nil)
        let old = DiffSelection(fileID: 0, side: .old, anchor: P(0, 0), head: P(0, 14))
        #expect(old.mapped(f, split: false) == nil)
        let context = DiffSelection(fileID: 0, side: .old, anchor: P(0, 12), head: P(0, 8))
        let mapped = context.mapped(f, split: false)
        #expect(mapped?.copy(f) == "prin")
        #expect(mapped?.mapped(f, split: true)?.side == .old)
        let merge = file("@@@ -1 -1 +1 @@@\n- foo\n++bar\n")
        let all = DiffSelection(fileID: 0, side: .unified, anchor: P(0, 0), head: P(0, 8))
        #expect(all.copy(merge, as: .diff) == "- foo\n++bar\n")
    }

    @Test func partialEndpointsAndRepeatedContext() {
        let f = file("@@ -1,3 +1,3 @@\n same\n-abc\n+xyz\n same\n")
        let context = DiffSelection(fileID: 0, side: .unified, anchor: P(0, 14), head: P(0, 17))
        #expect(context.mapped(f, split: true)?.anchor == P(0, 10))
        #expect(context.mapped(f, split: true)?.side == .new)
        let mixed = DiffSelection(fileID: 0, side: .unified, anchor: P(0, 6), head: P(0, 11))
        #expect(mixed.copy(f, as: .diff) == "-bc\n+xy")
        #expect(mixed.copy(f, as: .old) == "bc\n")
        #expect(mixed.copy(f, as: .new) == "xy")
        let old = DiffSelection(fileID: 0, side: .unified, anchor: P(0, 6), head: P(0, 2))
        #expect(old.mapped(f, split: true)?.copy(f) == "me\na")
        let shorter = file("@@ -1 +1 @@\n x\n")
        #expect(context.mapped(shorter, split: true) == nil)
    }

    @Test func placeholdersAndMissingNewlineOnNewSide() {
        let f = file("@@ -1,2 +1 @@\n-a\n-b\n+changed\n\\ No newline at end of file\n")
        let h = f.hunks[0]
        #expect(h.rows[0].left?.ending == "\n")
        #expect(h.rows[0].right?.ending == "")
        #expect(DiffColumn(h, side: .new).lines.count == 1)
        let new = DiffSelection(fileID: 0, side: .new, anchor: P(0, 0), head: P(0, 8))
        #expect(new.copy(f) == "changed")
        let added = file("@@ -0,0 +1 @@\n+text\n")
        #expect(added.hunks[0].rows[0].left == nil)
        #expect(DiffColumn(added.hunks[0], side: .old).length == 0)
    }

    @Test func unifiedReplacementWithoutFinalNewline() {
        let f = file("@@ -1 +1 @@\n-old\n\\ No newline at end of file\n+new\r\n")
        let both = DiffSelection(fileID: 0, side: .unified, anchor: P(0, 8), head: P(0, 0))
        #expect(both.copy(f) == "old\nnew\r\n")
        #expect(both.copy(f, as: .diff) == "-old\n+new\r\n")
        #expect(both.copy(f, as: .old) == "old")
        #expect(both.copy(f, as: .new) == "new\r\n")
        let removed = DiffSelection(fileID: 0, side: .unified, anchor: P(0, 0), head: P(0, 4))
        #expect(removed.copy(f) == "old")
        #expect(removed.copy(f, as: .diff) == "-old")
        #expect(removed.copy(f, as: .new).isEmpty)
        let added = DiffSelection(fileID: 0, side: .unified, anchor: P(0, 4), head: P(0, 7))
        #expect(added.copy(f, as: .old).isEmpty)
        #expect(added.copy(f, as: .new) == "new")
    }

    @Test func bandsAlignSplitRowsAndHitGaps() {
        let h = file("@@ -1,2 +1,3 @@\n a\n-b\n+c\n+d\n").hunks[0]
        var old = DiffHunkBands(h, side: .old)
        #expect(old.bands.map(\.line) == [0, 1, nil])
        var heights: [CGFloat] = [10, 10, 10]
        old.measure([0: 10, 2: 30], into: &heights)
        #expect(heights == [12, 32, 10])
        let spacing = old.align(heights)
        #expect(spacing.map(\.range) == [NSRange(location: 0, length: 2)])
        #expect(spacing.map(\.spacing) == [2])
        #expect(old.top == 1)
        #expect(old.hit(y: -1, whole: false) { 9 } == NSRange(location: 0, length: 0))
        #expect(old.hit(y: 50, whole: false) { 9 } == NSRange(location: 4, length: 0))
        #expect(old.hit(y: 100, whole: false) { 9 } == NSRange(location: 4, length: 0))
        #expect(old.hit(y: 13, whole: true) { 9 } == NSRange(location: 2, length: 2))
        #expect(old.hit(y: 43, whole: false) { 2 } == NSRange(location: 4, length: 0))
        #expect(old.hit(y: 13, whole: false) { 9 } == NSRange(location: 3, length: 0))
        #expect(DiffHunkBands(h, side: .new).bands.map(\.line) == [0, 1, 2])
    }

    @Test func pressDragAndExtendFollowOneSide() {
        let f = file("@@ -1,2 +1,3 @@\n a\n-b\n+c\n+d\n")
        let word = DiffSelection.begin(file: 0, side: .old, hunk: 0, range: NSRange(location: 2, length: 1), extending: nil)
        #expect(word.selection.anchor == P(0, 2) && word.selection.head == P(0, 3))
        #expect(word.reverseAnchor == P(0, 3))
        let back = word.selection.dragged(to: 0, range: NSRange(location: 0, length: 0), reverseAnchor: word.reverseAnchor)
        #expect(back.anchor == P(0, 3) && back.head == P(0, 0) && back.side == .old)
        #expect(back.copy(f) == "a\nb")
        let extended = DiffSelection.begin(file: 0, side: .old, hunk: 0, range: NSRange(location: 0, length: 0), extending: back)
        #expect(extended.selection.anchor == P(0, 3) && extended.selection.head == P(0, 0))
        let otherSide = DiffSelection.begin(file: 0, side: .new, hunk: 0, range: NSRange(location: 0, length: 0), extending: back)
        #expect(otherSide.selection.anchor == P(0, 0) && otherSide.selection.side == .new)
        let all = DiffSelection.all(f, side: DiffColumn.Side.new)
        #expect(all?.copy(f) == "a\nc\nd\n")
    }
}
