import EditorCore
import Foundation
import Testing

@Suite struct LineIndexTests {
    @Test func countsEveryLineEnding() {
        #expect(LineIndex("" as NSString).starts == [0])
        #expect(LineIndex("a" as NSString).starts == [0])
        #expect(LineIndex("a\nb\n" as NSString).starts == [0, 2, 4])
        #expect(LineIndex("a\r\nb\rc" as NSString).starts == [0, 3, 5])
        #expect(LineIndex("\r\n\r\n" as NSString).starts == [0, 2, 4])
    }

    @Test func findsLineNumbers() {
        let index = LineIndex("ab\ncd\n\nef" as NSString)
        #expect(index.lineCount == 4)
        #expect(index.lineNumber(at: 0) == 1)
        #expect(index.lineNumber(at: 2) == 1)
        #expect(index.lineNumber(at: 3) == 2)
        #expect(index.lineNumber(at: 6) == 3)
        #expect(index.lineNumber(at: 9) == 4)
        #expect(index.isLineStart(3))
        #expect(!index.isLineStart(4))
    }

    /// Replays edits the way `NSTextStorage` reports them and compares with a full rebuild.
    @Test(arguments: [
        ("a\nb\nc", NSRange(location: 1, length: 0), "\n"),       // insert a break
        ("a\nb\nc", NSRange(location: 1, length: 1), ""),         // delete a break
        ("a\nb\nc", NSRange(location: 0, length: 5), "x"),        // replace everything
        ("a\rb", NSRange(location: 2, length: 0), "\n"),          // \r + \n merges into \r\n
        ("a\r\nb", NSRange(location: 2, length: 0), "x"),         // splitting \r\n makes two
        ("a\r\nb", NSRange(location: 1, length: 1), ""),          // \r\n → \n
        ("one\ntwo\nthree\n", NSRange(location: 4, length: 4), "2\n2b\n"),
        ("", NSRange(location: 0, length: 0), "\n\n"),
        ("x\n", NSRange(location: 2, length: 0), "y"),
    ])
    func incrementalMatchesRebuild(original: String, replaced: NSRange, insert: String) {
        let text = NSMutableString(string: original)
        var index = LineIndex(text)
        text.replaceCharacters(in: replaced, with: insert)
        let inserted = (insert as NSString).length
        index.apply(editedRange: NSRange(location: replaced.location, length: inserted),
                    changeInLength: inserted - replaced.length, in: text)
        #expect(index == LineIndex(text))
    }

    @Test func randomEditsMatchRebuild() {
        var rng = SystemRandomNumberGenerator()
        let pieces = ["a", "bc", "\n", "\r", "\r\n", "", "x\ny"]
        let text = NSMutableString(string: "start\nmiddle\r\nend\r")
        var index = LineIndex(text)
        for _ in 0..<500 {
            let location = Int.random(in: 0...text.length, using: &rng)
            let length = Int.random(in: 0...min(3, text.length - location), using: &rng)
            let insert = pieces.randomElement(using: &rng)! as NSString
            text.replaceCharacters(in: NSRange(location: location, length: length), with: insert as String)
            index.apply(editedRange: NSRange(location: location, length: insert.length),
                        changeInLength: insert.length - length, in: text)
            #expect(index == LineIndex(text))
            if index != LineIndex(text) { break }
        }
    }
}
