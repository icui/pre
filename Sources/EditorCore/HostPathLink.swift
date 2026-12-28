import Foundation

/// A file a program on a host printed, such as `src/App.swift:12:5`, `/var/log/app.log` or
/// `~/notes.txt`. Read from the text alone, since whether the file is there only the host knows.
public struct HostPathLink: Equatable, Sendable {
    /// As printed.
    public let path: String
    public let line: Int?
    public let column: Int?
    /// Hardly anything but a file looks like this, so a plain tap may open it.
    public let isCertain: Bool

    public init(path: String, line: Int? = nil, column: Int? = nil, isCertain: Bool = true) {
        self.path = path
        self.line = line
        self.column = column
        self.isCertain = isCertain
    }

    public var name: String { (path as NSString).lastPathComponent + (line.map { ":\($0)" } ?? "") }

    /// The link at character `column` of `text`, which has one character per terminal cell (NUL for the
    /// second cell of a wide one).
    public static func link(atColumn column: Int, in text: String) -> HostPathLink? {
        let cells = Array(text)
        guard cells.indices.contains(column), !isDelimiter(cells[column]) else { return nil }
        // A quoted path may have spaces. Other quoted text falls back to the word under the pointer.
        if let quoted = quotedRange(around: column, in: cells), cells[quoted].contains(where: \.isWhitespace),
           let link = parse(cells[quoted], column: column), hasExtension(link.path) { return link }
        var start = column, end = column + 1
        while start > 0, !isDelimiter(cells[start - 1]) { start -= 1 }
        while end < cells.count, !isDelimiter(cells[end]) { end += 1 }
        return parse(cells[start..<end], column: column)
    }

    /// The inside of the quotes around `column`. An apostrophe within a word doesn't open or close them.
    private static func quotedRange(around column: Int, in cells: [Character]) -> Range<Int>? {
        func isWord(_ index: Int) -> Bool { cells.indices.contains(index) && (cells[index].isLetter || cells[index].isNumber) }
        var index = 0
        while index < column {
            let quote = cells[index]
            if "\"'`".contains(quote), !isWord(index - 1),
               let close = cells.indices[(index + 1)...].first(where: { cells[$0] == quote && !isWord($0 + 1) }) {
                if close > column { return index + 1..<close }
                index = close
            }
            index += 1
        }
        return nil
    }

    private static func parse(_ token: ArraySlice<Character>, column: Int) -> HostPathLink? {
        // `path`, `path:line` or `path:line:column`; `grep` puts text after another colon.
        var parts = token.split(separator: ":", omittingEmptySubsequences: false)
        let first = parts.removeFirst()
        // `https://…`, or `user@host:~/folder` in a prompt.
        if parts.first?.first == "/" || (first.contains("@") && !first.contains("/")) { return nil }
        var numbers: [Int] = [], linkEnd = first.endIndex
        for part in parts.prefix(2) {
            guard part.allSatisfy({ $0.isASCII && $0.isNumber }), let number = Int(String(part)), number > 0 else { break }
            numbers.append(number)
            linkEnd = part.endIndex
        }
        guard column < linkEnd else { return nil }

        var path = String(first.filter { $0 != "\0" })
        // A sentence's end, or what `ls -F` adds.
        while let last = path.last, ".,!?*@".contains(last) { path.removeLast() }
        guard path.contains(where: \.isLetter) || path.contains("/") && path.contains(where: \.isNumber) else { return nil }
        let hasFolder = path.contains("/"), hasExtension = hasExtension(path)
        let isMakefile = !numbers.isEmpty && path.first?.isUppercase == true
        guard hasFolder || hasExtension || isMakefile else { return nil }
        return HostPathLink(path: path, line: numbers.first, column: numbers.count > 1 ? numbers[1] : nil,
                            isCertain: hasExtension && (hasFolder || !numbers.isEmpty))
    }

    /// Where the file is.
    public enum Target: Equatable, Sendable {
        /// In the synced folder, by its path there.
        case synced(String)
        /// Elsewhere on the host, `/…` or `~/…`.
        case outside(String)
    }

    /// `directory` is the shell's current folder and `syncedFolder` this project's folder on the host, if known.
    public func target(in directory: String, syncedFolder: String?) -> Target {
        if path == "~" || path.hasPrefix("~/") { return .outside(path) }
        var parts: [Substring] = []
        for part in (path.hasPrefix("/") ? path : directory + "/" + path).split(separator: "/") where part != "." {
            if part == ".." { _ = parts.popLast() } else { parts.append(part) }
        }
        let full = "/" + parts.joined(separator: "/")
        if let syncedFolder, full.hasPrefix(syncedFolder + "/") { return .synced(String(full.dropFirst(syncedFolder.count + 1))) }
        return .outside(full)
    }

    private static func isDelimiter(_ character: Character) -> Bool {
        character.isWhitespace || "\"'`()[]{}<>|;,=│".contains(character)
    }

    /// `.swift` or `.gitignore`, not the end of `1.2.3`.
    private static func hasExtension(_ path: String) -> Bool {
        let name = path.split(separator: "/").last ?? ""
        guard !path.hasSuffix("/"), let dot = name.lastIndex(of: ".") else { return false }
        let end = name[name.index(after: dot)...]
        return (1...12).contains(end.count) && end.first?.isLetter == true && end.allSatisfy { $0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" }
    }
}
