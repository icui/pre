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
