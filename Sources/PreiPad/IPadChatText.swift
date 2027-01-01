#if os(iOS)
import EditorCore
import PreWorkspaceUI
import SwiftUI

/// An assistant reply. Neighboring paragraphs, headings and list items share one text view, so a
/// selection can run across them.
struct IPadChatReply: View {
    let text: String
    @Environment(\.chatFindHighlight) private var highlight

    var body: some View {
        let parts = Self.parts(text)
        VStack(alignment: .leading, spacing: 8) {
            ForEach(parts.indices, id: \.self) { index in
                switch parts[index] {
                case let .prose(blocks, quoteDepth):
                    HStack(alignment: .top, spacing: 8) {
                        if quoteDepth > 0 {
                            RoundedRectangle(cornerRadius: 1.5).fill(.separator).frame(width: 3)
                        }
                        IPadChatText(content: .prose(blocks))
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, CGFloat(max(quoteDepth - 1, 0)) * 12)
                case let .code(language, code):
                    VStack(alignment: .leading, spacing: 0) {
                        ChatBlockHeader(language ?? "code", copyHelp: "Copy Code") { UIPasteboard.general.string = code }
                        Divider()
                        ScrollView(.horizontal) { IPadChatText(content: .code(code, language: language)).padding(10) }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .paneCardSurface(cornerRadius: 8)
                case .block(let block):
                    if case let .table(header, rows) = block {
                        VStack(alignment: .leading, spacing: 0) {
                            ChatBlockHeader("Table", copyHelp: "Copy Table") {
                                UIPasteboard.general.string = ChatMarkdownBlock.markdownTable(header: header, rows: rows)
                            }
                            Divider()
                            MarkdownBlockView(block: block, index: index, bordersTables: false) { text, _, _ in
                                highlight?.marking(text) ?? text
                            }
                            .popupSafeTextSelection()
                        }
                        .background(RoundedRectangle(cornerRadius: 8).strokeBorder(.separator))
                    } else {
                        MarkdownBlockView(block: block, index: index).popupSafeTextSelection()
                    }
                }
            }
        }
    }

    private enum Part {
        case prose([ChatMarkdownBlock], quoteDepth: Int)
        case code(language: String?, String)
        case block(ChatMarkdownBlock)
    }

    private static func parts(_ text: String) -> [Part] {
        var parts: [Part] = []
        let blocks = ChatSegment.parse(text).flatMap { segment -> [Part] in
            switch segment {
            case .prose(let text): ChatMarkdownBlock.parse(text).map(Part.block)
            case let .code(language, code): [.code(language: language, code)]
            // Equations aren't typeset on iPad; they show as text.
            case .math(let latex): ChatMarkdownBlock.parse("$$\(latex)$$").map(Part.block)
            }
        }
        for part in blocks {
            guard case .block(let block) = part else { parts.append(part); continue }
            let depth: Int
            switch block {
            case .paragraph(_, let quoteDepth): depth = quoteDepth
            case .listItem(_, _, _, _, let quoteDepth): depth = quoteDepth
            case .heading: depth = 0
            case .code(let code):
                parts.append(.code(language: nil, code))
                continue
            case .table, .rule:
                parts.append(.block(block))
                continue
            }
            if case let .prose(run, quoteDepth) = parts.last, quoteDepth == depth {
                parts[parts.count - 1] = .prose(run + [block], quoteDepth: depth)
            } else {
                parts.append(.prose([block], quoteDepth: depth))
            }
        }
        return parts
    }
}

/// Read-only chat text with selection handles. SwiftUI's `.textSelection` on iOS only offers to
/// copy a whole `Text`, not part of it.
struct IPadChatText: UIViewRepresentable {
    enum Content: Equatable {
        case plain(String)
        case code(String, language: String?)
        case prose([ChatMarkdownBlock])
    }

    let content: Content

    struct Shown: Equatable {
        let content: Content
        let isCallout: Bool
        let size: DynamicTypeSize
    }

    final class Coordinator: NSObject, UITextViewDelegate {
        var shown: Shown?
        var highlight: ChatFindHighlight?
        var openURL: OpenURLAction?

