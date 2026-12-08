import Foundation

/// A file location an agent linked in a chat reply, such as `[Foo.swift](Sources/Foo.swift:12)`,
/// `(/abs/Foo.swift#L12C3)` or `file:///abs/Foo.swift`. Relative paths resolve against the
/// chat's folder.
public struct ChatFileLink: Equatable, Sendable {
    public let fileURL: URL
    public let line: Int?
    public let column: Int?

    /// The file location `url` points at, or nil for web and other non-file links.
    public init?(_ url: URL, root: URL?) {
        if let scheme = url.scheme?.lowercased(), Self.webSchemes.contains(scheme) { return nil }
        var text = url.absoluteString
        if text.hasPrefix("file://") { text.removeFirst("file://".count) }
        text = text.removingPercentEncoding ?? text
        var line: Int?
        var column: Int?
        if let hash = text.lastIndex(of: "#") {
            (line, column) = Self.fragment(text[text.index(after: hash)...])
            text = String(text[..<hash])
        }
        if line == nil {
            // `path:line` or `path:line:column`
            let parts = text.split(separator: ":", omittingEmptySubsequences: false)
            var numbers: [Int] = []
            for part in parts.reversed().prefix(2) {
                guard let n = Int(part) else { break }
                numbers.insert(n, at: 0)
            }
            if !numbers.isEmpty, numbers.count < parts.count {
                text = parts.dropLast(numbers.count).joined(separator: ":")
                line = numbers[0]
                column = numbers.count > 1 ? numbers[1] : nil
            }
        }
        if text.hasPrefix("~/") {
            text = FileManager.default.homeDirectoryForCurrentUser.path + text.dropFirst()
        }
        guard !text.isEmpty else { return nil }
        if text.hasPrefix("/") {
            fileURL = URL(fileURLWithPath: text).standardizedFileURL
        } else if let root {
            fileURL = root.appendingPathComponent(text).standardizedFileURL
        } else {
            return nil
        }
        self.line = line
        self.column = column
    }

    private static let webSchemes: Set<String> = ["http", "https", "mailto", "ftp", "x-apple.systempreferences"]

    /// `L12`, `L12C3` or `L12-L20` (GitHub style).
    private static func fragment(_ text: Substring) -> (Int?, Int?) {
        guard text.first == "L" else { return (nil, nil) }
        let start = text.dropFirst().prefix { $0 != "-" }
        let parts = start.split(separator: "C", maxSplits: 1)
        guard let line = parts.first.flatMap({ Int($0) }) else { return (nil, nil) }
        return (line, parts.count > 1 ? Int(parts[1]) : nil)
    }
}
