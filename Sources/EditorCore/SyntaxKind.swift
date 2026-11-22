import Foundation

/// What a token is. The raw values are the public vocabulary that language definitions and
/// themes use. Each kind except the roots falls back to a coarser one, so a theme that styles
/// only `keyword` also styles `constant` and `markup.tag`.
public enum SyntaxKind: String, CaseIterable, Codable, Sendable {
    case comment
    case string
    case number
    case keyword
    /// `true`, `nil`, `None`.
    case constant
    case type
    /// Built-in functions and types that aren't keywords (`len`, `int`, `usize`).
    case builtin
    /// Decorators, annotations, directives: `@objc`, `#if`, `#include`.
    case attribute
    /// `println!`.
    case macro
    /// `$HOME`, `@ivar`, YAML anchors.
    case variable
    /// `:atom`.
    case symbol
    /// The key of a key-value line in configuration files.
    case key
    /// `[section]` headers.
    case section
    case markupTag = "markup.tag"
    case markupAttribute = "markup.attribute"
    case markupEntity = "markup.entity"
    case markupHeading = "markup.heading"
    case markupCode = "markup.code"
    case markupLink = "markup.link"
    /// List bullets, quote markers, rules and code fences.
    case markupMarker = "markup.marker"
    case diffHeader = "diff.header"
    case diffRange = "diff.range"
    case diffInserted = "diff.inserted"
    case diffDeleted = "diff.deleted"

    /// The next coarser kind, or nil for a root.
    public var fallback: SyntaxKind? {
        switch self {
        case .comment, .string, .number, .keyword, .type, .attribute, .diffInserted, .diffDeleted: nil
        case .constant, .markupTag, .markupHeading, .diffHeader: .keyword
        case .builtin, .key, .markupLink: .type
        case .macro, .variable, .symbol, .section, .markupAttribute, .markupEntity, .markupMarker, .diffRange: .attribute
        case .markupCode: .string
        }
    }

    /// The root this kind falls back to.
    public var root: SyntaxKind {
        var kind = self
        while let next = kind.fallback { kind = next }
        return kind
    }

    /// Looks up this kind in `table`, walking `fallback` until a match is found.
    public func resolve<T>(in table: [SyntaxKind: T]) -> T? {
        var kind: SyntaxKind? = self
        while let current = kind {
            if let value = table[current] { return value }
            kind = current.fallback
        }
        return nil
    }
}
