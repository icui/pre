import Foundation
import Testing
import EditorCore

@Test func syntaxTokensRespectRangesAndLiteralBoundaries() {
    let text = #"😀 let swiftlet = "if \"//" + 42 // return"#
    var values: [String] = []
    SyntaxLanguage.swift.enumerate(text) { kind, range in
        values.append("\(kind) " + (text as NSString).substring(with: range))
    }
    #expect(values == ["keyword let", #"string "if \"//""#, "number 42", "comment // return"])
}

@Test func jsonTokens() {
    var kinds: [SyntaxLanguage.Kind] = []
    SyntaxLanguage.json.enumerate(#"{"true": [false, null, 1.5e-2]}"#) { kind, _ in kinds.append(kind) }
    #expect(kinds == [.string, .keyword, .keyword, .number])
}
