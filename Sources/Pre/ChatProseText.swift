import AppKit
import EditorCore
import SwiftUI

/// One piece of a reply's selectable prose: a Markdown text block or a display equation.
enum ChatProseItem: Equatable {
    case block(ChatMarkdownBlock)
    case math(String)
}

/// A run of an assistant reply's paragraphs, headings, list items and display equations. It
/// typesets the equations with KaTeX and shows them in one `ChatProseText`.
struct ChatProseRun: View {
    let items: [ChatProseItem]
    @Environment(\.colorScheme) private var colorScheme
    @StateObject private var math = MathImages()

    private var keys: [KaTeXRenderer.Key] {
        items.compactMap { if case .math(let latex) = $0 { .init(latex: latex, dark: colorScheme == .dark) } else { nil } }
    }

    var body: some View {
        let images = Dictionary(keys.compactMap { key in
            (math.images[key] ?? KaTeXRenderer.shared.cached(key) ?? nil).map { (key.latex, $0) }
        }, uniquingKeysWith: { first, _ in first })
        ChatProseText(items: items, images: images)
            .task(id: keys) {
                for key in keys where math.images[key] == nil && KaTeXRenderer.shared.cached(key) == nil {
                    if let image = await KaTeXRenderer.shared.render(key) { math.images[key] = image }
                }
            }
    }

    private final class MathImages: ObservableObject {
        @Published var images: [KaTeXRenderer.Key: NSImage] = [:]
    }
}

