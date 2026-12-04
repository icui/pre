import AppKit
import EditorCore

/// A nonactivating menu panel keeps the title field in charge of typing and IME composition.
@MainActor
final class CommandResultsPopover: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    private enum Row {
        case match(UnifiedMatch)
        case intentHeader(String)
        case intentPreview(IntentPreview)
        case helpAnswer(NSAttributedString, height: CGFloat)
        case intentLoading
        case emptyNote(String)

        var isSelectable: Bool {
            switch self {
            case .match, .intentPreview: true
            case .intentHeader, .intentLoading, .emptyNote, .helpAnswer: false
            }
        }

        var height: CGFloat {
            switch self {
            case .match: 36
            case .intentHeader: 22
            case .intentPreview: 48
            case .intentLoading: 34
            case .emptyNote: 38
            case .helpAnswer(_, let height): height
            }
        }

        var selectionKey: String? {
            switch self {
            case .match(let m): "match:\(m.id.commandID):\(m.title):\(m.category)"
            case .intentPreview(let p): "intent:\(p.title):\(p.subtitle)"
            case .intentHeader, .intentLoading, .emptyNote, .helpAnswer: nil
            }
        }
    }

    private let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                                backing: .buffered, defer: true)
    private let table = ResultsTable()
    private var rows: [Row] = []
    var choose: ((UnifiedMatch) -> Void)?
    var chooseIntent: ((IntentPreview) -> Void)?
    var isShown: Bool { panel.isVisible }

    override init() {
        super.init()
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("Result"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.headerView = nil
        table.style = .fullWidth
        table.selectionHighlightStyle = .regular
        table.backgroundColor = .clear
        table.rowHeight = 36
        table.intercellSpacing = NSSize(width: 0, height: 0)
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.action = #selector(clicked)
        table.canSelectRow = { [weak self] index in
            guard let self, self.rows.indices.contains(index) else { return false }
            return self.rows[index].isSelectable
        }
        table.setAccessibilityLabel("Command results")

        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.documentView = table
        let surface = NSVisualEffectView()
        surface.material = .menu
        surface.blendingMode = .behindWindow
        surface.state = .active
        surface.wantsLayer = true
        surface.layer?.cornerRadius = 10
        surface.layer?.cornerCurve = .continuous
        surface.layer?.masksToBounds = true
        surface.layer?.borderWidth = 1
        surface.layer?.borderColor = NSColor.separatorColor.cgColor
        scroll.translatesAutoresizingMaskIntoConstraints = false
        surface.addSubview(scroll)
        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo: surface.leadingAnchor, constant: 4),
            scroll.trailingAnchor.constraint(equalTo: surface.trailingAnchor, constant: -4),
            scroll.topAnchor.constraint(equalTo: surface.topAnchor, constant: 4),
            scroll.bottomAnchor.constraint(equalTo: surface.bottomAnchor, constant: -4)
        ])
        panel.contentView = surface
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = true
        panel.becomesKeyOnlyIfNeeded = true
        panel.setAccessibilityLabel("Command results")
    }

    func update(
        _ results: [UnifiedMatch],
        intentPreview: IntentPreview? = nil,
        isIntentLoading: Bool = false,
        helpAnswer: (answer: HelpAnswer, actions: [IntentPreview])? = nil,
        noMatchNote: String? = nil,
        at field: NSTextField,
        width: CGFloat,
        preserveSelection: Bool = false
    ) {
        let previousKey: String? = {
            guard preserveSelection, rows.indices.contains(table.selectedRow) else { return nil }
            return rows[table.selectedRow].selectionKey
        }()

        var nextRows: [Row] = results.map(Row.match)
        if let helpAnswer {
            let text = Self.answerText(helpAnswer.answer.text)
            let height = Self.answerHeight(text, width: width)
            let insertAt = min(nextRows.count, 4)
            nextRows.insert(contentsOf: [.intentHeader("Answer from the User Guide"), .helpAnswer(text, height: height)]
                + helpAnswer.actions.map(Row.intentPreview), at: insertAt)
        } else if let intentPreview {
            let insertAt = min(nextRows.count, 4)
            nextRows.insert(contentsOf: [.intentHeader("Suggested Action · Confirm to run"), .intentPreview(intentPreview)], at: insertAt)
        } else if isIntentLoading {
            let insertAt = min(nextRows.count, 4)
            nextRows.insert(.intentLoading, at: insertAt)
        } else if nextRows.isEmpty, let noMatchNote, !noMatchNote.isEmpty {
            nextRows.append(.emptyNote(noMatchNote))
        }

        rows = nextRows
        table.reloadData()
        guard !rows.isEmpty, let host = field.window else { close(); return }
        position(at: field, width: width)

        if let previousKey, let restored = rows.firstIndex(where: { $0.selectionKey == previousKey }) {
            select(restored)
        } else if let firstSelectable = rows.firstIndex(where: \.isSelectable) {
            select(firstSelectable)
        } else {
            table.deselectAll(nil)
        }

        if panel.parent !== host {
            panel.parent?.removeChildWindow(panel)
            host.addChildWindow(panel, ordered: .above)
        }
        panel.orderFront(nil)
    }

    func position(at field: NSTextField, width: CGFloat) {
        guard let host = field.window else { return }
        let anchor = host.convertToScreen(field.convert(field.bounds, to: nil))
        let totalHeight = rows.reduce(CGFloat(0)) { $0 + $1.height }
        let maxHeight: CGFloat = rows.contains { if case .helpAnswer = $0 { true } else { false } } ? 400 : 304
        let height = min(maxHeight, totalHeight) + 8
        panel.setFrame(NSRect(x: (anchor.midX - width / 2).rounded(),
                              y: (anchor.midY - UnifiedInputBox.height / 2 - height - 2).rounded(),
                              width: width, height: height), display: true)
    }

    func close() {
        panel.orderOut(nil)
        panel.parent?.removeChildWindow(panel)
    }

    func move(_ delta: Int) {
        let selectable = rows.indices.filter { rows[$0].isSelectable }
        guard !selectable.isEmpty else { return }
        if let currentPos = selectable.firstIndex(of: table.selectedRow) {
            let nextPos = min(selectable.count - 1, max(0, currentPos + delta))
            select(selectable[nextPos])
        } else {
            select(delta >= 0 ? selectable[0] : selectable[selectable.count - 1])
        }
    }

    @discardableResult
    func selectIntentPreview() -> Bool {
        guard let index = rows.firstIndex(where: {
            if case .intentPreview = $0 { return true }
            return false
        }) else {
            return false
        }
        select(index)
        return true
    }

    private func select(_ row: Int) {
        guard rows.indices.contains(row), rows[row].isSelectable else { return }
        table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        table.scrollRowToVisible(row)
    }

    func accept() {
        activate(row: table.selectedRow)
    }

    @objc private func clicked() {
        activate(row: table.clickedRow)
    }

    private func activate(row: Int) {
        guard rows.indices.contains(row) else { return }
        switch rows[row] {
        case .match(let match):
            choose?(match)
        case .intentPreview(let preview):
            chooseIntent?(preview)
        case .intentHeader, .intentLoading, .emptyNote, .helpAnswer:
            break
        }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        rows.indices.contains(row) ? rows[row].height : 36
    }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        rows.indices.contains(row) && rows[row].isSelectable
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard rows.indices.contains(row) else { return nil }
        switch rows[row] {
        case .match(let match):
            return makeMatchCell(match)
        case .intentHeader(let title):
            return makeIntentHeaderCell(title, showDivider: row > 0)
        case .helpAnswer(let text, _):
            return makeHelpAnswerCell(text)
        case .intentPreview(let preview):
            return makeIntentPreviewCell(preview)
        case .intentLoading:
            return makeIntentLoadingCell(showDivider: row > 0)
        case .emptyNote(let note):
            return makeEmptyNoteCell(note)
        }
    }

    private final class TwoLinePopoverCellView: NSTableCellView {
        let titleLabel = NSTextField(labelWithString: "")
        let detailLabel = NSTextField(labelWithString: "")
        let leadingIcon: NSImageView?
        let trailingHint: NSTextField?

        init(identifier: NSUserInterfaceItemIdentifier, includeIconAndHint: Bool) {
            self.leadingIcon = includeIconAndHint ? NSImageView() : nil
            self.trailingHint = includeIconAndHint ? NSTextField(labelWithString: "") : nil
            super.init(frame: .zero)
            self.identifier = identifier

            titleLabel.font = NSFont.menuFont(ofSize: 0)
            titleLabel.textColor = .labelColor
            titleLabel.maximumNumberOfLines = 1
            titleLabel.lineBreakMode = .byTruncatingTail
            titleLabel.cell?.usesSingleLineMode = true
            titleLabel.allowsDefaultTighteningForTruncation = true
            titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            titleLabel.translatesAutoresizingMaskIntoConstraints = false

            detailLabel.font = NSFont.systemFont(ofSize: NSFont.smallSystemFontSize)
            detailLabel.textColor = .secondaryLabelColor
            detailLabel.maximumNumberOfLines = 1
            detailLabel.lineBreakMode = .byTruncatingTail
            detailLabel.cell?.usesSingleLineMode = true
            detailLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            detailLabel.translatesAutoresizingMaskIntoConstraints = false

            let textStack = NSStackView(views: [titleLabel, detailLabel])
            textStack.orientation = .vertical
            textStack.alignment = .leading
            textStack.spacing = includeIconAndHint ? 2 : 1
            textStack.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            textStack.translatesAutoresizingMaskIntoConstraints = false

            addSubview(textStack)
            self.textField = titleLabel

            if let icon = leadingIcon, let hint = trailingHint {
                icon.contentTintColor = .secondaryLabelColor
                icon.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 14, weight: .regular)
                icon.translatesAutoresizingMaskIntoConstraints = false

                hint.font = .systemFont(ofSize: 11, weight: .medium)
                hint.textColor = .secondaryLabelColor
                hint.maximumNumberOfLines = 1
                hint.cell?.usesSingleLineMode = true
                hint.setContentHuggingPriority(.required, for: .horizontal)
                hint.setContentCompressionResistancePriority(.required, for: .horizontal)
                hint.translatesAutoresizingMaskIntoConstraints = false

                addSubview(icon)
                addSubview(hint)

                NSLayoutConstraint.activate([
                    icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
                    icon.centerYAnchor.constraint(equalTo: centerYAnchor),
                    icon.widthAnchor.constraint(equalToConstant: 18),
                    icon.heightAnchor.constraint(equalToConstant: 18),
                    textStack.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 8),
                    textStack.trailingAnchor.constraint(lessThanOrEqualTo: hint.leadingAnchor, constant: -10),
                    textStack.centerYAnchor.constraint(equalTo: centerYAnchor),
                    hint.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
                    hint.centerYAnchor.constraint(equalTo: centerYAnchor)
                ])
            } else {
                NSLayoutConstraint.activate([
                    textStack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
                    textStack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
                    textStack.centerYAnchor.constraint(equalTo: centerYAnchor)
                ])
            }
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { nil }

        override var backgroundStyle: NSView.BackgroundStyle {
            didSet {
                let emphasized = backgroundStyle == .emphasized
                titleLabel.textColor = emphasized ? .alternateSelectedControlTextColor : .labelColor
                detailLabel.textColor = emphasized
                    ? NSColor.alternateSelectedControlTextColor.withAlphaComponent(0.82)
                    : .secondaryLabelColor
                trailingHint?.textColor = emphasized
                    ? NSColor.alternateSelectedControlTextColor.withAlphaComponent(0.92)
                    : .secondaryLabelColor
                leadingIcon?.contentTintColor = emphasized ? .alternateSelectedControlTextColor : .secondaryLabelColor
            }
        }
    }

    private func makeMatchCell(_ match: UnifiedMatch) -> NSView {
        let id = NSUserInterfaceItemIdentifier("CommandResultCell")
        let cell = (table.makeView(withIdentifier: id, owner: self) as? TwoLinePopoverCellView)
            ?? TwoLinePopoverCellView(identifier: id, includeIconAndHint: false)
        cell.titleLabel.stringValue = match.title
        cell.detailLabel.stringValue = match.category
        cell.toolTip = match.title
        cell.setAccessibilityIdentifier("PreCommandMatchRow")
        return cell
    }

    private static let answerInset: CGFloat = 10
    private static let answerFont = NSFont.systemFont(ofSize: 13)

    /// The answer's inline Markdown (bold menu names, `code`) in the popover's font.
    private static func answerText(_ markdown: String) -> NSAttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        let parsed = (try? AttributedString(markdown: markdown, options: options)) ?? AttributedString(markdown)
        let result = NSMutableAttributedString(string: String(parsed.characters))
        let full = NSRange(location: 0, length: result.length)
        result.addAttributes([.font: answerFont, .foregroundColor: NSColor.labelColor], range: full)
        let bold = NSFontManager.shared.convert(answerFont, toHaveTrait: .boldFontMask)
        let mono = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        for run in parsed.runs {
            guard let intent = run.inlinePresentationIntent else { continue }
            let range = NSRange(run.range, in: parsed)
            if intent.contains(.stronglyEmphasized) { result.addAttribute(.font, value: bold, range: range) }
            if intent.contains(.code) { result.addAttribute(.font, value: mono, range: range) }
        }
        return result
    }

    private static func answerHeight(_ text: NSAttributedString, width: CGFloat) -> CGFloat {
        // The table sits 4 pt inside the panel on each side.
        let textWidth = max(80, width - 8 - answerInset * 2)
        let bounds = text.boundingRect(with: NSSize(width: textWidth, height: .greatestFiniteMagnitude),
                                       options: [.usesLineFragmentOrigin, .usesFontLeading])
        return ceil(bounds.height) + 12
    }

    private func makeHelpAnswerCell(_ text: NSAttributedString) -> NSView {
        let cell = NSTableCellView()
        cell.identifier = NSUserInterfaceItemIdentifier("HelpAnswerCell")
        let label = NSTextField(wrappingLabelWithString: "")
        label.attributedStringValue = text
        label.isSelectable = false
        label.translatesAutoresizingMaskIntoConstraints = false
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        cell.addSubview(label)
        cell.textField = label
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: Self.answerInset),
            label.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -Self.answerInset),
            label.topAnchor.constraint(equalTo: cell.topAnchor, constant: 4)
        ])
        cell.setAccessibilityIdentifier("PreHelpAnswerRow")
        cell.setAccessibilityLabel("Answer: \(text.string)")
        return cell
    }

    private func makeIntentHeaderCell(_ titleText: String, showDivider: Bool) -> NSView {
        let cell = NSTableCellView()
        cell.identifier = NSUserInterfaceItemIdentifier("IntentHeaderCell")

        if showDivider {
            let line = NSBox()
            line.boxType = .separator
            line.translatesAutoresizingMaskIntoConstraints = false
            cell.addSubview(line)
            NSLayoutConstraint.activate([
                line.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 8),
                line.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -8),
                line.topAnchor.constraint(equalTo: cell.topAnchor, constant: 1)
            ])
        }

        let icon = NSImageView()
        icon.image = NSImage(systemSymbolName: "sparkles", accessibilityDescription: nil)
        icon.contentTintColor = .secondaryLabelColor
        icon.translatesAutoresizingMaskIntoConstraints = false
        icon.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 10, weight: .medium)

        let title = NSTextField(labelWithString: titleText)
        title.font = .systemFont(ofSize: 10.5, weight: .medium)
        title.textColor = .secondaryLabelColor
        title.translatesAutoresizingMaskIntoConstraints = false

        cell.addSubview(icon)
        cell.addSubview(title)
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 8),
            icon.centerYAnchor.constraint(equalTo: cell.centerYAnchor, constant: showDivider ? 2 : 0),
            icon.widthAnchor.constraint(equalToConstant: 12),
            icon.heightAnchor.constraint(equalToConstant: 12),
            title.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 4),
            title.trailingAnchor.constraint(lessThanOrEqualTo: cell.trailingAnchor, constant: -8),
            title.centerYAnchor.constraint(equalTo: icon.centerYAnchor)
        ])
        return cell
    }

    private func makeIntentPreviewCell(_ preview: IntentPreview) -> NSView {
        let id = NSUserInterfaceItemIdentifier("IntentPreviewCell")
        let cell = (table.makeView(withIdentifier: id, owner: self) as? TwoLinePopoverCellView)
            ?? TwoLinePopoverCellView(identifier: id, includeIconAndHint: true)

        let detailLine = preview.reason.isEmpty
            ? preview.subtitle
            : "\(preview.subtitle) · \(preview.reason)"

        cell.leadingIcon?.image = NSImage(systemSymbolName: symbolName(for: preview.action), accessibilityDescription: nil)
        cell.titleLabel.stringValue = preview.title
        cell.detailLabel.stringValue = detailLine
        cell.trailingHint?.stringValue = "↩ \(preview.confirmLabel)"
        cell.toolTip = "\(preview.title) — \(detailLine)"
        cell.setAccessibilityIdentifier("PreIntentPreviewRow")
        cell.setAccessibilityLabel("Suggested action: \(preview.title), \(detailLine). Press Return to \(preview.confirmLabel).")
        return cell
    }

    private func makeIntentLoadingCell(showDivider: Bool) -> NSView {
        let cell = NSTableCellView()
        cell.identifier = NSUserInterfaceItemIdentifier("IntentLoadingCell")

        if showDivider {
            let line = NSBox()
            line.boxType = .separator
            line.translatesAutoresizingMaskIntoConstraints = false
            cell.addSubview(line)
            NSLayoutConstraint.activate([
                line.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 8),
                line.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -8),
                line.topAnchor.constraint(equalTo: cell.topAnchor, constant: 1)
            ])
        }

        let spinner = NSProgressIndicator()
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false
        spinner.startAnimation(nil)
        spinner.translatesAutoresizingMaskIntoConstraints = false

        let label = NSTextField(labelWithString: "Interpreting intent…")
        label.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        label.textColor = .secondaryLabelColor
        label.maximumNumberOfLines = 1
        label.cell?.usesSingleLineMode = true
        label.translatesAutoresizingMaskIntoConstraints = false

        cell.addSubview(spinner)
        cell.addSubview(label)
        cell.textField = label

        let yOffset: CGFloat = showDivider ? 2 : 0
        NSLayoutConstraint.activate([
            spinner.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 10),
            spinner.centerYAnchor.constraint(equalTo: cell.centerYAnchor, constant: yOffset),
            spinner.widthAnchor.constraint(equalToConstant: 14),
            spinner.heightAnchor.constraint(equalToConstant: 14),
            label.leadingAnchor.constraint(equalTo: spinner.trailingAnchor, constant: 8),
            label.trailingAnchor.constraint(lessThanOrEqualTo: cell.trailingAnchor, constant: -10),
            label.centerYAnchor.constraint(equalTo: spinner.centerYAnchor)
        ])

        cell.setAccessibilityIdentifier("PreIntentLoadingRow")
        cell.setAccessibilityLabel("Interpreting intent")
        return cell
    }

    private func makeEmptyNoteCell(_ note: String) -> NSView {
        let cell = NSTableCellView()
        cell.identifier = NSUserInterfaceItemIdentifier("EmptyNoteCell")

        let label = NSTextField(labelWithString: note)
        label.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        label.textColor = .secondaryLabelColor
        label.maximumNumberOfLines = 2
        label.lineBreakMode = .byWordWrapping
        label.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(label)
        cell.textField = label

        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 10),
            label.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -10),
            label.centerYAnchor.constraint(equalTo: cell.centerYAnchor)
        ])

        cell.setAccessibilityIdentifier("PreNoMatchNoteRow")
        cell.setAccessibilityLabel(note)
        return cell
    }

    private func symbolName(for action: IntentAction) -> String {
        switch action {
        case .command(let id, _): id.hasPrefix("help.") ? "book" : "command"
        case .terminalCommand: "terminal"
        case .task: "hammer"
        case .commitMessage: "plusminus.circle"
        case .findInFiles: "magnifyingglass"
        case .settingChange: "gearshape"
        case .chatMessage: "bubble.left.and.bubble.right"
        }
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { MenuRow() }

    private final class MenuRow: NSTableRowView {
        override var interiorBackgroundStyle: NSView.BackgroundStyle { isSelected ? .emphasized : .normal }
        override func drawSelection(in dirtyRect: NSRect) {
            NSColor.selectedContentBackgroundColor.setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6).fill()
        }
    }

    /// Keyboard input stays in the search field while the user browses matches.
    private final class ResultsTable: NSTableView {
        override var acceptsFirstResponder: Bool { false }
        var canSelectRow: ((Int) -> Bool)?
        private var hoverArea: NSTrackingArea?
        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let hoverArea { removeTrackingArea(hoverArea) }
            let area = NSTrackingArea(rect: .zero, options: [.activeInActiveApp, .mouseMoved, .inVisibleRect],
                                      owner: self, userInfo: nil)
            addTrackingArea(area)
            hoverArea = area
        }
        override func mouseMoved(with event: NSEvent) {
            let index = row(at: convert(event.locationInWindow, from: nil))
            if index >= 0, canSelectRow?(index) ?? true {
                selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
            }
        }
    }
}
