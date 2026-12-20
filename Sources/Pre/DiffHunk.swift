import AppKit
import EditorCore

/// One table row per hunk. Code paragraphs occupy only real source rows.
/// Paragraph spacing accounts for the opposite column's wraps and missing cells.
final class SplitHunkNSView: NSView {
    override var isFlipped: Bool { true }
    var columns: [DiffCodeView] = []
    var height: CGFloat = 0

    func configure(_ owner: PatchTable.Coordinator, file: Int, hunk: Int, width: CGFloat) {
        columns.forEach { $0.removeFromSuperview() }
        let section = owner.patch.document.files[file]
        let source = section.hunks[hunk]
        let split = owner.patch.layout == .split
        let count = split ? source.rows.count : source.unifiedRows.count
        let columnWidth = max(1, split ? floor((width - 25) / 2) : width - 24)
        let font = owner.patch.font
        let minimum = ceil(font.ascender - font.descender + font.leading) + 2
        var heights = Array(repeating: minimum, count: count)
        let sides: [DiffColumn.Side] = split ? [.old, .new] : [.unified]
        columns = sides.map { side in
            let code = DiffCodeView(usingTextLayoutManager: true)
            code.owner = owner
            code.file = file
            code.hunk = hunk
            code.side = side
            code.codeFont = font
            code.column = DiffColumn(source, side: side)
            code.numberWidth = CGFloat(section.lineNumberWidth) * ("0" as NSString).size(withAttributes: [.font: font]).width + 12
            code.markWidth = max(18, CGFloat(source.unifiedRows.first?.parentMarkers?.count ?? 1) * font.pointSize + 6)
            code.setAccessibilityLabel(side == .old ? "Before" : side == .new ? "After" : "Unified diff")
            code.isEditable = false
            code.isVerticallyResizable = false
            code.isHorizontallyResizable = false
            code.drawsBackground = false
            code.textContainerInset = .zero
            code.frame = NSRect(x: side == .new ? 13 + columnWidth : 12, y: 0, width: columnWidth, height: 1)
            code.textContainer?.widthTracksTextView = false
            code.textContainer?.lineFragmentPadding = 0
            code.textContainer?.size = NSSize(width: max(16, columnWidth - code.textContainerOrigin.x - 8),
                                              height: CGFloat.greatestFiniteMagnitude)
            if split {
                for row in source.rows {
                    let cell = side == .old ? row.left : row.right
                    code.addRow(cell?.kind, note: cell?.text)
                }
            } else {
                for row in source.unifiedRows { code.addRow(row.kind, note: row.text) }
            }
            addSubview(code)
            code.measure(&heights)
            return code
        }
        height = heights.reduce(0, +)
        for code in columns {
            code.frame.size.height = height
            code.align(heights)
            code.refresh()
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        if columns.count == 2 {
            NSColor.separatorColor.setFill()
            NSRect(x: columns[0].frame.maxX, y: 0, width: 1, height: height).fill()
        }
    }
}

final class DiffCodeView: NSTextView, PopupOccludableView {
    weak var owner: PatchTable.Coordinator?
    var file = 0
    var hunk = 0
    var side: DiffColumn.Side = .unified
    var column: DiffColumn!
    var numberWidth: CGFloat = 0
    var markWidth: CGFloat = 0
    var codeFont = NSFont.systemFont(ofSize: 13)
    var isOccludedByPopup = false
    private var gutter: CGFloat { numberWidth * (side == .unified ? 2 : 1) }
    private var top: CGFloat = 0
    override var textContainerOrigin: NSPoint { NSPoint(x: gutter + markWidth, y: top) }

    private struct Band {
        var line: Int?
        var note: String?
        var y: CGFloat = 0
        var height: CGFloat = 0
        var natural: CGFloat = 0
        var boundary: Int
    }
    private var bands: [Band] = []
    private var nextLine = 0
    private var boundary = 0
    func addRow(_ kind: SplitDiffDocument.CellKind?, note: String?) {
        var band = Band(boundary: boundary)
        if kind == .note { band.note = note }
        else if kind != nil {
            band.line = nextLine
            boundary = NSMaxRange(column.lines[nextLine].range)
            nextLine += 1
        }
        bands.append(band)
    }

