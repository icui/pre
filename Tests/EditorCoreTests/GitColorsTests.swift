import Testing
@testable import EditorCore

@Test func patchTonesFollowHeadersAndHunks() {
    let lines = ["commit 0123", "Author: A", "", "    subject",
                 "diff --git a/x b/x", "index 1..2 100644", "--- a/x", "+++ b/x",
                 "@@ -1,2 +1,2 @@ func", " same", "-old", "--- was a comment", "+new", "\\ No newline at end of file",
                 "diff --git a/y b/y", "new file mode 100644", "--- /dev/null", "+++ b/y", "@@ -0,0 +1 @@", "+y"]
    #expect(GitPatchColors.tones(lines) == [
        .commit, .plain, .plain, .plain,
        .meta, .meta, .meta, .meta,
        .fragment, .plain, .removed, .removed, .added, .plain,
        .meta, .meta, .meta, .meta, .fragment, .added])
    #expect(GitPatchColors.tones(["No differences.", "@@ not a hunk"]) == [.plain, .plain])
}

@Test func fragmentColorStopsBeforeFunctionContext() {
    #expect(GitPatchColors.fragmentLength("@@ -1,2 +1,2 @@ func") == 15)
    #expect(GitPatchColors.fragmentLength("@@ broken") == 9)
}

@Test func hunkHeaderStartsParseAndRejectCombinedOrMalformed() {
    #expect(GitPatchColors.parseHunkStarts("@@ -1,2 +1,2 @@ func")?.old == 1)
    #expect(GitPatchColors.parseHunkStarts("@@ -1,2 +1,2 @@ func")?.new == 1)
    #expect(GitPatchColors.parseHunkStarts("@@ -0,0 +1 @@")?.old == 0)
    #expect(GitPatchColors.parseHunkStarts("@@ -0,0 +1 @@")?.new == 1)
    #expect(GitPatchColors.parseHunkStarts("@@ -10 +25,3 @@")?.old == 10)
    #expect(GitPatchColors.parseHunkStarts("@@ -10 +25,3 @@")?.new == 25)
    #expect(GitPatchColors.parseHunkStarts("@@ -1,3 +0,0 @@")?.old == 1)
    #expect(GitPatchColors.parseHunkStarts("@@ -1,3 +0,0 @@")?.new == 0)
    #expect(GitPatchColors.parseHunkStarts("@@@ -1,2 -1,2 +1,3 @@@") == nil)
    #expect(GitPatchColors.parseHunkStarts("@@ broken") == nil)
}

@Test func patchLineNumbersTrackOldNewAndSkipNoNewline() {
    let lines = [
        "diff --git a/x b/x",
        "--- a/x",
        "+++ b/x",
        "@@ -10,3 +20,4 @@ func",
        " same",
        "-old",
        "--- was a comment",
        "+new1",
        "+new2",
        "\\ No newline at end of file",
        " tail",
        "",
    ]
    let parsed = GitPatchColors.parseLines(lines)
    #expect(parsed == [
        GitPatchLine(tone: .meta),
        GitPatchLine(tone: .meta),
        GitPatchLine(tone: .meta),
        GitPatchLine(tone: .fragment),
        GitPatchLine(tone: .plain, oldLine: 10, newLine: 20, inHunkBody: true),
        GitPatchLine(tone: .removed, oldLine: 11, newLine: nil, inHunkBody: true),
        GitPatchLine(tone: .removed, oldLine: 12, newLine: nil, inHunkBody: true),
        GitPatchLine(tone: .added, oldLine: nil, newLine: 21, inHunkBody: true),
        GitPatchLine(tone: .added, oldLine: nil, newLine: 22, inHunkBody: true),
        GitPatchLine(tone: .plain, oldLine: nil, newLine: nil, inHunkBody: true),
        GitPatchLine(tone: .plain, oldLine: 13, newLine: 23, inHunkBody: true),
        GitPatchLine(tone: .plain),
    ])
    let width = GitPatchColors.lineNumberWidth(for: parsed)
    #expect(width == 2)
    #expect(GitPatchColors.gutterText(for: parsed[3], width: width) == nil)
    #expect(GitPatchColors.gutterText(for: parsed[4], width: width) == "10 20")
    #expect(GitPatchColors.gutterText(for: parsed[5], width: width) == "11   ")
    #expect(GitPatchColors.gutterText(for: parsed[7], width: width) == "   21")
    #expect(GitPatchColors.gutterText(for: parsed[9], width: width) == "     ")
    #expect(GitPatchColors.gutterText(for: parsed[11], width: width) == nil)
}

@Test func patchLineNumbersHandleWideNumbersCombinedDiffsAndDiffHunks() {
    let hunk = LineDiff.hunks(old: (1...105).map(String.init).joined(separator: "\n") + "\n",
                              new: (1...105).map { $0 == 100 ? "hundred\nextra" : "\($0)" }.joined(separator: "\n") + "\n")[0]
    let parsed = GitPatchColors.parseLines(hunk.text.split(separator: "\n", omittingEmptySubsequences: false), insideFile: true)
    #expect(GitPatchColors.lineNumberWidth(for: parsed) == 3)
    let body = parsed.dropFirst()
    #expect(body.map(\.oldLine) == hunk.lines.map(\.oldLine))
    #expect(body.map(\.newLine) == hunk.lines.map(\.newLine))
    #expect(GitPatchColors.gutterText(for: parsed[1], width: 3) == " 97  97")
    #expect(GitPatchColors.gutterText(for: parsed[4], width: 3) == "100    ")
    #expect(GitPatchColors.gutterText(for: parsed[5], width: 3) == "    100")
    #expect(GitPatchColors.gutterText(for: parsed[6], width: 3) == "    101")

    let combined = GitPatchColors.parseLines(["diff --cc a", "@@@ -1,2 -1,2 +1,3 @@@", "++both"], insideFile: false)
    #expect(GitPatchColors.lineNumberWidth(for: combined) == 0)
    #expect(combined[2] == GitPatchLine(tone: .added, oldLine: nil, newLine: nil, inHunkBody: false))
}

@Test func statusBadgesUseSingleLetterWithStagingAnnotation() {
    #expect(GitStatusColors.badge(for: ".M") == GitStatusBadge(letter: "M", tone: .modified, staging: .unstaged))
    #expect(GitStatusColors.badge(for: "M.") == GitStatusBadge(letter: "M", tone: .modified, staging: .staged))
    #expect(GitStatusColors.badge(for: "MM") == GitStatusBadge(letter: "M", tone: .modified, staging: .partial))
    #expect(GitStatusColors.badge(for: "AD") == GitStatusBadge(letter: "D", tone: .removed, staging: .partial))
    #expect(GitStatusColors.badge(for: ".?") == GitStatusBadge(letter: "?", tone: .added, staging: .unstaged))
    #expect(GitStatusColors.badge(for: "UU") == GitStatusBadge(letter: "U", tone: .removed, staging: .unstaged))
    #expect(GitStatusColors.badge(for: "AA") == GitStatusBadge(letter: "U", tone: .removed, staging: .unstaged))
    #expect(GitStatusColors.badge(for: "R.") == GitStatusBadge(letter: "R", tone: .renamed, staging: .staged))
    #expect(GitStatusColors.badge(for: ".M").accessibilityDescription == "modified")
    #expect(GitStatusColors.badge(for: "M.").accessibilityDescription == "staged modified")
    #expect(GitStatusColors.badge(for: "MM").accessibilityDescription == "partially staged modified")
}
