import Testing
@testable import EditorCore

@Suite("SplitDiff")
struct SplitDiffTests {
    @Test("Pairs removed and added runs side-by-side with intraline highlights")
    func pairsRemovedAndAdded() {
        let patch = """
        diff --git a/Hello.swift b/Hello.swift
        index 1111111..2222222 100644
        --- a/Hello.swift
        +++ b/Hello.swift
        @@ -1,4 +1,5 @@ func greet()
         let a = 1
        -let greeting = "Hello"
        +let greeting = "Hi"
        +let extra = true
         print(greeting)
        """

        let doc = SplitDiffDocument.parse(patch)
        #expect(doc.hasSplitContent)
        #expect(doc.preamble.isEmpty)
        #expect(doc.files.count == 1)

        let file = doc.files[0]
        #expect(file.displayPath == "Hello.swift")
        #expect(file.statusLabel == nil)
        #expect(file.hunks.count == 1)

        let rows = file.hunks[0].rows
        #expect(rows.count == 4)

        // Row 0: context
        #expect(rows[0].left?.lineNumber == 1)
        #expect(rows[0].right?.lineNumber == 1)
        #expect(rows[0].left?.text == "let a = 1")
        #expect(rows[0].right?.text == "let a = 1")
        #expect(rows[0].left?.kind == .context)

        // Row 1: paired removed + added with intraline highlight
        #expect(rows[1].left?.lineNumber == 2)
        #expect(rows[1].left?.text == #"let greeting = "Hello""#)
        #expect(rows[1].left?.kind == .removed)
        if let range = rows[1].left?.highlightRange, let text = rows[1].left?.text {
            #expect(String(text[range]) == "ello")
        } else {
            Issue.record("Expected intraline highlight on removed line")
        }

        #expect(rows[1].right?.lineNumber == 2)
        #expect(rows[1].right?.text == #"let greeting = "Hi""#)
        #expect(rows[1].right?.kind == .added)
        if let range = rows[1].right?.highlightRange, let text = rows[1].right?.text {
            #expect(String(text[range]) == "i")
        } else {
            Issue.record("Expected intraline highlight on added line")
        }

        // Row 2: unpaired added line (left is nil)
        #expect(rows[2].left == nil)
        #expect(rows[2].right?.lineNumber == 3)
        #expect(rows[2].right?.text == "let extra = true")
        #expect(rows[2].right?.kind == .added)

        // Row 3: context
        #expect(rows[3].left?.lineNumber == 3)
        #expect(rows[3].right?.lineNumber == 4)
        #expect(rows[3].left?.text == "print(greeting)")

        // Unified rows preserve order (removed before added), dual line numbers, and intraline highlights
        let unified = file.hunks[0].unifiedRows
        #expect(unified.count == 5)
        #expect(unified[0].oldLineNumber == 1)
        #expect(unified[0].newLineNumber == 1)
        #expect(unified[0].kind == .context)
        #expect(unified[1].oldLineNumber == 2)
        #expect(unified[1].newLineNumber == nil)
        #expect(unified[1].kind == .removed)
        if let range = unified[1].highlightRange {
            #expect(String(unified[1].text[range]) == "ello")
        } else {
            Issue.record("Expected intraline highlight on unified removed row")
        }
        #expect(unified[2].oldLineNumber == nil)
        #expect(unified[2].newLineNumber == 2)
        #expect(unified[2].kind == .added)
        if let range = unified[2].highlightRange {
            #expect(String(unified[2].text[range]) == "i")
        } else {
            Issue.record("Expected intraline highlight on unified added row")
        }
        #expect(unified[3].oldLineNumber == nil)
        #expect(unified[3].newLineNumber == 3)
        #expect(unified[3].text == "let extra = true")
        #expect(unified[4].oldLineNumber == 3)
        #expect(unified[4].newLineNumber == 4)
    }

    @Test("Parses commit preamble and multiple files")
    func multiFileCommit() {
        let patch = """
        commit abcdef123456
        Author: Dev <dev@example.com>

            Update two files

        diff --git a/One.txt b/One.txt
        new file mode 100644
        --- /dev/null
        +++ b/One.txt
        @@ -0,0 +1,1 @@
        +first
        diff --git a/Two.txt b/Two.txt
        deleted file mode 100644
        --- a/Two.txt
        +++ /dev/null
        @@ -1,1 +0,0 @@
        -second
        """

        let doc = SplitDiffDocument.parse(patch)
        #expect(doc.hasSplitContent)
        #expect(doc.preamble.first?.tone == .commit)
        #expect(doc.files.count == 2)
        #expect(doc.files[0].displayPath == "One.txt")
        #expect(doc.files[0].statusLabel == "New file")
        #expect(doc.files[0].hunks[0].rows[0].left == nil)
        #expect(doc.files[0].hunks[0].rows[0].right?.text == "first")
        #expect(doc.files[1].displayPath == "Two.txt")
        #expect(doc.files[1].statusLabel == "Deleted")
        #expect(doc.files[1].hunks[0].rows[0].left?.text == "second")
        #expect(doc.files[1].hunks[0].rows[0].right == nil)
    }

    @Test("Falls back to unified for combined diffs and plain messages")
    func fallbackCases() {
        let combined = """
        diff --cc Conflict.swift
        index 111,222..333
        --- a/Conflict.swift
        +++ b/Conflict.swift
        @@@ -1,2 -1,2 +1,3 @@@
          a
        - old
        + b
         +c
        """
        let document = SplitDiffDocument.parse(combined)
        #expect(!document.hasSplitContent)
        let rows = document.files.first?.hunks.first?.unifiedRows ?? []
        #expect(rows.map(\.parentMarkers) == ["  ", "- ", "+ ", " +"])
        #expect(rows.map(\.text) == ["a", "old", "b", "c"])
        #expect(rows.map(\.newLineNumber) == [1, nil, 2, 3])
        #expect(rows.map(\.kind) == [.context, .removed, .added, .added])
        #expect(!SplitDiffDocument.parse("No differences.").hasSplitContent)
        #expect(!SplitDiffDocument.parse("").hasSplitContent)
    }

    @Test("Parses standalone hunk with insideFile true")
    func standaloneHunk() {
        let hunk = """
        @@ -10,2 +10,2 @@
        -oldValue
        +newValue
         same
        """
        let doc = SplitDiffDocument.parse(hunk, insideFile: true, minLineNumberWidth: 3)
        #expect(doc.hasSplitContent)
        #expect(doc.files.count == 1)
        #expect(doc.files[0].lineNumberWidth == 3)
        #expect(doc.files[0].hunks[0].rows.count == 2)
        #expect(doc.files[0].hunks[0].rows[0].left?.lineNumber == 10)
        #expect(doc.files[0].hunks[0].rows[0].right?.lineNumber == 10)
    }

    @Test("Captures old mode / new mode changes alongside hunks")
    func capturesModeChange() {
        let patch = """
        diff --git a/run.sh b/run.sh
        old mode 100644
        new mode 100755
        index 1111111..2222222
        --- a/run.sh
        +++ b/run.sh
        @@ -1 +1 @@
        -echo old
        +echo new
        """
        let doc = SplitDiffDocument.parse(patch)
        #expect(doc.hasSplitContent)
        #expect(doc.files.count == 1)
        #expect(doc.files[0].displayPath == "run.sh")
        #expect(doc.files[0].modeChange == "100644 → 100755")
    }
}
