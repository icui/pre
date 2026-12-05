import Foundation

public struct GitConflictRegion {
    public let range: NSRange
    public let ours: String
    public let base: String?
    public let theirs: String
}

public struct GitConflictMarkers {
    public private(set) var regions: [GitConflictRegion] = []
    public private(set) var hasMarkers = false

    public init(_ text: String) {
        let source = text as NSString
        var offset = 0
        var start: NSRange?
        var ancestor: NSRange?
        var divider: NSRange?
        var width = 0
        func between(_ first: NSRange, _ next: NSRange) -> String {
            source.substring(with: NSRange(location: NSMaxRange(first), length: next.location - NSMaxRange(first)))
        }
        while offset < source.length {
            let line = source.lineRange(for: NSRange(location: offset, length: 0))
            offset = NSMaxRange(line)
            guard line.length >= 7, "<|=>".utf16.contains(source.character(at: line.location)) else { continue }
            let value = source.substring(with: line).trimmingCharacters(in: .newlines)
            guard let symbol = value.first, "<|=>".contains(symbol) else { continue }
            let count = value.prefix(while: { $0 == symbol }).count
            let suffix = value.dropFirst(count)
            guard count >= 7, suffix.isEmpty || (symbol != "=" && suffix.first == " ") else { continue }
            // `=======` and `|||||||` alone also underline Markdown/reST titles; only `<` and `>` count.
            if symbol == "<" || symbol == ">" { hasMarkers = true }
            if symbol == "<" {
                start = line
                width = count
                ancestor = nil
                divider = nil
            } else if let opening = start, width == count {
                switch symbol {
                case "|" where ancestor == nil && divider == nil: ancestor = line
                case "=" where divider == nil: divider = line
                case ">" where divider != nil:
                    let split = divider!
                    regions.append(GitConflictRegion(range: NSUnionRange(opening, line),
                        ours: between(opening, ancestor ?? split), base: ancestor.map { between($0, split) },
                        theirs: between(split, line)))
                    start = nil
                default: start = nil
                }
            }
        }
    }
}
