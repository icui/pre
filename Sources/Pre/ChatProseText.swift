import AppKit
import EditorCore
import SwiftUI

/// Consecutive paragraphs, headings and list items of an assistant reply in one read-only text
/// view, so a selection can run across them. SwiftUI's `.textSelection` selects within a single
/// `Text` only, which limited selection to one paragraph.
struct ChatProseText: NSViewRepresentable {
    let blocks: [ChatMarkdownBlock]
    @Environment(\.isOccludedByPopup) private var isOccluded

    func makeNSView(context: Context) -> ProseTextView {
        let view = ProseTextView(usingTextLayoutManager: false)
        view.isEditable = false
        view.isSelectable = true
        view.isRichText = true
        view.drawsBackground = false
        view.textContainerInset = .zero
        view.textContainer?.lineFragmentPadding = 0
        view.textContainer?.widthTracksTextView = true
        view.isVerticallyResizable = false
        view.isHorizontallyResizable = false
        view.linkTextAttributes = [.foregroundColor: NSColor.linkColor, .cursor: NSCursor.pointingHand]
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return view
    }

    func updateNSView(_ view: ProseTextView, context: Context) {
        view.isOccludedByPopup = isOccluded
        guard context.coordinator.shown != blocks else { return }
        context.coordinator.shown = blocks
        view.textStorage?.setAttributedString(Self.appKitString(blocks))
        view.invalidateIntrinsicContentSize()
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView view: ProseTextView, context: Context) -> CGSize? {
        guard let container = view.textContainer, let layout = view.layoutManager else { return nil }
        let proposed = proposal.width.flatMap { $0.isFinite ? $0 : nil }
        container.containerSize = NSSize(width: proposed ?? .greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        layout.ensureLayout(for: container)
        let used = layout.usedRect(for: container)
        return CGSize(width: proposed ?? ceil(used.width), height: ceil(used.height))
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator {
        var shown: [ChatMarkdownBlock]?
    }

    final class ProseTextView: NSTextView, PopupOccludableView {
        var isOccludedByPopup = false

        /// Copies plain text: rich text would carry the pane's text colours (white in Dark Mode)
        /// into other apps.
        override func copy(_ sender: Any?) {
            let text = selectedRanges.map { (string as NSString).substring(with: $0.rangeValue) }.joined(separator: "\n")
            guard !text.isEmpty else { return }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
        }

        /// Typing goes to the window's input box, as it does elsewhere.
        override func keyDown(with event: NSEvent) {
            if !event.forwardToUnifiedInput() { super.keyDown(with: event) }
        }

        /// Draws the bars beside block quotes.
        override func drawBackground(in rect: NSRect) {
            super.drawBackground(in: rect)
            guard let storage = textStorage, let layout = layoutManager, let container = textContainer else { return }
            NSColor.separatorColor.setFill()
            storage.enumerateAttribute(ChatProseText.quoteDepth, in: NSRange(location: 0, length: storage.length)) { value, range, _ in
                guard let depth = value as? Int, depth > 0 else { return }
                let glyphs = layout.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
                let bounds = layout.boundingRect(forGlyphRange: glyphs, in: container)
                for level in 0..<depth {
                    let bar = NSRect(x: CGFloat(level) * ChatProseText.quoteIndent, y: bounds.minY,
                                     width: 3, height: bounds.height)
                    NSBezierPath(roundedRect: bar, xRadius: 1, yRadius: 1).fill()
                }
            }
        }
    }

    // MARK: - Attributed text

    fileprivate static let quoteDepth = NSAttributedString.Key("PreChatQuoteDepth")
    fileprivate static let quoteIndent: CGFloat = 13
    private static let listIndent: CGFloat = 18
    private static let markerWidth: CGFloat = 20
    private static let blockSpacing: CGFloat = 6

    private static func appKitString(_ blocks: [ChatMarkdownBlock]) -> NSAttributedString {
        let result = NSMutableAttributedString()
        for (index, block) in blocks.enumerated() {
            let paragraph = NSMutableParagraphStyle()
            paragraph.paragraphSpacing = blockSpacing
            var quote = 0
            let piece = NSMutableAttributedString()
            switch block {
            case let .paragraph(text, quoteDepth):
                quote = quoteDepth
                piece.append(inline(text, base: bodyFont))
            case let .heading(text, level):
                if index > 0 { paragraph.paragraphSpacingBefore = blockSpacing }
                piece.append(inline(text, base: headingFont(level)))
            case let .listItem(text, marker, depth, quoteDepth):
                quote = quoteDepth
                let start = CGFloat(quoteDepth) * quoteIndent + CGFloat(max(depth - 1, 0)) * listIndent
                paragraph.firstLineHeadIndent = start
                paragraph.headIndent = start + markerWidth
                paragraph.tabStops = [NSTextTab(textAlignment: .left, location: start + markerWidth)]
                if let marker {
                    piece.append(NSAttributedString(string: marker + "\t", attributes: [
                        .font: NSFont.monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular),
                        .foregroundColor: NSColor.paneSecondaryLabel,
                    ]))
                } else {
                    paragraph.firstLineHeadIndent = start + markerWidth
                }
                piece.append(inline(text, base: bodyFont))
            case .table, .code, .rule:
                continue
            }
            if quote > 0, case .paragraph = block {
                paragraph.firstLineHeadIndent = CGFloat(quote) * quoteIndent
                paragraph.headIndent = CGFloat(quote) * quoteIndent
            }
            if result.length > 0 { result.append(NSAttributedString(string: "\n")) }
            let range = NSRange(location: 0, length: piece.length)
            piece.addAttribute(.paragraphStyle, value: paragraph, range: range)
            if quote > 0 {
                piece.addAttribute(quoteDepth, value: quote, range: range)
                piece.addAttribute(.foregroundColor, value: NSColor.paneSecondaryLabel, range: range)
            }
            result.append(piece)
        }
        // Spreads each paragraph's style over the newline that ends it.
        result.fixAttributes(in: NSRange(location: 0, length: result.length))
        return result
    }

    private static var bodyFont: NSFont { .systemFont(ofSize: NSFont.systemFontSize) }

    private static func headingFont(_ level: Int) -> NSFont {
        let style: NSFont.TextStyle = level == 1 ? .title2 : level == 2 ? .title3 : .headline
        return font(NSFont.preferredFont(forTextStyle: style), bold: true, italic: false)
    }

    /// Converts inline Markdown (emphasis, code, links, strikethrough) and converted math to
    /// AppKit attributes on top of `base`.
    private static func inline(_ text: AttributedString, base: NSFont) -> NSAttributedString {
        let result = NSMutableAttributedString()
        let baseBold = base.fontDescriptor.symbolicTraits.contains(.bold)
        for run in text.runs {
            let intent = run.inlinePresentationIntent ?? []
            var bold = baseBold || intent.contains(.stronglyEmphasized)
            var italic = intent.contains(.emphasized)
            var mono = intent.contains(.code)
            var size = base.pointSize
            var offset: CGFloat = 0
            if let math = run[MathStyleAttribute.self] {
                bold = bold || math.bold
                italic = italic || math.italic
                mono = mono || math.raw
                for script in math.scripts {
                    offset += script == .superscript ? size * 0.38 : -size * 0.22
                    size = max(size * 0.72, base.pointSize * 0.5)
                }
            }
            var attributes: [NSAttributedString.Key: Any] = [
                .font: mono
                    ? NSFont.monospacedSystemFont(ofSize: size, weight: bold ? .bold : .regular)
                    : font(base.withSize(size), bold: bold, italic: italic),
                .foregroundColor: NSColor.paneLabel,
            ]
            if offset != 0 { attributes[.baselineOffset] = offset }
            if intent.contains(.strikethrough) { attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
            if let link = run.link { attributes[.link] = link }
            result.append(NSAttributedString(string: String(text[run.range].characters), attributes: attributes))
        }
        return result
    }

    private static func font(_ font: NSFont, bold: Bool, italic: Bool) -> NSFont {
        var traits = font.fontDescriptor.symbolicTraits
        if bold { traits.insert(.bold) }
        if italic { traits.insert(.italic) }
        return NSFont(descriptor: font.fontDescriptor.withSymbolicTraits(traits), size: font.pointSize) ?? font
    }
}