    /// Lays out the whole hunk (one paragraph per source line) to find each line's wrapped height.
    func measure(_ heights: inout [CGFloat]) {
        guard let manager = textLayoutManager, let textStorage else { return }
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byCharWrapping
        let text = column.lines.map { $0.source.text + "\n" }.joined()
        textStorage.setAttributedString(NSAttributedString(string: text, attributes: [
            .font: codeFont, .foregroundColor: NSColor.labelColor, .paragraphStyle: style
        ]))
        var natural: [Int: CGFloat] = [:]
        manager.enumerateTextLayoutFragments(from: manager.documentRange.location, options: [.ensuresLayout]) { fragment in
            let offset = manager.offset(of: fragment.rangeInElement.location)
            if let first = fragment.textLineFragments.first, let last = fragment.textLineFragments.last {
                natural[offset] = last.typographicBounds.maxY - first.typographicBounds.minY
            }
            return offset < textStorage.length
        }
        for i in bands.indices {
            guard let index = bands[i].line, let height = natural[column.lines[index].range.location] else { continue }
            bands[i].natural = height
            heights[i] = max(heights[i], ceil(height) + 2)
        }
    }

    func align(_ heights: [CGFloat]) {
        guard let textStorage else { return }
        var y: CGFloat = 0
        var previous: Int?
        textStorage.beginEditing()
        for i in bands.indices {
            bands[i].y = y
            bands[i].height = heights[i]
            if bands[i].line != nil {
                if let previous, let line = bands[previous].line {
                    let style = NSMutableParagraphStyle()
                    style.lineBreakMode = .byCharWrapping
                    style.paragraphSpacing = y - bands[previous].y - bands[previous].natural
                    textStorage.addAttribute(.paragraphStyle, value: style, range: column.lines[line].range)
                } else { top = y + 1 }
                previous = i
            }
            y += heights[i]
        }
        textStorage.endEditing()
    }

    private var activeMatch: NSRange?
    func refresh() {
        guard let owner, let manager = textLayoutManager else { return }
        isOccludedByPopup = owner.patch.occluded
        isSelectable = !isOccludedByPopup && column.length > 0
        let find = owner.patch.findController
        manager.removeRenderingAttribute(.backgroundColor, for: manager.documentRange)
        func mark(_ range: NSRange, _ color: NSColor) {
            if let textRange = manager.textRange(for: range) { manager.addRenderingAttribute(.backgroundColor, value: color, for: textRange) }
        }
        activeMatch = nil
        var offsets: [SplitDiffSegmentID: Int] = [:]
        for (i, band) in bands.enumerated() {
            guard let index = band.line else { continue }
            let line = column.lines[index]
            if let highlight = line.source.highlightRange {
                var range = NSRange(highlight, in: line.source.text)
                range.location += line.range.location
                let color = line.source.kind == .removed ? SplitDiffColors.NS.removedHighlight : SplitDiffColors.NS.addedHighlight
                mark(range, color)
            }
            if find.isHighlighting && side != .unified {
                offsets[.cell(file: file, hunk: hunk, row: i, isRight: side == .new)] = line.range.location
            }
        }
        if side == .unified { offsets[.unifiedHunk(file: file, hunk: hunk)] = 0 }
        if find.isHighlighting {
            for (i, match) in find.segmentMatches.enumerated() {
                guard let id = match.id.base as? SplitDiffSegmentID, let offset = offsets[id] else { continue }
                var range = match.range
                range.location += offset
                guard NSMaxRange(range) <= column.length else { continue }
                let active = i == find.findState.activeMatchIndex
                if active { activeMatch = range }
                mark(range, NSColor.findHighlightColor.withAlphaComponent(active ? 0.62 : 0.26))
            }
        }
        restore()
        redisplayTextSurfaces()
    }

    func reveal() {
        if let activeMatch { scrollRangeToVisible(activeMatch) }
    }

    func restore() {
        guard isSelectable else { return }
        let selection = owner?.selection
        let range = selection?.side == side ? selection?.range(file: file, hunk: hunk, length: column.length) : nil
        let desired = range ?? NSRange(location: 0, length: 0)
        if selectedRange() != desired { setSelectedRange(desired) }
    }