        func textView(_ textView: UITextView, primaryActionFor textItem: UITextItem, defaultAction: UIAction) -> UIAction? {
            guard case .link(let url) = textItem.content, let openURL else { return defaultAction }
            return UIAction { _ in openURL(url) }
        }
    }
    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> UITextView {
        let view = UITextView()
        view.delegate = context.coordinator
        view.isEditable = false
        // Changing selectability during a SwiftUI update reinstalls UIKit's pointer
        // recognizers and can reenter hit testing while the view graph is updating.
        view.isSelectable = true
        view.isScrollEnabled = false
        view.backgroundColor = .clear
        view.textContainerInset = .zero
        view.textContainer.lineFragmentPadding = 0
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return view
    }

    func updateUIView(_ view: UITextView, context: Context) {
        context.coordinator.openURL = context.environment.openURL
        // The card already blocks hits behind a popup. Dismiss any existing handles.
        if context.environment.isOccludedByPopup, view.selectedRange.length > 0 {
            view.selectedTextRange = nil
        }
        // The shared transcript shows notices and tool calls as secondary callouts.
        let shown = Shown(content: content, isCallout: context.environment.font == .callout,
                          size: context.environment.dynamicTypeSize)
        let highlight = context.environment.chatFindHighlight
        guard context.coordinator.shown != shown else {
            if context.coordinator.highlight != highlight { mark(highlight, in: view, context.coordinator) }
            return
        }
        context.coordinator.shown = shown
        // A streaming reply grows at the end, so what's selected stays where it was.
        let selection = view.selectedRange
        view.attributedText = Self.string(shown)
        if selection.length > 0, NSMaxRange(selection) <= view.textStorage.length { view.selectedRange = selection }
        context.coordinator.highlight = nil
        if highlight != nil { mark(highlight, in: view, context.coordinator) }
    }

    /// Marks what the chat's find bar is looking for. Only the background changes, so the layout and selection stay.
    private func mark(_ highlight: ChatFindHighlight?, in view: UITextView, _ coordinator: Coordinator) {
        coordinator.highlight = highlight
        let storage = view.textStorage
        storage.beginEditing()
        storage.removeAttribute(.backgroundColor, range: NSRange(location: 0, length: storage.length))
        for range in highlight?.ranges(in: storage.string) ?? [] {
            storage.addAttribute(.backgroundColor, value: UIColor.findHighlightColor.withAlphaComponent(0.55), range: range)
        }
        storage.endEditing()
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView view: UITextView, context: Context) -> CGSize? {
        let proposed = proposal.width.flatMap { $0.isFinite ? $0 : nil }
        let used = view.sizeThatFits(CGSize(width: proposed ?? 100_000, height: .greatestFiniteMagnitude))
        return CGSize(width: min(ceil(used.width), proposed ?? .infinity), height: ceil(used.height))
    }

    // MARK: - Attributed text

    private static func string(_ shown: Shown) -> NSAttributedString {
        let body = UIFont.preferredFont(forTextStyle: .body)
        switch shown.content {
        case .plain(let text):
            return NSAttributedString(string: text, attributes: [
                .font: shown.isCallout ? UIFont.preferredFont(forTextStyle: .callout) : body,
                .foregroundColor: shown.isCallout ? UIColor.paneSecondaryLabel : .paneLabel,
            ])
        case let .code(text, language):
            let code = NSMutableAttributedString(string: text, attributes: [
                .font: UIFont.monospacedSystemFont(ofSize: body.pointSize, weight: .regular),
                .foregroundColor: UIColor.paneLabel,
            ])
            // Colored as the Mac's default theme does when the fence names a known language.
            let name = language?.split(whereSeparator: \.isWhitespace).first.map(String.init) ?? ""
            let registry = SyntaxRegistry.builtIn
            registry.named(name)?.enumerate(text, in: registry) { kind, range in
                code.addAttribute(.foregroundColor, value: kind.defaultColor, range: range)
            }
            return code
        case .prose(let blocks):
            return prose(blocks, body: body)
        }
    }

