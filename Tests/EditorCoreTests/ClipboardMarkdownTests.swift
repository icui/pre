import EditorCore
import Testing

@Suite struct ClipboardMarkdownTests {
    @Test func browserArticle() {
        let html = """
        <meta charset='utf-8'><h2 style="color: rgb(0,0,0); font-size: 24px;">Getting <em>started</em></h2>
        <p style="margin: 0">Read the <a href="https://example.com/docs (v2)">full   docs</a> or run
        <code>swift build</code>. It is <strong>fast</strong>, <b><i>really</i></b>.</p>
        <ul><li>First</li><li>Second<ul><li>Nested <a href="#top">anchor</a></li></ul></li></ul>
        <ol start="3"><li><p>Three</p></li><li><p>Four</p></li></ol>
        <blockquote><p>Quoted<br>line two</p></blockquote>
        <pre><code class="language-swift">let x = 1
        print(x)
        </code></pre>
        <hr><p><img src="https://example.com/a.png" alt="Logo"><img src="data:image/png;base64,AAAA"></p>
        <script>alert(1)</script>
        """
        #expect(ClipboardMarkdown.markdown(fromHTML: html) == """
        ## Getting *started*

        Read the [full docs](https://example.com/docs%20%28v2%29) or run `swift build`. It is **fast**, ***really***.

        - First
        - Second
          - Nested anchor

        3. Three
        4. Four

        > Quoted\\
        > line two

        ```swift
        let x = 1
        print(x)
        ```

        ---

        ![Logo](https://example.com/a.png)
        """)
    }

    @Test func googleDocsWrapperAndSpanStyles() {
        let html = """
        <meta charset="utf-8"><b style="font-weight:normal;" id="docs-internal-guid-1"><p dir="ltr"><span style="font-weight:400;white-space:pre;white-space:pre-wrap;">Plain then </span><span style="font-weight:700;">bold</span><span style="font-weight:400;font-style:italic;"> and italic</span></p><ul><li><p><span style="font-weight:400;">Item</span></p></li></ul></b>
        """
        #expect(ClipboardMarkdown.markdown(fromHTML: html) == """
        Plain then **bold** *and italic*

        - Item
        """)
    }

    @Test func plainOrCodeEditorHTMLFallsBackToPlainText() {
        #expect(ClipboardMarkdown.markdown(fromHTML: "<span style=\"color:red\">just text</span>") == nil)
        let vscode = """
        <meta charset="utf-8"><div style="color: #d4d4d4;background-color: #1e1e1e;font-family: Menlo;white-space: pre;"><div><span style="color: #569cd6;">**let**</span><span> x = </span><a href="https://x.dev">1</a></div></div>
        """
        #expect(ClipboardMarkdown.markdown(fromHTML: vscode) == nil)
    }

    @Test func escapesTextThatWouldBecomeMarkdown() {
        let html = "<p># not a heading</p><p>1. not a list, a *star* and [brackets] and snake_case and _under_</p><p><b>keep</b></p>"
        #expect(ClipboardMarkdown.markdown(fromHTML: html) == """
        \\# not a heading

        1\\. not a list, a \\*star\\* and \\[brackets\\] and snake_case and \\_under\\_

        **keep**
        """)
    }

    @Test func simpleTable() {
        let html = "<table><thead><tr><th>Name</th><th>Size</th></tr></thead><tbody><tr><td>a|b</td><td><b>2</b></td></tr></tbody></table>"
        #expect(ClipboardMarkdown.markdown(fromHTML: html) == """
        | Name | Size |
        | --- | --- |
        | a\\|b | **2** |
        """)
    }

    @Test func richTextParagraphs() {
        let paragraphs: [ClipboardMarkdown.Paragraph] = [
            .init(runs: [.init("Hello "), .init("big", bold: true), .init(" "), .init("world", italic: true, link: "https://w.org")]),
            .init(runs: [.init("one")], listDepth: 1),
            .init(runs: [.init("nested")], listDepth: 2),
            .init(runs: [.init("two")], listDepth: 1),
            .init(runs: [.init("let a = 1", monospaced: true)]),
            .init(runs: [.init("let b = 2", monospaced: true)]),
            .init(runs: [.init("Use "), .init("git", monospaced: true), .init(" now")]),
        ]
        #expect(ClipboardMarkdown.markdown(fromParagraphs: paragraphs) == """
        Hello **big** [*world*](https://w.org)

        - one
          - nested
        - two

        ```
        let a = 1
        let b = 2
        ```

        Use `git` now
        """)
    }

    @Test func bulletsThenNumbersStaySeparateLists() {
        let paragraphs: [ClipboardMarkdown.Paragraph] = [
            .init(runs: [.init("dot")], listDepth: 1),
            .init(runs: [.init("first")], listDepth: 1, ordered: true),
            .init(runs: [.init("second")], listDepth: 1, ordered: true),
        ]
        #expect(ClipboardMarkdown.markdown(fromParagraphs: paragraphs) == """
        - dot

        1. first
        2. second
        """)
    }

    @Test func nonASCIITextSurvives() {
        let paragraph = "<p><b>Hi</b>\u{A0}there\u{A0}— “café” 日本 👍</p><pre>naïve</pre>"
        let expected = "**Hi** there — “café” 日本 👍\n\n```\nnaïve\n```"
        #expect(ClipboardMarkdown.markdown(fromHTML: paragraph) == expected)
        #expect(ClipboardMarkdown.markdown(fromHTML: "<meta charset='utf-8'>" + paragraph) == expected)
        #expect(ClipboardMarkdown.markdown(fromHTML: "<html><head><meta http-equiv='Content-Type' content='text/html; charset=windows-1252'></head><body>\(paragraph)</body></html>") == expected)
        #expect(ClipboardMarkdown.markdown(fromHTML: "<html><head><meta charset=\"utf-8\"></head><body>\(paragraph)</body></html>") == expected)
    }

    @Test func urlOverSelectionBecomesLink() {
        #expect(ClipboardMarkdown.link(over: "the docs", pasting: "https://e.com/a_(b)\n") == "[the docs](https://e.com/a_%28b%29)")
        #expect(ClipboardMarkdown.link(over: "", pasting: "https://e.com") == nil)
        #expect(ClipboardMarkdown.link(over: "https://old.com", pasting: "https://e.com") == nil)
        #expect(ClipboardMarkdown.link(over: "two\nlines", pasting: "https://e.com") == nil)
        #expect(ClipboardMarkdown.link(over: "docs", pasting: "see https://e.com") == nil)
        #expect(ClipboardMarkdown.link(over: "docs", pasting: "note: text") == nil)
    }

    @Test func displayMathKeepsItsLaTeX() {
        #expect(ClipboardMarkdown.markdown(fromParagraphs: [
            .init(runs: [.init("Bold", bold: true), .init(" a*b")]),
            .init(runs: [.init(#"$$\frac{a_{1}}{[b]}$$ and *"#)]),
        ]) == #"""
        **Bold** a\*b

        $$\frac{a_{1}}{[b]}$$ and \*
        """#)
    }

    @Test func plainOrAllCodeRichTextFallsBack() {
        #expect(ClipboardMarkdown.markdown(fromParagraphs: [.init(runs: [.init("plain")])]) == nil)
        #expect(ClipboardMarkdown.markdown(fromParagraphs: [
            .init(runs: [.init("func a() {", monospaced: true)]),
            .init(runs: [.init("}", monospaced: true)]),
        ]) == nil)
    }
}
