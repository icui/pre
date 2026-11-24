import EditorCore
import Foundation
import Testing

@Suite struct EditorEditingTests {
    // MARK: - LineIndex & Go to Line

    @Test func lineIndexColumnAndOffsetLookup() {
        let text = "abc\ndefg\r\nhi\rj" as NSString
        let index = LineIndex(text)
        #expect(index.lineCount == 4)
        #expect(index.lineAndColumn(at: 0) == (1, 1))
        #expect(index.lineAndColumn(at: 2) == (1, 3))
        #expect(index.lineAndColumn(at: 4) == (2, 1))
        #expect(index.lineAndColumn(at: 7) == (2, 4))
        #expect(index.lineAndColumn(at: 10) == (3, 1))
        #expect(index.lineAndColumn(at: 13) == (4, 1))

        #expect(index.contentRange(forLine: 1, in: text) == NSRange(location: 0, length: 3))
        #expect(index.contentRange(forLine: 2, in: text) == NSRange(location: 4, length: 4))
        #expect(index.contentRange(forLine: 3, in: text) == NSRange(location: 10, length: 2))
        #expect(index.contentRange(forLine: 4, in: text) == NSRange(location: 13, length: 1))

        #expect(index.offset(line: 2, column: nil, in: text) == 4)
        #expect(index.offset(line: 2, column: 3, in: text) == 6)
        #expect(index.offset(line: 2, column: 99, in: text) == 8) // clamped to content end
        #expect(index.offset(line: 999, column: 1, in: text) == 13) // clamped to last line
        #expect(index.offset(line: 0, column: 1, in: text) == 0)
    }

    @Test func goToLineParsing() {
        #expect(GoToLineTarget.parse(":42") == GoToLineTarget(line: 42, column: nil))
        #expect(GoToLineTarget.parse("42") == GoToLineTarget(line: 42, column: nil))
        #expect(GoToLineTarget.parse(":42:10") == GoToLineTarget(line: 42, column: 10))
        #expect(GoToLineTarget.parse(": 42 , 10 ") == GoToLineTarget(line: 42, column: 10))
        #expect(GoToLineTarget.parse(":42:") == GoToLineTarget(line: 42, column: nil))
        #expect(GoToLineTarget.parse(":") == nil)
        #expect(GoToLineTarget.parse(":0") == nil)
        #expect(GoToLineTarget.parse(":42:0") == nil)
        #expect(GoToLineTarget.parse(":abc") == nil)
        #expect(GoToLineTarget.parse(":1:2:3") == nil)
    }

    // MARK: - Language Comment Tokens

    @Test func languageCommentTokens() {
        let registry = SyntaxRegistry.builtIn
        #expect(registry.language(id: "swift")?.commentTokens?.line == "//")
        #expect(registry.language(id: "python")?.commentTokens?.line == "#")
        #expect(registry.language(id: "sql")?.commentTokens?.line == "--")
        #expect(registry.language(id: "clojure")?.commentTokens?.line == ";")
        #expect(registry.language(id: "latex")?.commentTokens?.line == "%")

        let css = registry.language(id: "css")?.commentTokens
        #expect(css?.line == nil)
        #expect(css?.block == CommentTokens.Block(open: "/*", close: "*/"))

        let html = registry.language(id: "html")?.commentTokens
        #expect(html?.line == nil)
        #expect(html?.block == CommentTokens.Block(open: "<!--", close: "-->"))

        let markdown = registry.language(id: "markdown")?.commentTokens
        #expect(markdown?.block == CommentTokens.Block(open: "<!--", close: "-->"))

        #expect(registry.language(id: "diff")?.commentTokens == nil)
    }

    // MARK: - Toggle Comment (Line & Block)

