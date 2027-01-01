import AppKit
import EditorCore
import PreWorkspaceUI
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
        let view = ProseTextView(usingTextLayoutManager: true)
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
        let proposed = proposal.width.flatMap { $0.isFinite ? $0 : nil }
        view.fitAttachments(to: proposed)
        guard let used = view.usedSize(width: proposed ?? .greatestFiniteMagnitude) else { return nil }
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
            setBackgroundHighlights(highlight?.ranges(in: string) ?? [],
                                    color: NSColor.findHighlightColor.withAlphaComponent(0.55))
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
                if let manager = textLayoutManager, let textRange = manager.textRange(for: range) {
                    manager.invalidateLayout(for: textRange)
                }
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
            guard let storage = textStorage, let manager = textLayoutManager else { return }
            NSColor.separatorColor.setFill()
            let origin = textContainerOrigin
            storage.enumerateAttribute(ChatProseText.quoteDepth, in: NSRange(location: 0, length: storage.length)) { value, range, _ in
                guard let depth = value as? Int, depth > 0, let lines = manager.lineBounds(for: range) else { return }
                let bounds = lines.offsetBy(dx: origin.x, dy: origin.y)
                guard bounds.intersects(rect) else { return }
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
    fileprivate static func inline(_ text: AttributedString, base: NSFont) -> NSAttributedString {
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

// MARK: - Selectable and copyable chat tables

/// Copies a whole chat table (or a multi-cell selection from one) as Markdown plain text,
/// HTML `<table>`, and portable RTF table.
@MainActor
enum ChatTableCopy {
    static func copy(header: [AttributedString], rows: [[AttributedString]]) {
        let allRows: [(cells: [AttributedString], isHeader: Bool)] =
            (header.isEmpty ? [] : [(header, true)]) + rows.map { ($0, false) }
        let columns = allRows.map(\.cells.count).max() ?? 0
        guard columns > 0 else { return }
        let grid: [[NSAttributedString]] = allRows.map { row in
            let base = row.isHeader ? NSFont.boldSystemFont(ofSize: NSFont.systemFontSize) : ChatProseText.bodyFont
            return (0..<columns).map { col in
                col < row.cells.count ? ChatProseText.inline(row.cells[col], base: base) : NSAttributedString()
            }
        }
        let markdown = ChatMarkdownBlock.markdownTable(header: header, rows: rows)
        write(grid: grid, firstRowIsHeader: !header.isEmpty, plainText: markdown)
    }

    static func write(grid: [[NSAttributedString]], firstRowIsHeader: Bool, plainText: String) {
        guard !plainText.isEmpty else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(htmlTable(grid: grid, firstRowIsHeader: firstRowIsHeader), forType: .html)
        if let rtf = RichTextCopy.rtf(rtfTable(grid: grid, firstRowIsHeader: firstRowIsHeader)) {
            pasteboard.setData(rtf, forType: .rtf)
        }
        pasteboard.setString(plainText, forType: .string)
    }

    static func htmlTable(grid: [[NSAttributedString]], firstRowIsHeader: Bool) -> String {
        func rowHTML(_ cells: [NSAttributedString], tag: String) -> String {
            "<tr>" + cells.map { "<\(tag)>\(htmlInline($0))</\(tag)>" }.joined() + "</tr>"
        }
        var out = "<table>"
        if firstRowIsHeader, let head = grid.first {
            out += "<thead>" + rowHTML(head, tag: "th") + "</thead>"
            if grid.count > 1 {
                out += "<tbody>" + grid.dropFirst().map { rowHTML($0, tag: "td") }.joined() + "</tbody>"
            }
        } else {
            out += "<tbody>" + grid.map { rowHTML($0, tag: "td") }.joined() + "</tbody>"
        }
        out += "</table>"
        return out
    }

    static func rtfTable(grid: [[NSAttributedString]], firstRowIsHeader: Bool) -> NSAttributedString {
        let columns = grid.map(\.count).max() ?? 0
        guard columns > 0 else { return NSAttributedString() }
        let table = NSTextTable()
        table.numberOfColumns = columns
        table.collapsesBorders = true
        table.hidesEmptyCells = false
        let borderColor = NSColor(white: 0.78, alpha: 1)
        let result = NSMutableAttributedString()
        for (rowIndex, cells) in grid.enumerated() {
            let isHeader = firstRowIsHeader && rowIndex == 0
            for col in 0..<columns {
                let block = NSTextTableBlock(table: table, startingRow: rowIndex, rowSpan: 1, startingColumn: col, columnSpan: 1)
                block.setWidth(4, type: .absoluteValueType, for: .padding)
                block.setWidth(0.5, type: .absoluteValueType, for: .border)
                block.setBorderColor(borderColor)
                let style = NSMutableParagraphStyle()
                style.textBlocks = [block]
                let cell = col < cells.count ? NSMutableAttributedString(attributedString: cells[col]) : NSMutableAttributedString()
                let baseFont = isHeader ? NSFont.boldSystemFont(ofSize: NSFont.systemFontSize) : ChatProseText.bodyFont
                cell.append(NSAttributedString(string: "\n", attributes: [.font: baseFont]))
                cell.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: cell.length))
                result.append(cell)
            }
        }
        return result
    }

    static func markdownInline(_ text: NSAttributedString, ignoreBold: Bool = false) -> String {
        var result = ""
        let ns = text.string as NSString
        text.enumerateAttributes(in: NSRange(location: 0, length: text.length)) { attributes, range, _ in
            var piece = ns.substring(with: range)
            guard !piece.isEmpty else { return }
            let font = attributes[.font] as? NSFont
            let traits = font?.fontDescriptor.symbolicTraits ?? []
            let mono = traits.contains(.monoSpace) || font?.isFixedPitch == true
            let bold = !ignoreBold && traits.contains(.bold)
            let italic = traits.contains(.italic)
            let strike = (attributes[.strikethroughStyle] as? Int ?? 0) != 0
            if mono {
                let fence = piece.contains("`") ? "``" : "`"
                let pad = piece.hasPrefix("`") || piece.hasSuffix("`") ? " " : ""
                piece = "\(fence)\(pad)\(piece)\(pad)\(fence)"
            } else {
                if bold { piece = "**\(piece)**" }
                if italic { piece = "*\(piece)*" }
                if strike { piece = "~~\(piece)~~" }
            }
            if let url = portableURL(attributes[.link]) {
                piece = "[\(piece)](\(url.absoluteString))"
            }
            result += piece
        }
        return result
    }

    private static func htmlInline(_ text: NSAttributedString) -> String {
        var result = ""
        let ns = text.string as NSString
        text.enumerateAttributes(in: NSRange(location: 0, length: text.length)) { attributes, range, _ in
            let raw = ns.substring(with: range)
            guard !raw.isEmpty else { return }
            var piece = escapeHTML(raw)
            let font = attributes[.font] as? NSFont
            let traits = font?.fontDescriptor.symbolicTraits ?? []
            let mono = traits.contains(.monoSpace) || font?.isFixedPitch == true
            if mono {
                piece = "<code>\(piece)</code>"
            } else {
                if traits.contains(.bold) { piece = "<strong>\(piece)</strong>" }
                if traits.contains(.italic) { piece = "<em>\(piece)</em>" }
                if (attributes[.strikethroughStyle] as? Int ?? 0) != 0 { piece = "<s>\(piece)</s>" }
            }
            if let url = portableURL(attributes[.link]) {
                piece = "<a href=\"\(escapeHTML(url.absoluteString))\">\(piece)</a>"
            }
            result += piece
        }
        return result
    }

    private static func portableURL(_ value: Any?) -> URL? {
        let url = (value as? URL) ?? (value as? String).flatMap(URL.init(string:))
        guard let url, ["http", "https", "mailto"].contains(url.scheme?.lowercased() ?? "") else { return nil }
        return url
    }

    private static func escapeHTML(_ string: String) -> String {
        string
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }
}