/// Consecutive prose of an assistant reply in one read-only text view, so a selection can run
/// across paragraphs, lists and equations. SwiftUI's `.textSelection` selects within a single
/// `Text` only. Display equations are KaTeX images (`images`, by LaTeX) shown as attachments,
/// scaled down to fit the width; until an image is ready, and for LaTeX KaTeX rejects, the
/// equation shows as converted text. Copying an equation gives its LaTeX.
struct ChatProseText: NSViewRepresentable {
    let items: [ChatProseItem]
    let images: [String: NSImage]
    @Environment(\.isOccludedByPopup) private var isOccluded
    @Environment(\.chatFindHighlight) private var findHighlight
    @Environment(\.chatReplyMarkdown) private var replyMarkdown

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
        view.delegate = context.coordinator
        return view
    }

    func updateNSView(_ view: ProseTextView, context: Context) {
        view.isOccludedByPopup = isOccluded
        view.replyMarkdown = replyMarkdown
        context.coordinator.openURL = context.environment.openURL
        let shown = Shown(items: items, images: images.mapValues(ObjectIdentifier.init))
        if context.coordinator.shown != shown {
            context.coordinator.shown = shown
            context.coordinator.highlighted = nil
            view.textStorage?.setAttributedString(Self.appKitString(items, images: images))
            view.fittedWidth = nil
            view.invalidateIntrinsicContentSize()
        }
        if context.coordinator.highlighted != findHighlight {
            context.coordinator.highlighted = findHighlight
            view.highlight(findHighlight)
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView view: ProseTextView, context: Context) -> CGSize? {
        guard let container = view.textContainer, let layout = view.layoutManager else { return nil }
        let proposed = proposal.width.flatMap { $0.isFinite ? $0 : nil }
        view.fitAttachments(to: proposed)
        let size = NSSize(width: proposed ?? .greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        // Every reply is measured on each layout pass, so only a new width should invalidate layout.
        if container.containerSize != size { container.containerSize = size }
        layout.ensureLayout(for: container)
        let used = layout.usedRect(for: container)
        return CGSize(width: proposed ?? ceil(used.width), height: ceil(used.height))
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    struct Shown: Equatable {
        let items: [ChatProseItem]
        let images: [String: ObjectIdentifier]
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var shown: Shown?
        /// Link clicks go through SwiftUI's `openURL`, so a chat can open file links in Pre.
        var openURL: OpenURLAction?

        func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
            let url = (link as? URL) ?? (link as? String).flatMap { URL(string: $0) }
            guard let url, let openURL else { return false }
            openURL(url)
            return true
        }

        /// The Find in Chat query last highlighted.
        var highlighted: ChatFindHighlight??
    }

    final class ProseTextView: NSTextView, PopupOccludableView {
        var isOccludedByPopup = false
        /// The whole reply's Markdown source, for Copy Reply as Markdown.
        var replyMarkdown: String?
        /// The width the equation attachments were last scaled for.
        var fittedWidth: CGFloat?

        /// Marks each occurrence of the Find in Chat query, without changing the text.
        func highlight(_ highlight: ChatFindHighlight?) {
            guard let layout = layoutManager else { return }
            let all = NSRange(location: 0, length: string.utf16.count)
            layout.removeTemporaryAttribute(.backgroundColor, forCharacterRange: all)
            for range in highlight?.ranges(in: string) ?? [] {
                layout.addTemporaryAttribute(.backgroundColor, value: NSColor.findHighlightColor.withAlphaComponent(0.55),
                                             forCharacterRange: range)
            }
        }

        /// Scales equation images wider than `width` down to fit it.
        func fitAttachments(to width: CGFloat?) {
            guard fittedWidth != width, let storage = textStorage else { return }
            fittedWidth = width
            storage.enumerateAttribute(.attachment, in: NSRange(location: 0, length: storage.length)) { value, range, _ in
                guard let attachment = value as? NSTextAttachment, let size = attachment.image?.size,
                      size.width > 0 else { return }
                let scale = width.map { min(1, $0 / size.width) } ?? 1
                attachment.bounds = CGRect(x: 0, y: 0, width: size.width * scale, height: size.height * scale)
                layoutManager?.invalidateLayout(forCharacterRange: range, actualCharacterRange: nil)
            }
        }

        /// Copies plain text, with each equation as its LaTeX, and rich text without the pane's
        /// colors (white in Dark Mode).
        override func copy(_ sender: Any?) {
            guard let storage = textStorage else { return }
            let text = selectedRanges.map { value -> String in
                var piece = ""
                var lastLatex: String?
                storage.enumerateAttribute(ChatProseText.latex, in: value.rangeValue) { latex, range, _ in
                    if let latex = latex as? String {
                        if latex != lastLatex { piece += "$$\(latex)$$" }
                        lastLatex = latex
                    } else {
                        piece += (storage.string as NSString).substring(with: range)
                        lastLatex = nil
                    }
                }
                return piece
            }.joined(separator: "\n")
            guard !text.isEmpty else { return }
            NSPasteboard.general.clearContents()
            if let rtf = RichTextCopy.rtf(richSelection(in: storage)) {
                NSPasteboard.general.setData(rtf, forType: .rtf)
            }
            NSPasteboard.general.setString(text, forType: .string)
        }

        /// The selection with real lists, and text in place of equation and checkbox images.
        private func richSelection(in storage: NSTextStorage) -> NSAttributedString {
            let string = storage.string as NSString
            let result = NSMutableAttributedString()
            var lists: [NSTextList] = []
            for selection in selectedRanges.map(\.rangeValue) where selection.length > 0 {
                if result.length > 0 { result.append(NSAttributedString(string: "\n")) }
                string.enumerateSubstrings(in: selection, options: [.byParagraphs, .substringNotRequired]) { _, range, enclosing, _ in
                    let piece = NSMutableAttributedString()
                    var includesMarker = false
                    var lastLatex: String?
                    storage.enumerateAttributes(in: range) { attributes, run, _ in
                        if attributes[ChatProseText.listMarker] != nil {
                            includesMarker = true
                        } else if let latex = attributes[ChatProseText.latex] as? String {
                            if latex != lastLatex {
                                piece.append(NSAttributedString(string: "$$\(latex.replacingOccurrences(of: "\n", with: " "))$$",
                                                                attributes: [.font: ChatProseText.bodyFont]))
                            }
                            lastLatex = latex
                        } else {
                            piece.append(storage.attributedSubstring(from: run))
                            lastLatex = nil
                        }
                    }
                    // Part of a single item is just text; items copied whole or together are a list.
                    if range.length > 0,
                       let item = storage.attribute(ChatProseText.listItem, at: range.location, effectiveRange: nil) as? ListItem,
                       includesMarker || selection.length > range.length {
                        lists = Array(lists.prefix(item.depth))
                        if lists.count == item.depth, lists.last?.isOrdered != item.isOrdered { lists.removeLast() }
                        while lists.count < item.depth {
                            let list = NSTextList(markerFormat: item.isOrdered ? NSTextList.MarkerFormat(rawValue: "{decimal}.") : .disc, options: 0)
                            if let number = item.number { list.startingItemNumber = number }
                            lists.append(list)
                        }
                        let style = NSMutableParagraphStyle()
                        let indent = CGFloat(item.depth) * 36
                        style.textLists = lists
                        style.headIndent = indent
                        style.tabStops = [NSTextTab(textAlignment: .left, location: indent - 25),
                                          NSTextTab(textAlignment: .left, location: indent)]
                        let marker = item.number.map { "\($0)." } ?? "•"
                        let box = item.checked.map { $0 ? "☑ " : "☐ " } ?? ""
                        piece.insert(NSAttributedString(string: "\t\(marker)\t\(box)", attributes: [.font: ChatProseText.bodyFont]), at: 0)
                        piece.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: piece.length))
                    } else {
                        lists = []
                    }
                    if NSMaxRange(enclosing) > NSMaxRange(range) {
                        let style = piece.length > 0 ? piece.attribute(.paragraphStyle, at: piece.length - 1, effectiveRange: nil) : nil
                        piece.append(NSAttributedString(string: "\n", attributes: style.map { [.paragraphStyle: $0] } ?? [:]))
                    }
                    result.append(piece)
                }
            }
            return result
        }

        /// Adds Copy Reply as Markdown, and Copy LaTeX when right-clicking an equation.
        override func menu(for event: NSEvent) -> NSMenu? {
            let menu = super.menu(for: event) ?? NSMenu()
            if replyMarkdown != nil {
                let item = NSMenuItem(title: "Copy Reply as Markdown", action: #selector(copyReplyMarkdown(_:)), keyEquivalent: "")
                item.target = self
                menu.insertItem(item, at: 0)
                menu.insertItem(.separator(), at: 1)
            }
            let index = characterIndexForInsertion(at: convert(event.locationInWindow, from: nil))
            guard let storage = textStorage, storage.length > 0 else { return menu }
            let latex = [index, index - 1].lazy.filter { $0 >= 0 && $0 < storage.length }
                .compactMap { storage.attribute(ChatProseText.latex, at: $0, effectiveRange: nil) as? String }.first
            guard let latex else { return menu }
            let item = NSMenuItem(title: "Copy LaTeX", action: #selector(copyLatex(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = latex
            menu.insertItem(item, at: 0)
            if replyMarkdown == nil { menu.insertItem(.separator(), at: 1) }
            return menu
        }

        @objc private func copyReplyMarkdown(_ sender: NSMenuItem) {
            guard let replyMarkdown else { return }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(replyMarkdown, forType: .string)
        }

        @objc private func copyLatex(_ sender: NSMenuItem) {
            guard let latex = sender.representedObject as? String else { return }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(latex, forType: .string)
        }

        // Views floating over the transcript (the Jump to Latest button) don't set a cursor of
        // their own, so the I-beam would show through them; keep the arrow there instead.
        override func cursorUpdate(with event: NSEvent) {
            if isCovered(at: event.locationInWindow) { NSCursor.arrow.set() } else { super.cursorUpdate(with: event) }
        }

        override func mouseMoved(with event: NSEvent) {
            if isCovered(at: event.locationInWindow) { NSCursor.arrow.set() } else { super.mouseMoved(with: event) }
        }

        private func isCovered(at windowPoint: NSPoint) -> Bool {
            guard let frame = window?.contentView?.superview,
                  let hit = frame.hitTest(frame.convert(windowPoint, from: nil)) else { return false }
            return !hit.isDescendant(of: self)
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
    /// Marks a display equation (image or text fallback) with its LaTeX source.
    fileprivate static let latex = NSAttributedString.Key("PreChatLaTeX")
    /// Marks a list item's paragraph (`ListItem`), and the bullet, number or checkbox that starts it.
    fileprivate static let listItem = NSAttributedString.Key("PreChatListItem")
    fileprivate static let listMarker = NSAttributedString.Key("PreChatListMarker")

    fileprivate final class ListItem: NSObject {
        let depth: Int
        /// The item's number in a numbered list.
        let number: Int?
        let checked: Bool?
        var isOrdered: Bool { number != nil }

        init(depth: Int, number: Int?, checked: Bool?) {
            self.depth = max(depth, 1)
            self.number = number
            self.checked = checked
        }
    }

    fileprivate static let quoteIndent: CGFloat = 13
    private static let listIndent: CGFloat = 18
    private static let markerWidth: CGFloat = 20
    private static let blockSpacing: CGFloat = 6
    private static let mathSize: CGFloat = NSFont.systemFontSize + 3

    private static func appKitString(_ items: [ChatProseItem], images: [String: NSImage]) -> NSAttributedString {
        let result = NSMutableAttributedString()
        for (index, item) in items.enumerated() {
            let paragraph = NSMutableParagraphStyle()
            paragraph.paragraphSpacing = blockSpacing
            var quote = 0
            let piece = NSMutableAttributedString()
            switch item {
            case .math(let latex):
                paragraph.alignment = .center
                paragraph.paragraphSpacing = blockSpacing + 4
                if index > 0 { paragraph.paragraphSpacingBefore = 4 }
                if let image = images[latex] {
                    let attachment = NSTextAttachment()
                    attachment.image = image
                    attachment.bounds = CGRect(origin: .zero, size: image.size)
                    piece.append(NSAttributedString(attachment: attachment))
                } else {
                    piece.append(inline(ChatMath.attributed(latex), base: .systemFont(ofSize: mathSize)))
                }
                piece.addAttribute(latexKey, value: latex, range: NSRange(location: 0, length: piece.length))
            case .block(.paragraph(let text, let quoteDepth)):
                quote = quoteDepth
                paragraph.firstLineHeadIndent = CGFloat(quoteDepth) * quoteIndent
                paragraph.headIndent = CGFloat(quoteDepth) * quoteIndent
                piece.append(inline(text, base: bodyFont))
            case .block(.heading(let text, let level)):
                if index > 0 { paragraph.paragraphSpacingBefore = blockSpacing }
                piece.append(inline(text, base: headingFont(level)))
            case .block(.listItem(let text, let marker, let checked, let depth, let quoteDepth)):
                quote = quoteDepth
                let start = CGFloat(quoteDepth) * quoteIndent + CGFloat(max(depth - 1, 0)) * listIndent
                let orderedCheckbox = checked != nil && marker != nil && marker != "•"
                let effectiveMarkerWidth = orderedCheckbox ? markerWidth + 14 : markerWidth
                paragraph.firstLineHeadIndent = start
                paragraph.headIndent = start + effectiveMarkerWidth
                paragraph.tabStops = [NSTextTab(textAlignment: .left, location: start + effectiveMarkerWidth)]
                if let checked {
                    if let marker, marker != "•" {
                        piece.append(NSAttributedString(string: marker + " ", attributes: [
                            .font: NSFont.monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular),
                            .foregroundColor: NSColor.paneSecondaryLabel,
                        ]))
                    }
                    piece.append(checkboxMarker(checked: checked))
                    piece.append(NSAttributedString(string: "\t", attributes: [.font: bodyFont]))
                } else if let marker {
                    piece.append(NSAttributedString(string: marker + "\t", attributes: [
                        .font: NSFont.monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular),
                        .foregroundColor: NSColor.paneSecondaryLabel,
                    ]))
                } else {
                    paragraph.firstLineHeadIndent = start + effectiveMarkerWidth
                }
                if marker != nil {
                    piece.addAttribute(listMarker, value: true, range: NSRange(location: 0, length: piece.length))
                }
                piece.append(inline(text, base: bodyFont))
                if let marker {
                    let number = marker == "•" ? nil : Int(marker.dropLast())
                    piece.addAttribute(listItem, value: ListItem(depth: depth, number: number, checked: checked),
                                       range: NSRange(location: 0, length: piece.length))
                }
            case .block(.table), .block(.code), .block(.rule):
                continue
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

    private static func checkboxMarker(checked: Bool) -> NSAttributedString {
        let name = checked ? "checkmark.square.fill" : "square"
        let label = checked ? "Checked" : "Unchecked"
        let color: NSColor = checked ? .controlAccentColor : .paneSecondaryLabel
        if let symbol = NSImage(systemSymbolName: name, accessibilityDescription: label)?
            .withSymbolConfiguration(.init(pointSize: bodyFont.pointSize, weight: .regular)) {
            symbol.isTemplate = true
            let attachment = NSTextAttachment()
            attachment.image = symbol
            let yOffset = round((bodyFont.capHeight - symbol.size.height) / 2)
            attachment.bounds = CGRect(x: 0, y: yOffset, width: symbol.size.width, height: symbol.size.height)
            let result = NSMutableAttributedString(attachment: attachment)
            result.addAttribute(.foregroundColor, value: color, range: NSRange(location: 0, length: result.length))
            return result
        }
        return NSAttributedString(string: checked ? "☑" : "☐", attributes: [
            .font: bodyFont,
            .foregroundColor: color,
        ])
    }

    private static var latexKey: NSAttributedString.Key { latex }

    fileprivate static var bodyFont: NSFont { .systemFont(ofSize: NSFont.systemFontSize) }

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

private struct ChatReplyMarkdownKey: EnvironmentKey {
    static let defaultValue: String? = nil
}

extension EnvironmentValues {
    /// The Markdown source of the reply a view belongs to.
    var chatReplyMarkdown: String? {
        get { self[ChatReplyMarkdownKey.self] }
        set { self[ChatReplyMarkdownKey.self] = newValue }
    }
}