    override func drawBackground(in rect: NSRect) {
        let colors = SplitDiffColors.NS.self
        for band in bands where band.y + band.height > rect.minY {
            if band.y > rect.maxY { break }
            let area = NSRect(x: 0, y: band.y, width: bounds.width, height: band.height)
            let y = band.y + 1
            guard let index = band.line else {
                colors.emptyCell.setFill()
                area.fill()
                if let note = band.note {
                    (note as NSString).draw(at: NSPoint(x: gutter, y: y), withAttributes: [.font: codeFont, .foregroundColor: NSColor.secondaryLabelColor])
                }
                continue
            }
            let row = column.lines[index].source
            let removed = row.kind == .removed
            if removed || row.kind == .added {
                (removed ? colors.removedRow : colors.addedRow).setFill()
                area.fill()
                (removed ? colors.removedGutter : colors.addedGutter).setFill()
                NSRect(x: 0, y: band.y, width: gutter, height: band.height).fill()
                ((row.parentMarkers ?? (removed ? "−" : "+")) as NSString).draw(at: NSPoint(x: gutter + 4, y: y),
                    withAttributes: [.font: codeFont, .foregroundColor: removed ? NSColor.systemRed : NSColor.systemGreen])
            }
            func number(_ value: Int?, right: CGFloat) {
                guard let value else { return }
                let text = String(value) as NSString
                let width = text.size(withAttributes: [.font: codeFont]).width
                text.draw(at: NSPoint(x: right - width - 5, y: y), withAttributes: [.font: codeFont, .foregroundColor: NSColor.paneSecondaryLabel])
            }
            if side != .new { number(row.oldLineNumber, right: numberWidth) }
            if side != .old { number(row.newLineNumber, right: gutter) }
        }
        super.drawBackground(in: rect)
    }

    override func viewWillMove(toSuperview newSuperview: NSView?) {
        if newSuperview == nil, let window, window.firstResponder === self,
           let owner, owner.selection != nil, let table = owner.table, table.window === window {
            window.makeFirstResponder(table)
        }
        super.viewWillMove(toSuperview: newSuperview)
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        addCursorRect(NSRect(x: 0, y: 0, width: gutter, height: bounds.height), cursor: .arrow)
    }

    func hit(_ point: NSPoint, whole: Bool) -> NSRange {
        let end = NSRange(location: point.y < 0 ? 0 : column.length, length: 0)
        guard point.y >= 0, let band = bands.first(where: { $0.y + $0.height > point.y }) else { return end }
        guard let index = band.line else { return NSRange(location: band.boundary, length: 0) }
        let range = column.lines[index].range
        if whole { return range }
        if point.y >= band.y + band.natural + 1 { return NSRange(location: NSMaxRange(range), length: 0) }
        let offset = characterIndexForInsertion(at: point)
        return NSRange(location: min(NSMaxRange(range) - 1, max(range.location, offset)), length: 0)
    }

