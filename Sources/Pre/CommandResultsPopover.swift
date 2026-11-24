import AppKit

/// A nonactivating menu panel keeps the title field in charge of typing and IME composition.
@MainActor
final class CommandResultsPopover: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    private let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                                backing: .buffered, defer: true)
    private let table = ResultsTable()
    private var matches: [UnifiedMatch] = []
    var choose: ((UnifiedMatch) -> Void)?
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

    func update(_ results: [UnifiedMatch], at field: NSTextField, width: CGFloat, preserveSelection: Bool = false) {
        let previous = preserveSelection && matches.indices.contains(table.selectedRow) ? matches[table.selectedRow].id : nil
        matches = results
        table.reloadData()
        guard !matches.isEmpty, let host = field.window else { close(); return }
        position(at: field, width: width)
        select(previous.flatMap { id in matches.firstIndex { $0.id == id } } ?? 0)
        if panel.parent !== host {
            panel.parent?.removeChildWindow(panel)
            host.addChildWindow(panel, ordered: .above)
        }
        panel.orderFront(nil)
    }

    func position(at field: NSTextField, width: CGFloat) {
        guard let host = field.window else { return }
        let anchor = host.convertToScreen(field.convert(field.bounds, to: nil))
        let height = CGFloat(min(8, matches.count)) * table.rowHeight + 8
        panel.setFrame(NSRect(x: (anchor.midX - width / 2).rounded(),
                              y: (anchor.midY - UnifiedInputBox.height / 2 - height - 2).rounded(),
                              width: width, height: height), display: true)
    }

    func close() {
        panel.orderOut(nil)
        panel.parent?.removeChildWindow(panel)
    }
    func move(_ delta: Int) {
        guard !matches.isEmpty else { return }
        select(min(matches.count - 1, max(0, table.selectedRow + delta)))
    }
    private func select(_ row: Int) {
        table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        table.scrollRowToVisible(row)
    }
    func accept() {
        if matches.indices.contains(table.selectedRow) { choose?(matches[table.selectedRow]) }
    }
    @objc private func clicked() {
        if matches.indices.contains(table.clickedRow) { choose?(matches[table.clickedRow]) }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { matches.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard matches.indices.contains(row) else { return nil }
        let id = NSUserInterfaceItemIdentifier("CommandResultCell")
        let cell: NSTableCellView
        if let recycled = table.makeView(withIdentifier: id, owner: self) as? NSTableCellView {
            cell = recycled
        } else {
            cell = NSTableCellView()
            cell.identifier = id
            let label = NSTextField(labelWithString: "")
            label.maximumNumberOfLines = 2
            label.lineBreakMode = .byTruncatingTail
            label.translatesAutoresizingMaskIntoConstraints = false
            cell.addSubview(label)
            cell.textField = label
            NSLayoutConstraint.activate([
                label.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 8),
                label.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -8),
                label.centerYAnchor.constraint(equalTo: cell.centerYAnchor)
            ])
        }
        let match = matches[row]
        let label = NSMutableAttributedString(string: match.title, attributes: [.font: NSFont.menuFont(ofSize: 0)])
        label.append(NSAttributedString(string: "\n" + match.category, attributes: [
            .font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize),
            .foregroundColor: NSColor.secondaryLabelColor
        ]))
        cell.textField?.attributedStringValue = label
        cell.toolTip = match.title
        return cell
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
            if index >= 0 { selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false) }
        }
    }
}
