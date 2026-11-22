import Foundation
import Testing
import EditorCore

/// "kind text" for each token, scanned from the start of `text`.
private func tokens(_ id: String, _ text: String) -> [String] {
    let language = SyntaxLanguage.named(id)!
    var values: [String] = []
    language.enumerate(text) { kind, range in values.append("\(kind) " + (text as NSString).substring(with: range)) }
    return values
}

@Test func syntaxTokensRespectRangesAndLiteralBoundaries() {
    #expect(tokens("swift", #"😀 let swiftlet = "if \"//" + 42 // return"#)
        == ["keyword let", #"string "if \"//""#, "number 42", "comment // return"])
}

@Test func jsonTokens() {
    #expect(tokens("json", #"{"true": [false, null, 1.5e-2]}"#)
        == [#"string "true""#, "keyword false", "keyword null", "number 1.5e-2"])
}

@Test func languageDetection() {
    let cases: [(String, String?, String?)] = [
        ("main.swift", nil, "swift"), ("App.TSX", nil, "typescript"), ("x.h", nil, "objective-cpp"),
        ("Makefile", nil, "makefile"), ("Dockerfile.dev", nil, "dockerfile"), (".zshrc", nil, "shell"),
        (".env.local", nil, "dotenv"), ("CMakeLists.txt", nil, "cmake"), ("Gemfile", nil, "ruby"),
        ("deploy", "#!/usr/bin/env -S python3.12 -u", "python"), ("run", "#!/bin/bash", "shell"),
        ("tool", "#!/usr/bin/env node", "javascript"), ("notes.txt", nil, nil), ("README", "hello", nil),
    ]
    for (name, firstLine, id) in cases {
        #expect(SyntaxLanguage.forFile(named: name, firstLine: firstLine)?.id == id, "\(name)")
    }
    #expect(SyntaxLanguage.named("js")?.id == "javascript")
    #expect(SyntaxLanguage.named("c++")?.id == "cpp")
    #expect(SyntaxLanguage.named("Objective-C")?.id == "objective-c")
}

@Test func everyLanguageScansArbitraryTextWithinBounds() {
    let sample = """
        #!/bin/sh\n/* a */ // b # c -- d ; e % f\n"str\\"ing" 'c' `t` @attr #if $var :sym 0x1F 1_000.5e-3 10px
        <div class="a" @click='b'>&amp; <!-- c --> <script>let x = "</script>"</script>\n# Head\n```swift\nlet a = 1
        ```\n+ added\n- removed\n@@ -1 +1 @@\n[s] key = "v" r#"raw"# '\\u{10}' 'a println!(x) é\u{2028}x\r\ny\rz
        """
    let text = sample as NSString
    for language in SyntaxLanguage.all {
        var last = 0
        language.enumerate(sample) { _, range in
            #expect(range.location >= last && range.length > 0 && NSMaxRange(range) <= text.length, "\(language.id)")
            last = NSMaxRange(range)
        }
    }
    #expect(Set(SyntaxLanguage.all.map(\.id)).count == SyntaxLanguage.all.count)
}

@Test func blockCommentsAndStringsSpanLines() {
    #expect(tokens("swift", "/* a\n/* nested */ still\n*/ let") == ["comment /* a", "comment /* nested */ still", "comment */", "keyword let"])
    #expect(tokens("c", "/* a /* b */ int") == ["comment /* a /* b */", "keyword int"])
    #expect(tokens("python", "x = \"\"\"doc\nif\n\"\"\" if") == [#"string """doc"#, "string if", #"string """"#, "keyword if"])
    #expect(tokens("javascript", "`a\n${b}` const") == ["string `a", "string ${b}`", "keyword const"])
    #expect(tokens("go", "\"open\nfunc") == [#"string "open"#, "keyword func"]) // ordinary strings end at the line
}

@Test func languageFamilyDetails() {
    #expect(tokens("rust", "fn f<'a>(x: &'a str) -> char { 'x'; println!(\"{}\", '\\u{1F600}') }")
        == ["keyword fn", "type str", "type char", "string 'x'", "attribute println!", #"string "{}""#, #"string '\u{1F600}'"#])
    #expect(tokens("shell", "echo a#b $HOME # note") == ["keyword echo", "attribute $HOME", "comment # note"])
    #expect(tokens("sql", "SELECT name FROM t WHERE id = 'it''s'")
        == ["keyword SELECT", "keyword FROM", "keyword WHERE", "string 'it'", "string 's'"])
    #expect(tokens("yaml", "- name: \"x\" # c\n  on: yes") == ["type name", #"string "x""#, "comment # c", "type on", "keyword yes"])
    #expect(tokens("toml", "[deps]\nserde = \"1\"") == ["attribute [deps]", "type serde", #"string "1""#])
    #expect(tokens("swift", "@MainActor #if DEBUG\nlet s: String") == ["attribute @MainActor", "attribute #if", "keyword let", "type String"])
    #expect(tokens("ruby", "def ok? = @x || :sym") == ["keyword def", "attribute @x", "attribute :sym"])
    #expect(tokens("python", "MAX = Path(len)") == ["type Path", "type len"])
    #expect(tokens("haskell", "f x' = 'a'") == ["string 'a'"])
    #expect(tokens("lua", "--[[ a\n]] local") == ["comment --[[ a", "comment ]]", "keyword local"])
}

@Test func markupTagsAttributesAndScripts() {
    #expect(tokens("html", "<a href=\"x\">&amp;</a><!-- c\n-->")
        == ["keyword <a", "attribute href", #"string "x""#, "keyword >", "attribute &amp;", "keyword </a", "keyword >",
            "comment <!--", "comment  c", "comment -->"])
    #expect(tokens("html", "<script>\nconst s = '</p>'\n</script>")
        == ["keyword <script", "keyword >", "keyword const", "string '</p>'", "keyword </script", "keyword >"])
    #expect(tokens("xml", "<?xml version='1.0'?>") == ["keyword <?xml", "attribute version", "string '1.0'", "keyword ?>"])
}

