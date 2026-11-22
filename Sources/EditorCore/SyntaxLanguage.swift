import Foundation

/// Lightweight line-oriented coloring. All ranges use TextKit's UTF-16 coordinates.
public enum SyntaxLanguage: String {
    case swift, json

    public enum Kind: Int { case comment = 1, string, keyword, number }

    private static let strings = #""(?:\\[^\r\n]|[^"\\\r\n])*"?"#
    private static let numbers = #"\b(?:0[xX][\da-fA-F_]+|\d[\d_]*(?:\.\d+)?(?:[eE][+-]?\d+)?)\b"#
    private static let swiftPattern = expression(comment: #"//[^\r\n]*|/\*[^\r\n]*?\*/"#,
        keywords: "actor|any|as|associatedtype|async|await|break|case|catch|class|continue|default|defer|deinit|do|else|enum|extension|false|fileprivate|for|func|get|guard|if|import|in|init|inout|internal|is|let|mutating|nil|nonisolated|open|override|private|protocol|public|repeat|return|self|Self|set|some|static|struct|subscript|super|switch|throw|throws|true|try|typealias|var|where|while")
    private static let jsonPattern = expression(comment: "(?!)", keywords: "true|false|null")

    private static func expression(comment: String, keywords: String) -> NSRegularExpression {
        try! NSRegularExpression(pattern: "(\(comment))|(\(strings))|\\b(\(keywords))\\b|(\(numbers))")
    }

    public func enumerate(_ text: String, token: (Kind, NSRange) -> Void) {
        let expression = self == .swift ? Self.swiftPattern : Self.jsonPattern
        for match in expression.matches(in: text, range: NSRange(location: 0, length: text.utf16.count)) {
            for index in 1..<match.numberOfRanges where match.range(at: index).location != NSNotFound {
                if let kind = Kind(rawValue: index) { token(kind, match.range) }
                break
            }
        }
    }
}
