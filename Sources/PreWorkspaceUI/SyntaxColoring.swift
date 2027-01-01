#if canImport(AppKit)
import AppKit
#else
import UIKit
#endif
import EditorCore

#if canImport(AppKit)
public typealias SyntaxColor = NSColor
private extension NSColor { static var plainCode: NSColor { .textColor } }
#else
public typealias SyntaxColor = UIColor
private extension UIColor { static var plainCode: UIColor { .paneLabel } }
#endif

/// Colors paragraphs with rendering (display-only) attributes, so the text, selection, marked
/// text and undo are untouched. The text view passes every fragment its viewport places
/// (`configureRenderingSurfaceFor`) and they are colored once that layout finishes, so the walk
/// is bounded by the viewport. `colored` remembers which characters carry current colors; an
/// edit forgets everything after it, because an opened comment or string can recolor the rest.
///
/// TextKit 2 quirks (macOS and iPadOS 27): `renderingAttributesValidator` runs only when a fragment is
/// created and `invalidateRenderingAttributes` doesn't bring it back. Attributes changed during
/// layout show on a fragment's first draw but don't redraw one already drawn; changed outside
/// layout, they do. So a fragment seen before whose colors changed is recolored on the next turn.
@MainActor
public final class SyntaxColorer {
    private struct Span: Equatable {
        let kind: SyntaxKind
        let location: Int
        let length: Int
    }
    private final class Applied {
        let generation: Int
        let spans: [Span]
        init(generation: Int, spans: [Span]) {
            self.generation = generation
            self.spans = spans
        }
    }
    private var highlighter: SyntaxHighlighter?
    private weak var manager: NSTextLayoutManager?
    private weak var storage: NSTextStorage?
    /// Redraws text that is already on screen.
    public var redisplay: () -> Void = {}
    private var colored = IndexSet()
    private var placed: [NSTextLayoutFragment] = []
    private let applied = NSMapTable<NSTextLayoutFragment, Applied>.weakToStrongObjects()
    /// Bumped when the palette or language changes, so equal spans still recolor.
    private var generation = 0
    public var palette: [SyntaxKind: SyntaxColor] = [:]

    public init() {}

    public func attach(_ manager: NSTextLayoutManager, storage: NSTextStorage) {
        self.manager = manager
        self.storage = storage
    }

    public func setLanguage(_ language: SyntaxLanguage?, registry: SyntaxRegistry) {
        highlighter = language.map { SyntaxHighlighter(language: $0, registry: registry) }
        recolorAll()
    }

    public func recolorAll() {
        generation += 1
        colored = IndexSet()
        manager?.textViewportLayoutController.layoutViewport()
    }

    /// Called while the storage processes an edit; the viewport layout that follows recolors.
    public func edited(at location: Int) {
        highlighter?.edited(at: location)
        // From the character before the edit too: a deletion at the end of the text leaves
        // nothing after `location`, and its shortened line would otherwise look colored.
        let from = max(0, location - 1)
        if let last = colored.last, last >= from { colored.remove(integersIn: from...last) }
    }

    public func placed(_ fragment: NSTextLayoutFragment) {
        placed.append(fragment)
    }

    /// After the viewport's layout: colors the fragments it placed that aren't current.
    public func colorPlaced() {
        let fragments = placed
        placed = []
        guard let manager, let storage else { return }
        var redraw = false
        for fragment in fragments {
            guard let content = manager.textContentManager else { return }
            let range = fragment.rangeInElement
            let start = manager.offset(of: range.location)
            let end = start + content.offset(from: range.location, to: range.endLocation)
            guard end > start, end <= storage.length, !colored.contains(integersIn: start..<end) else { continue }
            colored.insert(integersIn: start..<end)
            let tokens = highlighter?.highlight(storage.mutableString, range: NSRange(location: start, length: end - start)).tokens ?? []
            let spans = tokens.map { Span(kind: $0.kind, location: $0.range.location - start, length: $0.range.length) }
            let previous = applied.object(forKey: fragment)
            if let previous, previous.generation == generation, previous.spans == spans { continue }
            applied.setObject(Applied(generation: generation, spans: spans), forKey: fragment)
            apply(spans, to: fragment, in: manager)
            redraw = redraw || previous != nil
        }
        // A new fragment draws after this layout anyway.
        if redraw { redisplay() }
    }

    private func apply(_ spans: [Span], to fragment: NSTextLayoutFragment, in manager: NSTextLayoutManager) {
        guard let content = manager.textContentManager else { return }
        let range = fragment.rangeInElement
        manager.removeRenderingAttribute(.foregroundColor, for: range)
        for span in spans {
            guard let a = content.location(range.location, offsetBy: span.location),
                  let b = content.location(a, offsetBy: span.length),
                  let textRange = NSTextRange(location: a, end: b) else { continue }
            manager.addRenderingAttribute(.foregroundColor, value: palette[span.kind] ?? span.kind.defaultColor, for: textRange)
        }
    }
}

extension SyntaxKind {
    /// Dynamic system colors, so a light/dark switch recolors without rescanning.
    /// Used when the active theme has no matching color.
    public var defaultColor: SyntaxColor {
        switch root {
        case .comment: .paneSecondaryLabel
        case .string: .systemRed
        case .keyword: .systemPurple
        case .number: .systemBlue
        case .type: .systemTeal
        case .attribute: .systemOrange
        case .diffInserted: .systemGreen
        case .diffDeleted: .systemRed
        default: .plainCode
        }
    }
}