    @Test func toggleLineCommentSingleAndMultiLine() throws {
        let swift = try #require(SyntaxRegistry.builtIn.language(id: "swift")?.commentTokens)
        let source = "func f() {\n    let a = 1\n\n        let b = 2\n}\n"
        // Select lines 2–4 (from "    let a" through "let b = 2")
        let selStart = (source as NSString).range(of: "    let a").location
        let selEnd = NSMaxRange((source as NSString).range(of: "let b = 2"))
        let sel = NSRange(location: selStart, length: selEnd - selStart)

        let commented = try #require(EditorEditing.toggleComment(in: source as NSString, selection: sel, tokens: swift))
        let afterComment = commented.applying(to: source)
        #expect(afterComment == "func f() {\n    // let a = 1\n\n    //     let b = 2\n}\n")

        // Toggling again restores original text exactly.
        let uncommented = try #require(EditorEditing.toggleComment(in: afterComment as NSString,
                                                                   selection: commented.selection, tokens: swift))
        #expect(uncommented.applying(to: afterComment) == source)
    }

    @Test func toggleLineCommentMixedLinesAndTrailingNewline() throws {
        let python = try #require(SyntaxRegistry.builtIn.language(id: "python")?.commentTokens)
        // Mixed: first line commented, second not -> should comment both, excluding line 3 when selection ends after newline.
        let source = "# a = 1\nb = 2\nc = 3\n"
        let sel = NSRange(location: 0, length: ("# a = 1\nb = 2\n" as NSString).length)
        let edit = try #require(EditorEditing.toggleComment(in: source as NSString, selection: sel, tokens: python))
        #expect(edit.applying(to: source) == "# # a = 1\n# b = 2\nc = 3\n")
    }

    @Test func toggleLineCommentSingleCaretRoundTrip() throws {
        let sql = try #require(SyntaxRegistry.builtIn.language(id: "sql")?.commentTokens)
        let source = "  SELECT 1;"
        let caret = NSRange(location: 5, length: 0)
        let first = try #require(EditorEditing.toggleComment(in: source as NSString, selection: caret, tokens: sql))
        let commented = first.applying(to: source)
        #expect(commented == "  -- SELECT 1;")
        #expect(first.selection == NSRange(location: 8, length: 0))

        let second = try #require(EditorEditing.toggleComment(in: commented as NSString, selection: first.selection, tokens: sql))
        #expect(second.applying(to: commented) == source)
        #expect(second.selection == caret)
    }

    @Test func toggleBlockCommentSelectionAndLine() throws {
        let css = try #require(SyntaxRegistry.builtIn.language(id: "css")?.commentTokens)
        let source = "body {\n  color: red;\n}\n"

        // Caret on line 2 wraps non-whitespace content, and second toggle unwraps it.
        let caret = NSRange(location: (source as NSString).range(of: "color").location + 2, length: 0)
        let wrapped = try #require(EditorEditing.toggleComment(in: source as NSString, selection: caret, tokens: css))
        let afterWrap = wrapped.applying(to: source)
        #expect(afterWrap == "body {\n  /* color: red; */\n}\n")

        let unwrapped = try #require(EditorEditing.toggleComment(in: afterWrap as NSString, selection: wrapped.selection, tokens: css))
        #expect(unwrapped.applying(to: afterWrap) == source)
        #expect(unwrapped.selection == caret)

        // Selection toggle in HTML.
        let html = try #require(SyntaxRegistry.builtIn.language(id: "html")?.commentTokens)
        let markup = "<div><span>hi</span></div>"
        let spanRange = (markup as NSString).range(of: "<span>hi</span>")
        let htmlWrap = try #require(EditorEditing.toggleComment(in: markup as NSString, selection: spanRange, tokens: html))
        let wrappedHTML = htmlWrap.applying(to: markup)
        #expect(wrappedHTML == "<div><!-- <span>hi</span> --></div>")

        let htmlUnwrap = try #require(EditorEditing.toggleComment(in: wrappedHTML as NSString, selection: htmlWrap.selection, tokens: html))
        #expect(htmlUnwrap.applying(to: wrappedHTML) == markup)
        #expect(htmlUnwrap.selection == spanRange)
    }

    // MARK: - Indentation Detection

    @Test func detectsTwoSpacesFourSpacesAndTabs() {
        let fallback = IndentationStyle(insertSpaces: true, tabSize: 4)

        let twoSpace = """
        function demo() {
          if (true) {
            if (false) {
              return 1;
            }
          }
        }
        """
        #expect(IndentationStyle.detect(in: twoSpace as NSString, fallback: fallback)
            == IndentationStyle(insertSpaces: true, tabSize: 2))

        let fourSpace = """
        struct S {
            /**
             * Doc comment line should not skew width.
             */
            func f() {
                let x = 1
            }
        }
        """
        #expect(IndentationStyle.detect(in: fourSpace as NSString, fallback: fallback)
            == IndentationStyle(insertSpaces: true, tabSize: 4))

        let tabs = "func f() {\n\tif true {\n\t\treturn\n\t}\n}\n"
        #expect(IndentationStyle.detect(in: tabs as NSString, fallback: IndentationStyle(insertSpaces: true, tabSize: 8))
            == IndentationStyle(insertSpaces: false, tabSize: 8))

        let flat = "line one\nline two\nline three\n"
        #expect(IndentationStyle.detect(in: flat as NSString, fallback: fallback) == nil)
        #expect(IndentationStyle.detect(in: "" as NSString, fallback: fallback) == nil)
    }

    // MARK: - Indent & Outdent

    @MainActor @Test func indentAndOutdentMultiLineSelectionWithAtomicUndo() throws {
        let style = IndentationStyle(insertSpaces: true, tabSize: 2)
        let original = "alpha\n\nbeta\ngamma\n"
        let sel = NSRange(location: 0, length: ("alpha\n\nbeta\n" as NSString).length)

        // Indent skips empty line in multi-line selection and excludes line 4 after trailing newline.
        let indented = EditorEditing.indent(in: original as NSString, selection: sel, style: style)
        let afterIndent = indented.applying(to: original)
        #expect(afterIndent == "  alpha\n\n  beta\ngamma\n")

        // Outdent restores the exact original text.
        let outdented = try #require(EditorEditing.outdent(in: afterIndent as NSString, selection: indented.selection, style: style))
        #expect(outdented.applying(to: afterIndent) == original)

        // Outdent on unindented text is a no-op (nil, no undo entry).
        #expect(EditorEditing.outdent(in: original as NSString, selection: sel, style: style) == nil)

        // Verify a single UndoManager group cleanly undoes the atomic multi-line edit.
        final class Box { var text: String; init(_ text: String) { self.text = text } }
        let box = Box(original)
        let undo = UndoManager()
        undo.groupsByEvent = false
        func apply(_ edit: TextEdit) {
            let previous = (box.text as NSString).substring(with: edit.range)
            let reverseRange = NSRange(location: edit.range.location, length: (edit.replacement as NSString).length)
            undo.beginUndoGrouping()
            box.text = edit.applying(to: box.text)
            undo.registerUndo(withTarget: box) { target in
                let mutable = NSMutableString(string: target.text)
                mutable.replaceCharacters(in: reverseRange, with: previous)
                target.text = mutable as String
            }
            undo.endUndoGrouping()
        }
        apply(indented)
        #expect(box.text == afterIndent)
        undo.undo()
        #expect(box.text == original)
    }

    @Test func outdentHandlesTabsAndPartialSpaces() throws {
        let style = IndentationStyle(insertSpaces: false, tabSize: 4)
        let text = "\tline1\n  line2\n      line3"
        let all = NSRange(location: 0, length: (text as NSString).length)
        let edit = try #require(EditorEditing.outdent(in: text as NSString, selection: all, style: style))
        #expect(edit.applying(to: text) == "line1\nline2\n  line3")
    }

    // MARK: - Auto-indent on Return

    @Test func autoIndentPreservesIncreasesAndSplitsBrackets() {
        let twoSpace = IndentationStyle(insertSpaces: true, tabSize: 2)

        // Plain indented line preserves indent.
        let plain = "  let x = 1"
        let plainEdit = EditorEditing.autoIndentNewline(in: plain as NSString,
                                                        selection: NSRange(location: plain.count, length: 0),
                                                        style: twoSpace)
        #expect(plainEdit.applying(to: plain) == "  let x = 1\n  ")
        #expect(plainEdit.selection == NSRange(location: plain.count + 3, length: 0))

        // Opening brace increases indent.
        let block = "  if ok {"
        let blockEdit = EditorEditing.autoIndentNewline(in: block as NSString,
                                                        selection: NSRange(location: block.count, length: 0),
                                                        style: twoSpace)
        #expect(blockEdit.applying(to: block) == "  if ok {\n    ")

        // Python colon increases indent.
        let py = "  def f():"
        let pyEdit = EditorEditing.autoIndentNewline(in: py as NSString,
                                                     selection: NSRange(location: py.count, length: 0),
                                                     style: IndentationStyle(insertSpaces: true, tabSize: 4))
        #expect(pyEdit.applying(to: py) == "  def f():\n      ")

        // Splitting `{|}` places caret on indented middle line and closing brace at base indent.
        let pair = "  func f() {}"
        let splitEdit = EditorEditing.autoIndentNewline(in: pair as NSString,
                                                        selection: NSRange(location: pair.count - 1, length: 0),
                                                        style: twoSpace)
        #expect(splitEdit.applying(to: pair) == "  func f() {\n    \n  }")
        #expect(splitEdit.selection == NSRange(location: pair.count - 1 + 5, length: 0))

        // Return at column 0 of an indented line does not duplicate leading indent.
        let col0 = "    hello"
        let col0Edit = EditorEditing.autoIndentNewline(in: col0 as NSString,
                                                       selection: NSRange(location: 0, length: 0),
                                                       style: twoSpace)
        #expect(col0Edit.applying(to: col0) == "\n    hello")
    }

    // MARK: - Matching Bracket Highlight

    @Test func bracketMatchingFindsNestedPairs() {
        let text = "f(a[0], {b(1)})" as NSString
        // Caret right after '(' at index 1 -> caret = 2 matches ')' at index 14.
        #expect(BracketMatcher.match(in: text, caret: 2) == BracketMatch(open: 1, close: 14))
        // Caret right before '(' at index 1 also matches.
        #expect(BracketMatcher.match(in: text, caret: 1) == BracketMatch(open: 1, close: 14))
        // Caret right after ')' at index 14 -> caret = 15 matches '(' at index 1.
        #expect(BracketMatcher.match(in: text, caret: 15) == BracketMatch(open: 1, close: 14))
        // Caret between ')' (12) and '}' (13) at index 13 checks caret - 1 first -> matches '(' at 10.
        #expect(BracketMatcher.match(in: text, caret: 13) == BracketMatch(open: 10, close: 12))
        // Caret between '}' (13) and ')' (14) at index 14 checks caret - 1 first -> matches '{' at 8.
        #expect(BracketMatcher.match(in: text, caret: 14) == BracketMatch(open: 8, close: 13))
        // Caret on '[' at index 3 matches ']' at index 5.
        #expect(BracketMatcher.match(in: text, caret: 4) == BracketMatch(open: 3, close: 5))
        // Unmatched bracket returns nil.
        #expect(BracketMatcher.match(in: "((abc)" as NSString, caret: 1) == nil)
        // Bounded maxScan stops before distant match.
        #expect(BracketMatcher.match(in: text, caret: 2, maxScan: 4) == nil)
    }

    // MARK: - Navigation History

    @Test func navigationHistoryCoalescesJumpsAndRenames() {
        let fileA = URL(filePath: "/tmp/A.swift")
        let fileB = URL(filePath: "/tmp/B.swift")
        let fileARenamed = URL(filePath: "/tmp/ARenamed.swift")

        var history = NavigationHistory(lineThreshold: 10)
        history.record(NavigationLocation(url: fileA, line: 5, column: 1))
        #expect(!history.canGoBack)

        // Nearby move updates current in place.
        history.record(NavigationLocation(url: fileA, line: 8, column: 4))
        #expect(!history.canGoBack)
        #expect(history.current == NavigationLocation(url: fileA, line: 8, column: 4))

        // Distant jump in same file pushes previous position.
        history.record(NavigationLocation(url: fileA, line: 50, column: 1))
        #expect(history.canGoBack)
        #expect(history.backStack == [NavigationLocation(url: fileA, line: 8, column: 4)])

        // Switching to another file pushes again.
        history.record(NavigationLocation(url: fileB, line: 12, column: 3))
        #expect(history.backStack.count == 2)

        // Back returns to fileA:50, then fileA:8.
        #expect(history.goBack() == NavigationLocation(url: fileA, line: 50, column: 1))
        #expect(history.canGoForward)
        #expect(history.goBack() == NavigationLocation(url: fileA, line: 8, column: 4))
        #expect(!history.canGoBack)

        // Forward returns to fileA:50.
        #expect(history.goForward() == NavigationLocation(url: fileA, line: 50, column: 1))

        // Rename updates all occurrences of fileA.
        history.rename(from: fileA, to: fileARenamed)
        #expect(history.current?.url == fileARenamed)
        #expect(history.backStack.first?.url == fileARenamed)

        // Skipping missing files during goForward.
        #expect(history.goForward(isValid: { $0.url != fileB }) == nil)
    }

    // MARK: - CommandRegistry Step 11 Shortcuts

    @Test func step11DefaultShortcutsHaveNoConflictsAndSupportArrows() {
        let defaults = CommandRegistry()
        #expect(defaults.problems.isEmpty)
        #expect(defaults.shortcuts[.goToLine] == "cmd+l")
        #expect(defaults.shortcuts[.toggleComment] == "cmd+/")
        #expect(defaults.shortcuts[.indent] == "cmd+]")
        #expect(defaults.shortcuts[.outdent] == "cmd+[")
        #expect(defaults.shortcuts[.toggleWordWrap] == "cmd+ctrl+w")
        #expect(defaults.shortcuts[.previousCursorPosition] == "cmd+ctrl+left")
        #expect(defaults.shortcuts[.nextCursorPosition] == "cmd+ctrl+right")
        #expect(EditorCommand.previousCursorPosition.descriptor.title == "Previous Cursor Position")
        #expect(EditorCommand.nextCursorPosition.descriptor.title == "Next Cursor Position")

        let custom = CommandRegistry(overrides: .object([
            "previousCursorPosition": .string("ctrl+cmd+up"),
            "nextCursorPosition": .string("ctrl+cmd+down"),
        ]))
        #expect(custom.problems.isEmpty)
        #expect(custom.shortcuts[.previousCursorPosition] == "cmd+ctrl+up")
        #expect(custom.shortcuts[.nextCursorPosition] == "cmd+ctrl+down")
    }
}