    private static func prose(_ blocks: [ChatMarkdownBlock], body: UIFont) -> NSAttributedString {
        let result = NSMutableAttributedString()
        for (index, block) in blocks.enumerated() {
            let paragraph = NSMutableParagraphStyle()
            if index < blocks.count - 1 { paragraph.paragraphSpacing = 8 }
            let piece = NSMutableAttributedString()
            switch block {
            case let .paragraph(text, quoteDepth):
                piece.append(inline(text, base: body, color: quoteDepth > 0 ? .paneSecondaryLabel : .paneLabel))
            case let .heading(text, level):
                if index > 0 { paragraph.paragraphSpacingBefore = 6 }
                let style: UIFont.TextStyle = level == 1 ? .title1 : level == 2 ? .title3 : .headline
                let font = UIFont.preferredFont(forTextStyle: style)
                piece.append(inline(text, base: level == 2 ? Self.font(font, bold: true, italic: false) : font, color: .paneLabel))
            case let .listItem(text, marker, checked, depth, quoteDepth):
                let start = CGFloat(max(depth - 1, 0)) * 16
                var label = marker ?? ""
                if let checked {
                    label = (marker.map { $0 == "•" ? "" : $0 + " " } ?? "") + (checked ? "☑" : "☐")
                }
                let markerFont = UIFont.monospacedDigitSystemFont(ofSize: body.pointSize, weight: .regular)
                let labelWidth = ceil((label as NSString).size(withAttributes: [.font: markerFont]).width)
                let indent = start + max(labelWidth + 6, 20)
                paragraph.headIndent = indent
                paragraph.tabStops = [NSTextTab(textAlignment: .left, location: indent)]
                if label.isEmpty {
                    paragraph.firstLineHeadIndent = indent
                } else {
                    paragraph.firstLineHeadIndent = start
                    piece.append(NSAttributedString(string: label + "\t", attributes: [
                        .font: markerFont, .foregroundColor: UIColor.paneSecondaryLabel,
                    ]))
                }
                piece.append(inline(text, base: body, color: quoteDepth > 0 ? .paneSecondaryLabel : .paneLabel))
            case .table, .code, .rule:
                continue
            }
            // The newline that ends a paragraph carries its style too.
            if index < blocks.count - 1 { piece.append(NSAttributedString(string: "\n", attributes: [.font: body])) }
            piece.addAttribute(.paragraphStyle, value: paragraph, range: NSRange(location: 0, length: piece.length))
            result.append(piece)
        }
        return result
    }

    /// Inline Markdown (emphasis, code, links, strikethrough) and converted math on top of `base`.
    private static func inline(_ text: AttributedString, base: UIFont, color: UIColor) -> NSAttributedString {
        let result = NSMutableAttributedString()
        for run in text.runs {
            let intent = run.inlinePresentationIntent ?? []
            var bold = intent.contains(.stronglyEmphasized)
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
                .font: mono ? UIFont.monospacedSystemFont(ofSize: size, weight: bold ? .bold : .regular)
                    : font(base.withSize(size), bold: bold, italic: italic),
                .foregroundColor: color,
            ]
            if offset != 0 { attributes[.baselineOffset] = offset }
            if intent.contains(.strikethrough) { attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
            if let link = run.link { attributes[.link] = link }
            result.append(NSAttributedString(string: String(text[run.range].characters), attributes: attributes))
        }
        return result
    }

    private static func font(_ font: UIFont, bold: Bool, italic: Bool) -> UIFont {
        var traits = font.fontDescriptor.symbolicTraits
        if bold { traits.insert(.traitBold) }
        if italic { traits.insert(.traitItalic) }
        return font.fontDescriptor.withSymbolicTraits(traits).map { UIFont(descriptor: $0, size: font.pointSize) } ?? font
    }
}

/// The message field: Return sends and Shift-Return starts a new line. A vertical SwiftUI
/// `TextField` always takes Return as a new line. Return that commits an input method's marked
/// text stays with the input method.
struct IPadChatField: UIViewRepresentable {
    @Binding var text: String
    let hostName: String
    /// Set while skills match the `/name` being typed: gets the keys that move through and choose them.
    var matchKey: ((MatchKey) -> Bool)?
    /// Gets the clipboard's images when it holds no text.
    let pasteImages: ([NSItemProvider]) -> Void
    let send: () -> Void

    enum MatchKey { case up, down, choose, dismiss, space }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> Field {
        let view = Field()
        view.delegate = context.coordinator
        view.font = .preferredFont(forTextStyle: .body)
        view.adjustsFontForContentSizeCategory = true
        view.textColor = .paneLabel
        view.backgroundColor = .clear
        view.textContainerInset = .zero
        view.textContainer.lineFragmentPadding = 0
        view.isScrollEnabled = false
        view.returnKeyType = .send
        // Disable the iPadOS input assistant / shortcut bar. Clearing its bar button groups (see
        // `Field.inputAssistantItem`) alone leaves the bar up unless autocorrection and spell
        // checking are also off. Don't touch `inputAssistantItem` here: the first use in a launch
        // makes UIKit lay out the window while SwiftUI is still placing this pane, which leaves
        // the pane's content half its size up and to the left.
        view.autocorrectionType = .no
        view.spellCheckingType = .no
        view.inlinePredictionType = .no
        view.grammarCheckingType = .no
        view.inputAccessoryView = nil
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return view
    }

