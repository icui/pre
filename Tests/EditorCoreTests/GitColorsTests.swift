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
    #expect(GitPatchColors.fragmentLength("@@ -1,2 +1,2 @@ func f()") == 15)
    #expect(GitPatchColors.fragmentLength("@@ broken") == 9)
}

@Test func statusColumnsColorByLetter() {
    func render(_ code: String) -> [String] {
        GitStatusColors.columns(code).map { "\($0.0)\($0.1)" }
    }
    #expect(render("M.") == ["Mmodified", " plain"])
    #expect(render(".M") == [" plain", "Mmodified"])
    #expect(render("AD") == ["Aadded", "Dremoved"])
    #expect(render(".?") == ["?added", "?added"])
    #expect(render("UU") == ["Uremoved", "Uremoved"])
    #expect(render("AA") == ["Aremoved", "Aremoved"])
    #expect(render("R.") == ["Rrenamed", " plain"])
}