/// A Markdown table rendered in a single read-only `NSTextView` (columns on tab stops), so the user
/// can drag-select across cells and rows and copy any part (or the whole table) as Markdown, HTML,
/// and rich text.
struct ChatTableText: NSViewRepresentable {
    let header: [AttributedString]
    let rows: [[AttributedString]]
    @Environment(\.isOccludedByPopup) private var isOccluded
    @Environment(\.chatFindHighlight) private var findHighlight
    @Environment(\.chatReplyMarkdown) private var replyMarkdown
    @Environment(\.colorScheme) private var colorScheme

    func makeNSView(context: Context) -> TableTextView {
        let view = TableTextView(usingTextLayoutManager: true)
        view.isEditable = false
        view.isSelectable = true
        view.isRichText = true
        view.drawsBackground = false
        view.textContainerInset = .zero
        view.textContainer?.lineFragmentPadding = 0
        view.textContainer?.widthTracksTextView = false
        view.isVerticallyResizable = false
        view.isHorizontallyResizable = false
        view.linkTextAttributes = [.foregroundColor: NSColor.linkColor, .cursor: NSCursor.pointingHand]
        view.delegate = context.coordinator
        return view
    }

    func updateNSView(_ view: TableTextView, context: Context) {
        view.isOccludedByPopup = isOccluded
        view.replyMarkdown = replyMarkdown
        view.tableHeader = header
        view.tableRows = rows
        context.coordinator.openURL = context.environment.openURL
        let shown = Shown(header: header, rows: rows, dark: colorScheme == .dark)
        if context.coordinator.shown != shown {
            context.coordinator.shown = shown
            context.coordinator.highlighted = nil
            let (attributed, width, headerLine, cells) = Self.appKitTable(header: header, rows: rows)
            view.tableWidth = width
            view.headerLine = headerLine
            view.cellTexts = cells
            view.textStorage?.setAttributedString(attributed)
            view.invalidateIntrinsicContentSize()
        }
        if context.coordinator.highlighted != findHighlight {
            context.coordinator.highlighted = findHighlight
            view.highlight(findHighlight)
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView view: TableTextView, context: Context) -> CGSize? {
        let width = max(1, view.tableWidth)
        guard let used = view.usedSize(width: width) else { return nil }
        return CGSize(width: ceil(max(width, used.width)), height: ceil(used.height))
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    struct Shown: Equatable {
        let header: [AttributedString]
        let rows: [[AttributedString]]
        let dark: Bool
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var shown: Shown?
        var openURL: OpenURLAction?
        var highlighted: ChatFindHighlight??

        func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
            let url = (link as? URL) ?? (link as? String).flatMap { URL(string: $0) }
            guard let url, let openURL else { return false }
            openURL(url)
            return true
        }
    }

    fileprivate static let cellKey = NSAttributedString.Key("PreChatTableCell")
    private static let columnGap: CGFloat = 14

    fileprivate final class CellCoord: NSObject {
        let row: Int
        let col: Int
        let isHeader: Bool

        init(row: Int, col: Int, isHeader: Bool) {
            self.row = row
            self.col = col
            self.isHeader = isHeader
        }
    }

    private struct CellIndex: Hashable {
        let row: Int
        let col: Int
    }

    final class TableTextView: NSTextView, PopupOccludableView {
        var isOccludedByPopup = false
        var replyMarkdown: String?
        var tableHeader: [AttributedString] = []
        var tableRows: [[AttributedString]] = []
        var tableWidth: CGFloat = 1
        /// Where the header's last line starts; a separator is drawn below it.
        var headerLine: Int?
        var cellTexts: [CellText] = []

        override func drawBackground(in rect: NSRect) {
            super.drawBackground(in: rect)
            guard let headerLine, let lines = textLayoutManager?.lineBounds(for: NSRange(location: headerLine, length: 0)) else { return }
            NSColor.separatorColor.setFill()
            NSRect(x: textContainerOrigin.x, y: textContainerOrigin.y + lines.maxY + ChatTableText.headerGap,
                   width: tableWidth, height: 1).fill()
        }

        func highlight(_ highlight: ChatFindHighlight?) {
            // Each cell is searched whole, then matches are mapped onto its wrapped pieces.
            var ranges: [NSRange] = []
            for cell in highlight == nil ? [] : cellTexts {
                for match in highlight?.ranges(in: cell.text) ?? [] {
                    var offset = 0
                    for piece in cell.pieces {
                        let lower = max(match.location, offset), upper = min(NSMaxRange(match), offset + piece.length)
                        if upper > lower { ranges.append(NSRange(location: piece.location + lower - offset, length: upper - lower)) }
                        offset += piece.length
                    }
                }
            }
            setBackgroundHighlights(ranges, color: NSColor.findHighlightColor.withAlphaComponent(0.55))
        }

        override func copy(_ sender: Any?) {
            guard let storage = textStorage else { return }
            var pieces: [CellIndex: NSMutableAttributedString] = [:]
            var headerRows: Set<Int> = []
            for selection in selectedRanges.map(\.rangeValue) where selection.length > 0 {
                storage.enumerateAttribute(ChatTableText.cellKey, in: selection) { value, range, _ in
                    guard let coord = value as? CellCoord else { return }
                    let piece = NSMutableAttributedString(attributedString: storage.attributedSubstring(from: range))
                    while piece.string.hasSuffix("\n") {
                        piece.deleteCharacters(in: NSRange(location: piece.length - 1, length: 1))
                    }
                    let key = CellIndex(row: coord.row, col: coord.col)
                    if coord.isHeader { headerRows.insert(coord.row) }
                    if let existing = pieces[key] {
                        existing.append(piece)
                    } else {
                        pieces[key] = piece
                    }
                }
            }
            guard !pieces.isEmpty else { return }

            // Drop trailing empty cell only if a single-cell selection dragged onto its newline
            // and barely touched the next cell's newline.
            let nonEmpty = pieces.filter { $0.value.length > 0 }
            let active = nonEmpty.count == 1 && pieces.count > 1 ? nonEmpty : pieces

            if active.count == 1, let only = active.values.first {
                guard only.length > 0 else { return }
                let clean = NSMutableAttributedString(attributedString: only)
                let all = NSRange(location: 0, length: clean.length)
                clean.removeAttribute(.paragraphStyle, range: all)
                clean.removeAttribute(ChatTableText.cellKey, range: all)
                let pasteboard = NSPasteboard.general
                pasteboard.clearContents()
                if let rtf = RichTextCopy.rtf(clean) {
                    pasteboard.setData(rtf, forType: .rtf)
                }
                pasteboard.setString(clean.string, forType: .string)
                return
            }

            let orderedRows = Array(Set(active.keys.map(\.row))).sorted()
            // Empty cells carry no `cellKey`, so fill the columns between the outermost ones.
            let cols = active.keys.map(\.col)
            let orderedCols = Array(cols.min()!...cols.max()!)
            let firstRowIsHeader = orderedRows.first.map { headerRows.contains($0) } ?? false
            let grid: [[NSAttributedString]] = orderedRows.map { r in
                orderedCols.map { c in
                    guard let cell = active[CellIndex(row: r, col: c)] else { return NSAttributedString() }
                    let clean = NSMutableAttributedString(attributedString: cell)
                    let all = NSRange(location: 0, length: clean.length)
                    clean.removeAttribute(.paragraphStyle, range: all)
                    clean.removeAttribute(ChatTableText.cellKey, range: all)
                    return clean
                }
            }
            let plainText: String
            if orderedRows.count == 1 {
                plainText = grid[0].map(\.string).joined(separator: "\t")
            } else {
                let mdRows = grid.enumerated().map { rowOffset, cells in
                    let isHeader = firstRowIsHeader && rowOffset == 0
                    return cells.map { ChatTableCopy.markdownInline($0, ignoreBold: isHeader) }
                }
                plainText = ChatMarkdownBlock.markdownTable(rows: mdRows)
            }
            ChatTableCopy.write(grid: grid, firstRowIsHeader: firstRowIsHeader, plainText: plainText)
        }

        override func menu(for event: NSEvent) -> NSMenu? {
            let menu = super.menu(for: event) ?? NSMenu()
            var insertAt = 0
            let copyTableItem = NSMenuItem(title: "Copy Table", action: #selector(copyTable(_:)), keyEquivalent: "")
            copyTableItem.target = self
            menu.insertItem(copyTableItem, at: insertAt)
            insertAt += 1
            if replyMarkdown != nil {
                let item = NSMenuItem(title: "Copy Reply as Markdown", action: #selector(copyReplyMarkdown(_:)), keyEquivalent: "")
                item.target = self
                menu.insertItem(item, at: insertAt)
                insertAt += 1
            }
            menu.insertItem(.separator(), at: insertAt)
            return menu
        }

        @objc private func copyTable(_ sender: NSMenuItem) {
            ChatTableCopy.copy(header: tableHeader, rows: tableRows)
        }

        @objc private func copyReplyMarkdown(_ sender: NSMenuItem) {
            guard let replyMarkdown else { return }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(replyMarkdown, forType: .string)
        }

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

        override func keyDown(with event: NSEvent) {
            if !event.forwardToUnifiedInput() { super.keyDown(with: event) }
        }
    }

    /// A cell's whole text and where its wrapped pieces are in the displayed string, so Find
    /// matches a phrase that wraps.
    struct CellText {
        var text = ""
        var pieces: [NSRange] = []
    }

    private static func appKitTable(header: [AttributedString], rows: [[AttributedString]]) -> (NSAttributedString, CGFloat, Int?, [CellText]) {
        let allRows: [(cells: [AttributedString], isHeader: Bool)] =
            (header.isEmpty ? [] : [(header, true)]) + rows.map { ($0, false) }
        let columnCount = allRows.map(\.cells.count).max() ?? 0
        guard columnCount > 0 else { return (NSAttributedString(), 1, nil, []) }

        var widths = Array(repeating: CGFloat(24), count: columnCount)
        for row in allRows {
            let font = NSFont.systemFont(ofSize: NSFont.systemFontSize, weight: row.isHeader ? .bold : .regular)
            for (col, cell) in row.cells.enumerated() {
                let measured = (String(cell.characters) as NSString).size(withAttributes: [.font: font]).width
                widths[col] = max(widths[col], min(280, ceil(measured) + 8))
            }
        }

        // TextKit 2 doesn't lay out `NSTextTable`, so each row is a run of lines with a tab stop
        // per column. Cells are wrapped here (Core Text line breaks at the column width), and
        // line i of a row holds line i of every cell. Only cell text carries `cellKey`, so Copy
        // puts a wrapped cell back together.
        var stops: [NSTextTab] = []
        var x: CGFloat = 0
        for col in 0..<columnCount {
            if col > 0 { stops.append(NSTextTab(textAlignment: .left, location: x)) }
            x += widths[col] + columnGap
        }
        let result = NSMutableAttributedString()
        var headerLine: Int?
        var cellTexts: [CellText] = []
        for (rowIndex, row) in allRows.enumerated() {
            let isFirstBodyAfterHeader = !header.isEmpty && rowIndex == 1
            let isLastRow = rowIndex == allRows.count - 1
            let topPad: CGFloat = row.isHeader ? 0 : (isFirstBodyAfterHeader ? headerGap * 2 + 1 : 3)
            let bottomPad: CGFloat = row.isHeader || isLastRow ? 0 : 3
            let baseFont = row.isHeader ? NSFont.boldSystemFont(ofSize: NSFont.systemFontSize) : ChatProseText.bodyFont
            var cells: [[NSAttributedString]] = []
            for col in 0..<columnCount {
                let cell = col < row.cells.count ? row.cells[col] : AttributedString()
                cells.append(wrap(ChatProseText.inline(cell, base: baseFont), width: widths[col]))
            }
            let lineCount = max(1, cells.map(\.count).max() ?? 1)
            var rowTexts = Array(repeating: CellText(), count: columnCount)
            for line in 0..<lineCount {
                let style = NSMutableParagraphStyle()
                style.tabStops = stops
                style.lineBreakMode = .byClipping
                if line == 0 { style.paragraphSpacingBefore = topPad }
                if line == lineCount - 1 { style.paragraphSpacing = bottomPad }
                let start = result.length
                if row.isHeader { headerLine = start }
                for col in 0..<columnCount {
                    if col > 0 { result.append(NSAttributedString(string: "\t", attributes: [.font: baseFont])) }
                    guard line < cells[col].count else { continue }
                    let piece = NSMutableAttributedString(attributedString: cells[col][line])
                    piece.addAttribute(cellKey, value: CellCoord(row: rowIndex, col: col, isHeader: row.isHeader),
                                       range: NSRange(location: 0, length: piece.length))
                    rowTexts[col].text += piece.string
                    rowTexts[col].pieces.append(NSRange(location: result.length, length: piece.length))
                    result.append(piece)
                }
                if !(isLastRow && line == lineCount - 1) {
                    result.append(NSAttributedString(string: "\n", attributes: [.font: baseFont]))
                }
                result.addAttribute(.paragraphStyle, value: style, range: NSRange(location: start, length: result.length - start))
            }
            cellTexts += rowTexts
        }
        let totalWidth = widths.reduce(0, +) + CGFloat(max(columnCount - 1, 0)) * columnGap + 2
        return (result, totalWidth, headerLine, cellTexts)
    }

    /// The gap between the header and the separator below it, and between that and the body.
    fileprivate static let headerGap: CGFloat = 6

    /// `text` split where Core Text would break its lines at `width`. Hard line breaks inside a
    /// cell become spaces, since each piece must stay on one line.
    private static func wrap(_ text: NSAttributedString, width: CGFloat) -> [NSAttributedString] {
        guard text.length > 0 else { return [] }
        let typesetter = CTTypesetterCreateWithAttributedString(text)
        let string = text.string as NSString
        var pieces: [NSAttributedString] = []
        var start = 0
        while start < text.length {
            var count = CTTypesetterSuggestLineBreak(typesetter, start, Double(width))
            if count <= 0 { count = string.rangeOfComposedCharacterSequence(at: start).length }
            let range = NSRange(location: start, length: count)
            let piece = NSMutableAttributedString(attributedString: text.attributedSubstring(from: range))
            let breaks = CharacterSet.newlines
            var index = 0
            for unit in string.substring(with: range).utf16 {
                if let scalar = Unicode.Scalar(unit), breaks.contains(scalar) {
                    piece.replaceCharacters(in: NSRange(location: index, length: 1), with: " ")
                }
                index += 1
            }
            pieces.append(piece)
            start += count
        }
        return pieces
    }
}

