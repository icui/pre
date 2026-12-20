import Foundation

/// Disposable input shared by the two native editor probes.
public enum TextKitSample {
    public static func file(_ name: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "PreProbe-\(name).swift")
        let row = name == "unicode" ? "let café = \"👩🏽‍💻 e\u{301} 日本語 مرحبا\"\n" : "let answer = 42 // sample\n"
        let count = name == "large" ? 50_000 : 500
        let width = name == "long" ? 5000 : 30
        let source = "let wrapped = \"" + String(repeating: "hello ", count: width)
            + "\"\nlet issue = missing\n" + String(repeating: row, count: count) + "let last = missing\n"
        try source.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    public static func next(_ query: String, after selection: NSRange, in text: NSString) -> NSRange? {
        let start = min(selection.upperBound, text.length)
        var match = text.range(of: query, range: NSRange(location: start, length: text.length - start))
        if match.location == NSNotFound { match = text.range(of: query) }
        return match.location == NSNotFound ? nil : match
    }
}