    override func mouseDown(with event: NSEvent) {
        guard let owner, isSelectable, !owner.patch.occluded, let window else { return }
        window.makeFirstResponder(self)
        let point = convert(event.locationInWindow, from: nil)
        let whole = point.x < gutter || event.clickCount >= 3
        var range = hit(point, whole: whole)
        if event.clickCount == 2 && !whole && range.location < column.length {
            range = selectionRange(forProposedRange: range, granularity: .selectByWord)
        }
        let previous = owner.selection
        let extend = event.modifierFlags.contains(.shift) && previous?.fileID == file && previous?.side == side
        let anchor = extend ? previous?.anchor : nil
        let start = anchor ?? DiffSelection.Position(hunk, range.location)
        let end = DiffSelection.Position(hunk, NSMaxRange(range))
        let initial = DiffSelection(fileID: file, side: side, anchor: start, head: end < start ? .init(hunk, range.location) : end)
        owner.set(initial)
        owner.dragging = true
        defer { owner.finishDrag() }
        var location: NSPoint?
        while true {
            let deadline = location == nil ? Date.distantFuture : Date(timeIntervalSinceNow: 0.035)
            if let next = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp], until: deadline, inMode: .eventTracking, dequeue: true) {
                if next.type == .leftMouseUp { break }
                location = next.locationInWindow
            }
            if let location {
                owner.drag(location, initial: initial, reverseAnchor: extend ? start : end, whole: whole)
            }
        }
    }

    override func selectAll(_ sender: Any?) {
        guard let owner, !owner.patch.occluded else { return }
        let hunks = owner.patch.document.files[file].hunks
        guard let last = hunks.last else { return }
        owner.set(.init(fileID: file, side: side, anchor: .init(0, 0),
                        head: .init(hunks.count - 1, DiffColumn(last, side: side).length)))
    }

    override func keyDown(with event: NSEvent) {
        guard let owner, !owner.patch.occluded else { return }
        if event.keyCode == 53 { owner.set(nil); return }
        if event.forwardToUnifiedInput() { return }
        let extending = event.modifierFlags.contains(.shift)
        let selection = owner.selection.flatMap { $0.fileID == file && $0.side == side ? $0 : nil }
        if !extending, let selection, selection.anchor != selection.head,
           !event.modifierFlags.contains(.option), !event.modifierFlags.contains(.command),
           event.keyCode == 123 || event.keyCode == 124 {
            let end = event.keyCode == 123 ? min(selection.anchor, selection.head) : max(selection.anchor, selection.head)
            owner.set(.init(fileID: file, side: side, anchor: end, head: end))
            owner.focusHead()
            return
        }
        let current = selection?.head ?? .init(hunk, selectedRange().location)
        guard let active = owner.code(file: file, hunk: current.hunk, side: side) else { return }
        let anchor = extending ? selection?.anchor ?? current : current
        active.setSelectedRange(NSRange(location: current.offset, length: 0))
        active.interpretKeyEvents([event])
        let result = active.selectedRange()
        var next = DiffSelection.Position(current.hunk, result.location < current.offset ? result.location : NSMaxRange(result))
        if next == current, [123, 124, 125, 126].contains(event.keyCode) {
            let forward = event.keyCode == 124 || event.keyCode == 125
            let hunks = owner.patch.document.files[file].hunks
            var index = current.hunk + (forward ? 1 : -1)
            while hunks.indices.contains(index) {
                let column = DiffColumn(hunks[index], side: side)
                if let line = forward ? column.lines.first : column.lines.last {
                    let firstCharacter = line.source.text.first?.utf16.count ?? 1
                    next = .init(index, forward ? firstCharacter : NSMaxRange(line.range) - 1)
                    break
                }
                index += forward ? 1 : -1
            }
        }
        guard next != current else {
            active.restore()
            return
        }
        owner.set(.init(fileID: file, side: side, anchor: extending ? anchor : next, head: next))
        owner.focusHead()
    }

    override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        if item.action == #selector(copyOld(_:)) || item.action == #selector(copyNew(_:)) {
            guard let owner, !owner.patch.occluded, let selection = owner.selection,
                  selection.fileID == file, selection.side == side,
                  owner.patch.document.files.indices.contains(file) else { return false }
            let format: DiffSelection.Format = item.action == #selector(copyOld(_:)) ? .old : .new
            return !selection.copy(owner.patch.document.files[file], as: format).isEmpty
        }
        if item.action == #selector(copy(_:)) {
            guard let owner, !owner.patch.occluded, let selection = owner.selection,
                  selection.fileID == file, selection.side == side else { return false }
            return selection.anchor != selection.head
        }
        return super.validateUserInterfaceItem(item)
    }

    override func copy(_ sender: Any?) { write(.plain) }
    @objc private func copyOld(_ sender: Any?) { write(.old) }
    @objc private func copyNew(_ sender: Any?) { write(.new) }
    @objc private func copyDiff(_ sender: Any?) { write(.diff) }

    private func write(_ format: DiffSelection.Format) {
        guard let owner, let selection = owner.selection,
              selection.fileID == file, selection.side == side else { return }
        owner.copySelection(as: format)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard let owner, !owner.patch.occluded else { return nil }
        window?.makeFirstResponder(self)
        let menu = NSMenu()
        func add(_ title: String, _ action: Selector) {
            menu.addItem(withTitle: title, action: action, keyEquivalent: "").target = self
        }
        if let selection = owner.selection, selection.fileID == file, selection.side == side,
           selection.anchor != selection.head {
            add("Copy", #selector(copy(_:)))
            if side == .unified {
                if !owner.patch.document.files[file].hunks.contains(where: { $0.header.hasPrefix("@@@") }) {
                    add("Copy New Code", #selector(copyNew(_:)))
                    add("Copy Old Code", #selector(copyOld(_:)))
                }
                add("Copy as Diff", #selector(copyDiff(_:)))
            }
        }
        add("Select All", #selector(selectAll(_:)))
        return menu
    }
}
