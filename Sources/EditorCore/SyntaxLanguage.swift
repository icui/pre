import Foundation

/// Comment delimiters used by Toggle Comment, derived from a `SyntaxLanguage`.
public struct CommentTokens: Equatable, Sendable {
    public struct Block: Equatable, Sendable {
        public let open: String
        public let close: String

        public init(open: String, close: String) {
            self.open = open
            self.close = close
        }
    }

    public let line: String?
    public let block: Block?

    public init(line: String? = nil, block: Block? = nil) {
        self.line = line
        self.block = block
    }
}

/// A language: how to recognize its files and how to color them. Built from a
/// `LanguageDefinition`; Markup, Markdown and Diff use built-in scanners and take only names
/// and file matching from theirs.
public struct SyntaxLanguage: Sendable, Equatable {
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
    /// The resolved definition (after `extends`), for building on this language.
    public let definition: LanguageDefinition
    let grammar: Grammar

    init(_ definition: LanguageDefinition, grammar: Grammar) {
        self.definition = definition
        self.grammar = grammar
        id = definition.id
        name = definition.name ?? definition.id
        extensions = (definition.extensions ?? []).map { ($0.hasPrefix(".") ? String($0.dropFirst()) : $0).lowercased() }
        fileNames = (definition.fileNames ?? []).map { $0.lowercased() }
        aliases = (definition.aliases ?? []).map { $0.lowercased() }
        interpreters = (definition.interpreters ?? []).map { $0.lowercased() }
    }

    public static func == (a: SyntaxLanguage, b: SyntaxLanguage) -> Bool { a.id == b.id && a.definition == b.definition }

    /// Line and block comment tokens for this language, or nil if the language has no comments
    /// (such as Diff).
    public var commentTokens: CommentTokens? {
        switch grammar {
        case .markup, .markdown:
            return CommentTokens(line: nil, block: CommentTokens.Block(open: "<!--", close: "-->"))
        case .diff:
            return nil
        case .code:
            let line = definition.lineComments?.first(where: { !$0.isEmpty })
            let block = definition.blockComments?.first(where: { !$0.open.isEmpty && !$0.close.isEmpty })
                .map { CommentTokens.Block(open: $0.open, close: $0.close) }
            guard line != nil || block != nil else { return nil }
            return CommentTokens(line: line, block: block)
        }
    }

    /// Tokens of `text` scanned from its start, in order.
    public func enumerate(_ text: String, in registry: SyntaxRegistry = .builtIn, token: (SyntaxKind, NSRange) -> Void) {
        let string = text as NSString
        let highlighter = SyntaxHighlighter(language: self, registry: registry)
        for item in highlighter.highlight(string, range: NSRange(location: 0, length: string.length)).tokens {
            token(item.kind, item.range)
        }
    }
}

public struct SyntaxToken: Equatable, Sendable {
    public let kind: SyntaxKind
    public let range: NSRange
}

/// The languages Pre knows: the built-ins plus user definitions layered on top. Immutable;
/// reloading user definitions builds a new registry.
///
/// A user definition with a built-in's `id` changes that language: rules it sets replace the
/// built-in's, `words` and `prefixes` merge, and its extensions and file names are added. One
/// with a new `id` and `extends` starts from another language's rules but claims only its own
/// files. User languages win file matching over built-ins.
public final class SyntaxRegistry: Sendable {
    public static let builtIn = SyntaxRegistry()

    public let languages: [SyntaxLanguage]
    /// Definitions that were skipped, with the reason.
    public let problems: [LanguageDefinition.Problem]
    private let indexByID: [String: Int]
    private let byExtension: [String: Int]
    private let byFileName: [String: Int]
    private let byInterpreter: [String: Int]
    private let byName: [String: Int]

