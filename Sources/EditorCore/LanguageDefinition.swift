import Foundation

/// A language as data, in the JSON form user language files will use. Built-in languages are
/// written as these values too, so the format can express everything Pre ships with.
///
/// Every field is optional so a definition can build on another (`extends`, or a definition
/// that reuses a built-in's `id`). See `SyntaxRegistry` for how definitions merge.
public struct LanguageDefinition: Codable, Equatable, Sendable {
    public struct Block: Codable, Equatable, Sendable {
        public var open: String
        public var close: String
        public var nests: Bool?
        /// Only as the first thing on a line (Ruby's `=begin`).
        public var lineStart: Bool?

        public init(open: String, close: String, nests: Bool? = nil, lineStart: Bool? = nil) {
            self.open = open; self.close = close; self.nests = nests; self.lineStart = lineStart
        }
    }

    public struct Quote: Codable, Equatable, Sendable {
        public var open: String
        /// Defaults to `open`; empty means the string runs to the end of the line.
        public var close: String?
        /// One character; defaults to a backslash, and `""` means no escapes.
        public var escape: String?
        public var multiline: Bool?
        /// One character or one escape, or it isn't a string (Rust's `'a'` versus `'a`).
        public var charLiteral: Bool?
        /// Not right after a value, where the quote is an operator (Julia's `A'`).
        public var notAfterValue: Bool?

        public init(open: String, close: String? = nil, escape: String? = nil, multiline: Bool? = nil,
                    charLiteral: Bool? = nil, notAfterValue: Bool? = nil) {
            self.open = open; self.close = close; self.escape = escape; self.multiline = multiline
            self.charLiteral = charLiteral; self.notAfterValue = notAfterValue
        }
    }

    public struct Options: Codable, Equatable, Sendable {
        /// Words match regardless of case.
        public var caseInsensitive: Bool?
        /// A capitalized word with a lowercase letter is a `type` (`String`, not `MAX`).
        public var capitalizedTypes: Bool?
        /// A line comment starts only at the start of a line or after a space (shell `#`).
        public var commentAfterSpace: Bool?
        /// The first word of a line followed by `:` or `=` is a `key`.
        public var keys: Bool?
        /// A line starting with `[` is a `section`.
        public var sections: Bool?
        /// `name!` is a `macro`.
        public var bangMacros: Bool?

        public init(caseInsensitive: Bool? = nil, capitalizedTypes: Bool? = nil, commentAfterSpace: Bool? = nil,
                    keys: Bool? = nil, sections: Bool? = nil, bangMacros: Bool? = nil) {
            self.caseInsensitive = caseInsensitive; self.capitalizedTypes = capitalizedTypes
            self.commentAfterSpace = commentAfterSpace; self.keys = keys; self.sections = sections
            self.bangMacros = bangMacros
        }
    }

    public var id: String
    public var name: String?
    /// The id of a language to start from.
    public var extends: String?
    public var extensions: [String]?
    public var fileNames: [String]?
    /// Other names a Markdown fence may use.
    public var aliases: [String]?
    /// `#!` interpreter names without version digits.
    public var interpreters: [String]?
    public var lineComments: [String]?
    public var blockComments: [Block]?
    public var strings: [Quote]?
    /// Kind name → words (`"keyword": ["if", "for"]`).
    public var words: [String: [String]]?
    /// One ASCII character → the kind of the word it starts (`"$": "variable"`).
    public var prefixes: [String: String]?
    /// Extra characters inside words, such as `-` in CSS.
    public var wordCharacters: String?
    /// Extra characters that may also start a word, such as `$` in JavaScript.
    public var wordStartCharacters: String?
    public var options: Options?

    public init(id: String, name: String? = nil, extends: String? = nil, extensions: [String]? = nil,
                fileNames: [String]? = nil, aliases: [String]? = nil, interpreters: [String]? = nil,
                lineComments: [String]? = nil, blockComments: [Block]? = nil, strings: [Quote]? = nil,
                words: [String: [String]]? = nil, prefixes: [String: String]? = nil, wordCharacters: String? = nil,
                wordStartCharacters: String? = nil, options: Options? = nil) {
        self.id = id; self.name = name; self.extends = extends; self.extensions = extensions
        self.fileNames = fileNames; self.aliases = aliases; self.interpreters = interpreters
        self.lineComments = lineComments; self.blockComments = blockComments; self.strings = strings
        self.words = words; self.prefixes = prefixes; self.wordCharacters = wordCharacters
        self.wordStartCharacters = wordStartCharacters; self.options = options
    }

    public struct Problem: Error, Equatable, CustomStringConvertible, Sendable {
        public let message: String
        public var description: String { message }
    }

    /// True when the definition sets any scanning rule, as opposed to only names and file
    /// matching.
    var hasRules: Bool {
        lineComments != nil || blockComments != nil || strings != nil || words != nil || prefixes != nil
            || wordCharacters != nil || wordStartCharacters != nil || options != nil
    }

