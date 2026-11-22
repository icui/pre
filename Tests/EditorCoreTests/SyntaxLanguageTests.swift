import Foundation
import Testing
import EditorCore

/// "kind text" for each token, scanned from the start of `text`.
private func tokens(_ id: String, _ text: String, in registry: SyntaxRegistry = .builtIn) -> [String] {
    let language = registry.named(id)!
    var values: [String] = []
    language.enumerate(text, in: registry) { kind, range in
        values.append("\(kind.rawValue) " + (text as NSString).substring(with: range))
    }
    return values
}

@Test func syntaxTokensRespectRangesAndLiteralBoundaries() {
    #expect(tokens("swift", #"😀 let swiftlet = "if \"//" + 42 // return"#)
        == ["keyword let", #"string "if \"//""#, "number 42", "comment // return"])
}

@Test func jsonTokens() {
    #expect(tokens("json", #"{"true": [false, null, 1.5e-2]}"#)
        == [#"string "true""#, "constant false", "constant null", "number 1.5e-2"])
}

@Test func syntaxKindFallbacksAndResolution() throws {
    let roots: Set<SyntaxKind> = [.comment, .string, .number, .keyword, .type, .attribute, .diffInserted, .diffDeleted]
    for kind in SyntaxKind.allCases {
        var seen: Set<SyntaxKind> = []
        var current: SyntaxKind? = kind
        while let k = current {
            #expect(seen.insert(k).inserted, "cycle in \(kind.rawValue)")
            current = k.fallback
        }
        #expect(roots.contains(kind.root), "\(kind.rawValue) root is \(kind.root.rawValue)")
        let encoded = try JSONEncoder().encode(kind)
        let decoded = try JSONDecoder().decode(SyntaxKind.self, from: encoded)
        #expect(decoded == kind)
    }

    #expect(SyntaxKind.markupTag.fallback == .keyword)
    #expect(SyntaxKind.constant.fallback == .keyword)
    #expect(SyntaxKind.builtin.fallback == .type)
    #expect(SyntaxKind.key.fallback == .type)
    #expect(SyntaxKind.markupLink.fallback == .type)
    #expect(SyntaxKind.variable.fallback == .attribute)
    #expect(SyntaxKind.symbol.fallback == .attribute)
    #expect(SyntaxKind.macro.fallback == .attribute)
    #expect(SyntaxKind.markupCode.fallback == .string)
    #expect(SyntaxKind.diffHeader.fallback == .keyword)
    #expect(SyntaxKind.diffRange.fallback == .attribute)

    let theme: [SyntaxKind: String] = [.keyword: "purple", .markupHeading: "indigo"]
    #expect(SyntaxKind.markupHeading.resolve(in: theme) == "indigo")
    #expect(SyntaxKind.markupTag.resolve(in: theme) == "purple")
    #expect(SyntaxKind.constant.resolve(in: theme) == "purple")
    #expect(SyntaxKind.string.resolve(in: theme) == nil)
}

@Test func languageDetection() {
    let registry = SyntaxRegistry.builtIn
    let cases: [(String, String?, String?)] = [
        ("main.swift", nil, "swift"), ("App.TSX", nil, "typescript"), ("x.h", nil, "objective-cpp"),
        ("Makefile", nil, "makefile"), ("Dockerfile.dev", nil, "dockerfile"), (".zshrc", nil, "shell"),
        (".env.local", nil, "dotenv"), ("CMakeLists.txt", nil, "cmake"), ("Gemfile", nil, "ruby"),
        ("deploy", "#!/usr/bin/env -S python3.12 -u", "python"), ("run", "#!/bin/bash", "shell"),
        ("tool", "#!/usr/bin/env node", "javascript"), ("notes.txt", nil, nil), ("README", "hello", nil),
    ]
    for (name, firstLine, id) in cases {
        #expect(registry.forFile(named: name, firstLine: firstLine)?.id == id, "\(name)")
    }
    #expect(registry.named("js")?.id == "javascript")
    #expect(registry.named("c++")?.id == "cpp")
    #expect(registry.named("Objective-C")?.id == "objective-c")
}

@Test func everyLanguageScansArbitraryTextWithinBounds() {
    let sample = """
        #!/bin/sh\n/* a */ // b # c -- d ; e % f\n"str\\"ing" 'c' `t` @attr #if $var :sym 0x1F 1_000.5e-3 10px
        <div class="a" @click='b'>&amp; <!-- c --> <script>let x = "</script>"</script>\n# Head\n```swift\nlet a = 1
        ```\n+ added\n- removed\n@@ -1 +1 @@\n[s] key = "v" r#"raw"# '\\u{10}' 'a println!(x) é\u{2028}x\r\ny\rz
        """
    let text = sample as NSString
    let all = SyntaxRegistry.builtIn.languages
    for language in all {
        var last = 0
        language.enumerate(sample) { _, range in
            #expect(range.location >= last && range.length > 0 && NSMaxRange(range) <= text.length, "\(language.id)")
            last = NSMaxRange(range)
        }
    }
    #expect(Set(all.map(\.id)).count == all.count)
    #expect(SyntaxRegistry.builtIn.problems.isEmpty)
}

@Test func everyBuiltInSurvivesJSONRoundTrip() throws {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    let decoder = JSONDecoder()
    let sample = """
        // comment
        /* block */
        # hash
        let x = "str" + 42 true nil int len @attr $var :sym
        name: value
        <a href="x">y</a>
        + add
        """
    var decodedDefinitions: [LanguageDefinition] = []
    for language in SyntaxRegistry.builtIn.languages {
        let data = try encoder.encode(language.definition)
        let decoded = try decoder.decode(LanguageDefinition.self, from: data)
        #expect(decoded == language.definition, "\(language.id)")
        let folded = language.definition.options?.caseInsensitive ?? false
        var seenWords: [String: String] = [:]
        for (kind, list) in language.definition.words ?? [:] {
            for w in list {
                let key = folded ? w.lowercased() : w
                if let existing = seenWords[key] {
                    #expect(existing == kind, "\(language.id): word \"\(w)\" in both \(existing) and \(kind)")
                } else {
                    seenWords[key] = kind
                }
            }
        }
        decodedDefinitions.append(decoded)
    }
    let reloaded = SyntaxRegistry(adding: decodedDefinitions)
    #expect(reloaded.problems.isEmpty)
    for language in SyntaxRegistry.builtIn.languages {
        #expect(tokens(language.id, sample, in: .builtIn) == tokens(language.id, sample, in: reloaded), "\(language.id)")
    }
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
        == ["keyword fn", "builtin str", "builtin char", "string 'x'", "macro println!", #"string "{}""#, #"string '\u{1F600}'"#])
    #expect(tokens("shell", "echo a#b $HOME # note") == ["keyword echo", "variable $HOME", "comment # note"])
    #expect(tokens("sql", "SELECT name FROM t JOIN u ON t.id = u.id WHERE id = 'it''s'")
        == ["keyword SELECT", "keyword FROM", "keyword JOIN", "keyword ON", "keyword WHERE", "string 'it'", "string 's'"])
    #expect(tokens("yaml", "- name: \"x\" # c\n  on: yes\n  ref: &anchor")
        == ["key name", #"string "x""#, "comment # c", "key on", "constant yes", "key ref", "variable &anchor"])
    #expect(tokens("toml", "[deps]\nserde = \"1\"") == ["section [deps]", "key serde", #"string "1""#])
    #expect(tokens("swift", "@MainActor #if DEBUG\nlet s: String = nil")
        == ["attribute @MainActor", "attribute #if", "keyword let", "type String", "constant nil"])
    #expect(tokens("ruby", "def ok? = @x || :sym") == ["keyword def", "variable @x", "symbol :sym"])
    #expect(tokens("python", "MAX = Path(len, None)") == ["type Path", "builtin len", "constant None"])
    #expect(tokens("haskell", "f x' = 'a'") == ["string 'a'"])
    #expect(tokens("lua", "--[[ a\n]] local") == ["comment --[[ a", "comment ]]", "keyword local"])
}

@Test func markupTagsAttributesAndScripts() {
    #expect(tokens("html", "<a href=\"x\">&amp;</a><!-- c\n-->")
        == ["markup.tag <a", "markup.attribute href", #"string "x""#, "markup.tag >", "markup.entity &amp;",
            "markup.tag </a", "markup.tag >", "comment <!--", "comment  c", "comment -->"])
    #expect(tokens("html", "<script>\nconst s = '</p>'\n</script>")
        == ["markup.tag <script", "markup.tag >", "keyword const", "string '</p>'", "markup.tag </script", "markup.tag >"])
    #expect(tokens("xml", "<?xml version='1.0'?>")
        == ["markup.tag <?xml", "markup.attribute version", "string '1.0'", "markup.tag ?>"])
}