    public init(adding definitions: [LanguageDefinition] = []) {
        var languages = SyntaxCatalog.languages
        var problems: [LanguageDefinition.Problem] = []
        var userIDs: [String] = []
        var pending = definitions
        while !pending.isEmpty {
            var next: [LanguageDefinition] = []
            var resolvedAny = false
            for definition in pending {
                if let ext = definition.extends, ext != definition.id,
                   !languages.contains(where: { $0.id == ext }),
                   pending.contains(where: { $0.id == ext }) {
                    next.append(definition)
                    continue
                }
                do {
                    let language = try Self.resolve(definition, among: languages)
                    if let index = languages.firstIndex(where: { $0.id == language.id }) {
                        languages[index] = language
                    } else {
                        languages.append(language)
                    }
                    userIDs.removeAll { $0 == language.id }
                    userIDs.append(language.id)
                    resolvedAny = true
                } catch {
                    problems.append(error)
                }
            }
            if !resolvedAny {
                for definition in next {
                    let ext = definition.extends ?? ""
                    problems.append(LanguageDefinition.Problem(
                        message: "\(definition.id): can't extend \"\(ext)\" (circular or failed base)"))
                }
                break
            }
            pending = next
        }
        self.languages = languages
        self.problems = problems

        var indexByID: [String: Int] = [:]
        var byExtension: [String: Int] = [:], byFileName: [String: Int] = [:]
        var byInterpreter: [String: Int] = [:], byName: [String: Int] = [:]
        func add(_ index: Int, replacing: Bool) {
            let language = languages[index]
            func put(_ keys: [String], _ table: inout [String: Int]) {
                for key in keys where replacing || table[key] == nil { table[key] = index }
            }
            put(language.extensions, &byExtension)
            put(language.fileNames, &byFileName)
            put(language.interpreters, &byInterpreter)
            put([language.id.lowercased(), language.name.lowercased()] + language.aliases + language.extensions, &byName)
        }
        for (index, language) in languages.enumerated() {
            indexByID[language.id] = index
            if !userIDs.contains(language.id) { add(index, replacing: false) }
        }
        // Earlier built-ins win among themselves; user languages win over everything.
        for id in userIDs { if let index = indexByID[id] { add(index, replacing: true) } }
        self.indexByID = indexByID
        self.byExtension = byExtension
        self.byFileName = byFileName
        self.byInterpreter = byInterpreter
        self.byName = byName
    }

    private static func resolve(_ definition: LanguageDefinition, among languages: [SyntaxLanguage])
        throws(LanguageDefinition.Problem) -> SyntaxLanguage {
        guard !definition.id.isEmpty else { throw LanguageDefinition.Problem(message: "a language needs an id") }
        let baseID = definition.extends ?? (languages.contains { $0.id == definition.id } ? definition.id : nil)
        guard let baseID else {
            guard definition.name != nil else {
                throw LanguageDefinition.Problem(message: "\(definition.id): a new language needs a name")
            }
            return SyntaxLanguage(definition, grammar: .code(try definition.compile()))
        }
        guard let base = languages.first(where: { $0.id == baseID }) else {
            throw LanguageDefinition.Problem(message: "\(definition.id): there is no language \"\(baseID)\" to extend")
        }
        let merged = definition.merged(onto: base.definition, inheritMatching: baseID == definition.id)
        if case .code = base.grammar {
            return SyntaxLanguage(merged, grammar: .code(try merged.compile()))
        }
        guard !definition.hasRules else {
            throw LanguageDefinition.Problem(message: "\(definition.id): \(base.name) has a built-in scanner; only its names and files can change")
        }
        return SyntaxLanguage(merged, grammar: base.grammar)
    }

    public func language(id: String) -> SyntaxLanguage? { indexByID[id].map { languages[$0] } }

    /// By id, name, fence alias or extension (`js`, `C++`, `objc`).
    public func named(_ name: String) -> SyntaxLanguage? { index(named: name).map { languages[$0] } }

    func index(named name: String) -> Int? { byName[name.lowercased()] }

    /// Picks a language from the file name, falling back to a `#!` first line.
    public func forFile(named fileName: String, firstLine: String? = nil) -> SyntaxLanguage? {
        let lower = fileName.lowercased()
        if let index = byFileName[lower] { return languages[index] }
        if lower.hasPrefix("dockerfile.") || lower.hasPrefix("containerfile.") { return language(id: "dockerfile") }
        if lower.hasPrefix(".env.") { return language(id: "dotenv") }
        let ext = (lower as NSString).pathExtension
        if !ext.isEmpty, let index = byExtension[ext] { return languages[index] }
        if let firstLine, let interpreter = Self.interpreter(fromShebang: firstLine), let index = byInterpreter[interpreter] {
            return languages[index]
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
}