@Test func markdownBlocksAndFences() {
    #expect(tokens("markdown", "# Title\n- item `code` [l](u)\n```swift\nlet x = 1\n```\n> quote")
        == ["keyword # Title", "attribute -", "string `code`", "type (u)", "attribute ```swift", "keyword let", "number 1",
            "attribute ```", "attribute >"])
    #expect(tokens("markdown", "~~~\n# not heading\n~~~") == ["attribute ~~~", "string # not heading", "attribute ~~~"])
}

@Test func diffLines() {
    #expect(tokens("diff", "--- a\n+++ b\n@@ -1 +1 @@\n-old\n+new\n same")
        == ["keyword --- a", "keyword +++ b", "attribute @@ -1 +1 @@", "deleted -old", "inserted +new"])
}

@Test func highlighterKeepsStateAcrossCheckpointsAndEdits() {
    let body = String(repeating: "let value = 1 // filler line\n", count: 4_000)
    let text = NSMutableString(string: "/*\n" + body + "*/\nlet end = 2\n")
    let highlighter = SyntaxHighlighter(language: SyntaxLanguage.named("swift")!)
    let lastLine = text.range(of: "let end")
    #expect(highlighter.highlight(text, range: lastLine).tokens.map(\.kind) == [.keyword, .number])
    #expect(highlighter.checkpointCount > 1)
    let middle = text.range(of: "filler", options: [], range: NSRange(location: text.length / 2, length: text.length / 2))
    #expect(highlighter.highlight(text, range: middle).tokens.map(\.kind) == [.comment])

    // Removing the opening "/*" uncolors the body and makes the closing "*/" plain text.
    text.replaceCharacters(in: NSRange(location: 0, length: 2), with: "")
    highlighter.edited(at: 0)
    #expect(highlighter.checkpointCount == 1)
    let shifted = text.range(of: "filler", options: [], range: NSRange(location: text.length / 2, length: text.length / 2))
    #expect(highlighter.highlight(text, range: shifted).tokens.map(\.kind) == [.keyword, .number, .comment])
}

@Test func longLinesAreColoredNearTheRequest() {
    let line = String(repeating: "[1, \"a\"], ", count: 20_000)
    let text = line as NSString
    let request = NSRange(location: 100_000, length: 10)
    let (range, tokens) = SyntaxHighlighter(language: SyntaxLanguage.named("json")!).highlight(text, range: request)
    #expect(range.length < 5_000 && NSLocationInRange(request.location, range))
    #expect(!tokens.isEmpty && tokens.allSatisfy { NSLocationInRange($0.range.location, range) })
}

@Test func scanningALargeFileIsFast() {
    let text = String(repeating: "    let s = \"str\" // comment with words\n    /* block */ func f() -> Int { 0x1F }\n", count: 25_000) as NSString
    let highlighter = SyntaxHighlighter(language: SyntaxLanguage.named("swift")!)
    let clock = ContinuousClock()
    let elapsed = clock.measure {
        _ = highlighter.highlight(text, range: NSRange(location: text.length - 10, length: 0))
    }
    print("Scanned \(text.length) UTF-16 units to the end in \(elapsed)")
    #expect(elapsed < .seconds(2))
}
