import Foundation

/// A built-in language: how to recognize its files and how to color them. All ranges use
/// TextKit's UTF-16 coordinates. Rules are data (`CodeRules`), so custom definitions can later
/// be loaded from files without changing the scanner.
public struct SyntaxLanguage: Sendable, Equatable {
    public enum Kind: Int, Sendable { case comment = 1, string, keyword, number, type, attribute, inserted, deleted }

    public let id: String
    public let name: String
    /// Lowercased, without the dot.
    public let extensions: [String]
    /// Lowercased whole file names (`makefile`, `.zshrc`).
    public let fileNames: [String]
    /// Other names a Markdown fence may use (`js`, `sh`, `objc`).
    public let aliases: [String]
    /// `#!` interpreter names, without version digits (`python`, `node`).
    public let interpreters: [String]
    let grammar: Grammar

    public static func == (a: SyntaxLanguage, b: SyntaxLanguage) -> Bool { a.id == b.id }

    public static let all: [SyntaxLanguage] = SyntaxCatalog.languages

    public static func named(_ id: String) -> SyntaxLanguage? {
        let key = id.lowercased()
        return all.first { $0.id == key } ?? Lookup.shared.byName[key]
    }

    /// Picks a language from the file name, falling back to a `#!` first line.
    public static func forFile(named fileName: String, firstLine: String? = nil) -> SyntaxLanguage? {
        let lookup = Lookup.shared
        let lower = fileName.lowercased()
        if let language = lookup.byFileName[lower] { return language }
        if lower.hasPrefix("dockerfile.") || lower.hasPrefix("containerfile.") { return named("dockerfile") }
        if lower.hasPrefix(".env.") { return named("dotenv") }
        let ext = (lower as NSString).pathExtension
        if !ext.isEmpty, let language = lookup.byExtension[ext] { return language }
        if let firstLine, let interpreter = interpreter(fromShebang: firstLine) {
            return lookup.byInterpreter[interpreter]
        }
        return nil
    }

    /// `#!/usr/bin/env -S python3.12 -u` → `python`.
    static func interpreter(fromShebang line: String) -> String? {
        guard line.hasPrefix("#!") else { return nil }
        var words = line.dropFirst(2).split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
        guard !words.isEmpty else { return nil }
        var program = (words.removeFirst() as NSString).lastPathComponent
        if program == "env" {
            guard let next = words.first(where: { !$0.hasPrefix("-") }) else { return nil }
            program = (next as NSString).lastPathComponent
        }
        while let last = program.last, last.isNumber || last == "." { program.removeLast() }
        return program.lowercased()
    }

    /// Tokens of `text` scanned from its start, in order.
    public func enumerate(_ text: String, token: (Kind, NSRange) -> Void) {
        let string = text as NSString
        for item in SyntaxHighlighter(language: self).highlight(string, range: NSRange(location: 0, length: string.length)).tokens {
            token(item.kind, item.range)
        }
    }

    private struct Lookup: Sendable {
        static let shared = Lookup()
        var byExtension: [String: SyntaxLanguage] = [:]
        var byFileName: [String: SyntaxLanguage] = [:]
        var byInterpreter: [String: SyntaxLanguage] = [:]
        var byName: [String: SyntaxLanguage] = [:]

        init() {
            // Earlier entries win, so the catalog order settles shared extensions.
            for language in SyntaxLanguage.all {
                for ext in language.extensions where byExtension[ext] == nil { byExtension[ext] = language }
                for name in language.fileNames where byFileName[name] == nil { byFileName[name] = language }
                for name in language.interpreters where byInterpreter[name] == nil { byInterpreter[name] = language }
                for name in [language.name.lowercased()] + language.aliases + language.extensions where byName[name] == nil {
                    byName[name] = language
                }
            }
        }
    }
}

public struct SyntaxToken: Equatable, Sendable {
    public let kind: SyntaxLanguage.Kind
    public let range: NSRange
}