    func updateUIView(_ view: Field, context: Context) {
        context.coordinator.parent = self
        view.matchKey = matchKey
        view.pasteImages = pasteImages
        if view.text != text { view.text = text }
        view.accessibilityLabel = ChatComposerPrompt.accessibilityLabel(hostName: hostName)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView view: Field, context: Context) -> CGSize? {
        let width = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? 200
        let height = ceil(view.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height)
        let limit = ceil((view.font?.lineHeight ?? 20) * 8)
        view.isScrollEnabled = height > limit
        return CGSize(width: width, height: min(height, limit))
    }

    final class Field: UITextView {
        fileprivate var insertsNewline = false
        fileprivate var matchKey: ((MatchKey) -> Bool)?
        fileprivate var pasteImages: (([NSItemProvider]) -> Void)?

        /// Text on the clipboard always wins, as on the Mac.
        private var hasImagesToPaste: Bool { UIPasteboard.general.hasImages && !UIPasteboard.general.hasStrings }

        /// A plain text view offers Paste only for text.
        override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
            if action == #selector(paste(_:)), isEditable, hasImagesToPaste { return true }
            return super.canPerformAction(action, withSender: sender)
        }

        override func paste(_ sender: Any?) {
            guard hasImagesToPaste, let pasteImages else { return super.paste(sender) }
            pasteImages(UIPasteboard.general.itemProviders)
        }

        /// The matches follow the end of the draft, so keys go to them only while the cursor is there.
        fileprivate func takes(_ key: MatchKey) -> Bool {
            guard let matchKey, markedTextRange == nil, selectedRange == NSRange(location: text.utf16.count, length: 0) else { return false }
            return matchKey(key)
        }

        override var inputAssistantItem: UITextInputAssistantItem {
            let item = super.inputAssistantItem
            if !item.leadingBarButtonGroups.isEmpty { item.leadingBarButtonGroups = [] }
            if !item.trailingBarButtonGroups.isEmpty { item.trailingBarButtonGroups = [] }
            return item
        }

        override var keyCommands: [UIKeyCommand]? {
            let newline = UIKeyCommand(input: "\r", modifierFlags: .shift, action: #selector(insertNewline))
            newline.wantsPriorityOverSystemBehavior = true
            var commands = [newline]
            if matchKey != nil, markedTextRange == nil, selectedRange == NSRange(location: text.utf16.count, length: 0) {
                commands += [(UIKeyCommand.inputUpArrow, #selector(matchUp)), (UIKeyCommand.inputDownArrow, #selector(matchDown)),
                             ("\t", #selector(chooseMatch)), (UIKeyCommand.inputEscape, #selector(dismissMatches))].map { input, action in
                    let command = UIKeyCommand(input: input, modifierFlags: [], action: action)
                    command.wantsPriorityOverSystemBehavior = true
                    return command
                }
            }
            return (super.keyCommands ?? []) + commands
        }

        @objc private func matchUp() { _ = takes(.up) }
        @objc private func matchDown() { _ = takes(.down) }
        @objc private func chooseMatch() { _ = takes(.choose) }
        @objc private func dismissMatches() { _ = takes(.dismiss) }

        @objc private func insertNewline() {
            insertsNewline = true
            insertText("\n")
            insertsNewline = false
        }
    }

    final class Coordinator: NSObject, UITextViewDelegate {
        var parent: IPadChatField
        init(_ parent: IPadChatField) { self.parent = parent }

        func textViewDidChange(_ view: UITextView) { parent.text = view.text }

        func textView(_ view: UITextView, shouldChangeTextIn range: NSRange, replacementText text: String) -> Bool {
            let field = view as? Field
            if text == " ", field?.takes(.space) == true { return false }
            if text == "\n", field?.insertsNewline != true, field?.takes(.choose) == true { return false }
            guard text == "\n", view.markedTextRange == nil, field?.insertsNewline != true else { return true }
            parent.send()
            return false
        }
    }
}
#endif