@Test func markdownBlocksAndFences() {
    #expect(tokens("markdown", "# Title\n- item `code` [l](u)\n```swift\nlet x = 1\n```\n> quote")
        == ["markup.heading # Title", "markup.marker -", "markup.code `code`", "markup.link (u)",
            "markup.marker ```swift", "keyword let", "number 1", "markup.marker ```", "markup.marker >"])
    #expect(tokens("markdown", "~~~\n# not heading\n~~~")
        == ["markup.marker ~~~", "markup.code # not heading", "markup.marker ~~~"])
}

@Test func diffLines() {
    #expect(tokens("diff", "--- a\n+++ b\n@@ -1 +1 @@\n-old\n+new\n same")
        == ["diff.header --- a", "diff.header +++ b", "diff.range @@ -1 +1 @@", "diff.deleted -old", "diff.inserted +new"])
}

@Test func customJSONLanguageExtendsAndRegistryEmbedding() throws {
    let json = #"""
        { "id": "mylang", "name": "My Lang", "extends": "c",
          "extensions": [".myl"], "fileNames": [], "interpreters": [],
          "lineComments": ["//"], "blockComments": [{"open": "/*", "close": "*/", "nests": true}],
          "strings": [{"open": "\"", "escape": "\\", "multiline": false}],
          "words": {"keyword": ["if", "fn"], "type": ["int"], "constant": ["true"], "macro": ["MY_MACRO"]},
          "prefixes": {"@": "attribute", "$": "variable"},
          "options": {"capitalizedTypes": true, "keys": false} }
        """#
    let definition = try JSONDecoder().decode(LanguageDefinition.self, from: Data(json.utf8))
    let registry = SyntaxRegistry(adding: [definition])
    #expect(registry.problems.isEmpty)
    #expect(registry.forFile(named: "demo.myl")?.id == "mylang")
    #expect(registry.forFile(named: "demo.c")?.id == "c") // extending C doesn't claim .c
    #expect(tokens("mylang", "#include\nfn f(int x) { @tag $v Foo true MY_MACRO(x)\n/* a /* b */ */ MY_MACRO", in: registry)
        == ["attribute #include", "keyword fn", "type int", "attribute @tag", "variable $v", "type Foo",
            "constant true", "macro MY_MACRO", "comment /* a /* b */ */", "macro MY_MACRO"])

    // Markdown fences resolve custom languages through the registry.
    #expect(tokens("markdown", "```mylang\nfn $x int\n```", in: registry)
        == ["markup.marker ```mylang", "keyword fn", "variable $x", "type int", "markup.marker ```"])
}

@Test func userLanguageOverridesBuiltInAndFeedsEmbeddedScanners() {
    let cMacros = LanguageDefinition(id: "c", extensions: ["cx"], words: ["macro": ["CHECK"]])
    let jsExtra = LanguageDefinition(id: "javascript", words: ["keyword": ["match"]])
    let stealSwift = LanguageDefinition(id: "MySwift", name: "My Swift", extensions: ["swift"], words: ["keyword": ["custom"]])
    let customParent = LanguageDefinition(id: "base-dsl", name: "Base DSL", lineComments: ["//"],
                                          strings: [LanguageDefinition.Quote(open: "«", close: "»", escape: "")],
                                          words: ["keyword": ["rule"]])
    let customChild = LanguageDefinition(id: "sub-dsl", name: "Sub DSL", extends: "base-dsl",
                                         extensions: ["sdsl"], words: ["constant": ["YES_DSL"]])
    // Pass child before parent to verify dependency ordering.
    let registry = SyntaxRegistry(adding: [cMacros, jsExtra, stealSwift, customChild, customParent])
    #expect(registry.problems.isEmpty)

    // Reusing "c" keeps .c and adds .cx, plus C keywords and the new macro word.
    #expect(registry.forFile(named: "a.c")?.id == "c")
    #expect(registry.forFile(named: "a.cx")?.id == "c")
    #expect(tokens("c", "return CHECK", in: registry) == ["keyword return", "macro CHECK"])

    // HTML <script> picks up the customized JavaScript from the same registry.
    #expect(tokens("html", "<script>match</script>", in: registry)
        == ["markup.tag <script", "markup.tag >", "keyword match", "markup.tag </script", "markup.tag >"])

    // User language wins extension matching and mixed-case id resolves via named(_:).
    #expect(registry.forFile(named: "App.swift")?.id == "MySwift")
    #expect(registry.named("myswift")?.id == "MySwift")

    // Chained extends + non-ASCII string delimiters work cleanly.
    #expect(registry.forFile(named: "a.sdsl")?.id == "sub-dsl")
    #expect(tokens("sub-dsl", "rule «hi» YES_DSL", in: registry)
        == ["keyword rule", "string «hi»", "constant YES_DSL"])
}

@Test func invalidLanguageDefinitionsReportProblemsWithoutCrashing() {
    let tooManyStrings = (0..<256).map { LanguageDefinition.Quote(open: "s\($0)") }
    let bad: [LanguageDefinition] = [
        LanguageDefinition(id: "", name: "Empty"),
        LanguageDefinition(id: "nameless"),
        LanguageDefinition(id: "missing-base", name: "Missing", extends: "no-such-lang"),
        LanguageDefinition(id: "cycle-a", name: "A", extends: "cycle-b"),
        LanguageDefinition(id: "cycle-b", name: "B", extends: "cycle-a"),
        LanguageDefinition(id: "bad-kind", name: "Bad Kind", words: ["bogus.kind": ["x"]]),
        LanguageDefinition(id: "empty-comment", name: "Empty Comment", lineComments: [""]),
        LanguageDefinition(id: "empty-block", name: "Empty Block",
                           blockComments: [LanguageDefinition.Block(open: "/*", close: "")]),
        LanguageDefinition(id: "bad-escape", name: "Bad Escape",
                           strings: [LanguageDefinition.Quote(open: "\"", escape: "\\\\")]),
        LanguageDefinition(id: "bad-prefix", name: "Bad Prefix", prefixes: ["@@": "attribute"]),
        LanguageDefinition(id: "too-many", name: "Too Many", strings: tooManyStrings),
        LanguageDefinition(id: "markdown-rules", name: "MD", extends: "markdown", lineComments: ["//"]),
    ]
    let mdExtensionOnly = LanguageDefinition(id: "markdown", extensions: ["notes"])
    let registry = SyntaxRegistry(adding: bad + [mdExtensionOnly])

    #expect(registry.problems.count == bad.count)
    #expect(registry.problems.allSatisfy { !$0.message.isEmpty })
    #expect(registry.forFile(named: "doc.notes")?.id == "markdown")
    // Built-ins remain intact despite the bad user definitions.
    #expect(registry.forFile(named: "main.swift")?.id == "swift")
}

@Test func highlighterKeepsStateAcrossCheckpointsAndEdits() {
    let body = String(repeating: "let value = 1 // filler line\n", count: 4_000)
    let text = NSMutableString(string: "/*\n" + body + "*/\nlet end = 2\n")
    let highlighter = SyntaxHighlighter(language: SyntaxRegistry.builtIn.named("swift")!)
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
    let (range, tokens) = SyntaxHighlighter(language: SyntaxRegistry.builtIn.named("json")!).highlight(text, range: request)
    #expect(range.length < 5_000 && NSLocationInRange(request.location, range))
    #expect(!tokens.isEmpty && tokens.allSatisfy { NSLocationInRange($0.range.location, range) })
}

@Test func scanningALargeFileIsFast() {
    let text = String(repeating: "    let s = \"str\" // comment with words\n    /* block */ func f() -> Int { 0x1F }\n", count: 25_000) as NSString
    let highlighter = SyntaxHighlighter(language: SyntaxRegistry.builtIn.named("swift")!)
    let clock = ContinuousClock()
    let elapsed = clock.measure {
        _ = highlighter.highlight(text, range: NSRange(location: text.length - 10, length: 0))
    }
    print("Scanned \(text.length) UTF-16 units to the end in \(elapsed)")
    #expect(elapsed < .seconds(2))
}