    /// `self` on top of `base`: set fields replace the base's, `words` and `prefixes` merge,
    /// and options merge field by field. File matching is inherited only when `inheritMatching`
    /// (a definition reusing the base's id), so a new language extending C doesn't claim `.c`;
    /// then the lists merge.
    func merged(onto base: LanguageDefinition, inheritMatching: Bool) -> LanguageDefinition {
        func union(_ a: [String]?, _ b: [String]?) -> [String]? {
            guard let a else { return b }
            guard let b else { return a }
            return a + b.filter { !a.contains($0) }
        }
        var result = base
        result.id = id
        result.name = name ?? base.name
        result.extends = nil
        if inheritMatching {
            result.extensions = union(base.extensions, extensions)
            result.fileNames = union(base.fileNames, fileNames)
            result.aliases = union(base.aliases, aliases)
            result.interpreters = union(base.interpreters, interpreters)
        } else {
            result.extensions = extensions
            result.fileNames = fileNames
            result.aliases = aliases
            result.interpreters = interpreters
        }
        result.lineComments = lineComments ?? base.lineComments
        result.blockComments = blockComments ?? base.blockComments
        result.strings = strings ?? base.strings
        if let options {
            let b = base.options ?? Options()
            result.options = Options(caseInsensitive: options.caseInsensitive ?? b.caseInsensitive,
                                     capitalizedTypes: options.capitalizedTypes ?? b.capitalizedTypes,
                                     commentAfterSpace: options.commentAfterSpace ?? b.commentAfterSpace,
                                     keys: options.keys ?? b.keys, sections: options.sections ?? b.sections,
                                     bangMacros: options.bangMacros ?? b.bangMacros)
        }
        if let words {
            let folded = result.options?.caseInsensitive ?? false
            let reassigned = Set(words.values.joined().map { folded ? $0.lowercased() : $0 })
            var merged: [String: [String]] = [:]
            for (kind, list) in base.words ?? [:] {
                let kept = list.filter { !reassigned.contains(folded ? $0.lowercased() : $0) }
                if !kept.isEmpty { merged[kind] = kept }
            }
            for (kind, list) in words { merged[kind] = union(merged[kind], list) }
            result.words = merged
        }
        if let prefixes { result.prefixes = (base.prefixes ?? [:]).merging(prefixes) { $1 } }
        result.wordCharacters = wordCharacters ?? base.wordCharacters
        result.wordStartCharacters = wordStartCharacters ?? base.wordStartCharacters
        return result
    }

    /// The scanner rules, or a problem a user can fix.
    func compile() throws(Problem) -> CodeRules {
        func fail(_ message: String) -> Problem { Problem(message: "\(id): \(message)") }
        func units(_ text: String, _ what: String) throws(Problem) -> [UInt16] {
            guard !text.isEmpty else { throw fail("\(what) can't be empty") }
            return Array(text.utf16)
        }
        func kind(_ name: String) throws(Problem) -> SyntaxKind {
            guard let kind = SyntaxKind(rawValue: name) else {
                throw fail("unknown kind \"\(name)\"; use one of \(SyntaxKind.allCases.map(\.rawValue).joined(separator: ", "))")
            }
            return kind
        }

        var rules = CodeRules()
        for comment in lineComments ?? [] { rules.lineComments.append(try units(comment, "a line comment")) }
        for block in blockComments ?? [] {
            rules.blocks.append(BlockRule(open: try units(block.open, "a block comment's open"),
                                          close: try units(block.close, "a block comment's close"),
                                          nests: block.nests ?? false, lineStart: block.lineStart ?? false))
        }
        for quote in strings ?? [] {
            let escape = quote.escape ?? "\\"
            guard escape.utf16.count <= 1 else { throw fail("a string's escape must be one character") }
            rules.strings.append(StringRule(open: try units(quote.open, "a string's open"),
                                            close: Array((quote.close ?? quote.open).utf16), escape: escape.utf16.first,
                                            multiline: quote.multiline ?? false, charLiteral: quote.charLiteral ?? false,
                                            notAfterValue: quote.notAfterValue ?? false))
        }
        guard rules.blocks.count < 256, rules.strings.count < 256 else { throw fail("too many comment or string rules") }
        for (name, list) in (words ?? [:]).sorted(by: { $0.key < $1.key }) {
            let kind = try kind(name)
            for word in list { rules.words[word] = kind }
        }
        for (character, name) in (prefixes ?? [:]).sorted(by: { $0.key < $1.key }) {
            guard character.utf16.count == 1, let unit = character.utf16.first, unit < 128 else {
                throw fail("prefix \"\(character)\" must be one ASCII character")
            }
            rules.prefixes[Int(unit)] = try kind(name)
        }
        rules.wordChars = ASCIISet(wordCharacters ?? "")
        rules.wordStarts = ASCIISet(wordStartCharacters ?? "")
        let options = options ?? Options()
        rules.caseInsensitive = options.caseInsensitive ?? false
        rules.capitalizedTypes = options.capitalizedTypes ?? false
        rules.commentAfterSpace = options.commentAfterSpace ?? false
        rules.keys = options.keys ?? false
        rules.sections = options.sections ?? false
        rules.bangMacros = options.bangMacros ?? false
        rules.prepare()
        return rules
    }
}
