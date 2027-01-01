#if os(iOS)
import EditorCore
import PreWorkspaceUI
import SwiftUI
import UIKit

/// A `.diff` or `.patch` file's Preview: the patch in the Mac's Split or Unified layout.
/// Git diffs use the same view once local Git arrives on iPad.
struct DiffPreview: View {
    let text: String
    let prefersSplit: Bool
    @State private var document: SplitDiffDocument?

    var body: some View {
        Group {
            if let document {
                // Files without text hunks (renames, binaries) still show their headers.
                if document.files.contains(where: { !$0.hunks.isEmpty || $0.displayPath != nil }) {
                    DiffDocumentView(document: document, prefersSplit: prefersSplit)
                } else {
                    ContentUnavailableView("No Changes to Show", systemImage: "plusminus",
                                           description: Text("This file has no diff hunks."))
                }
            } else {
                ProgressView()
            }
        }
        .task(id: text) {
            let parsed = await Task.detached { [text] in
                // Plain `diff -u` output has no `diff ` line before its first file.
                let headed = text.split(separator: "\n", omittingEmptySubsequences: false).contains { $0.hasPrefix("diff ") }
                return SplitDiffDocument.parse(text, insideFile: !headed)
            }.value
            if !Task.isCancelled { document = parsed }
        }
    }
}

struct DiffHunkActions {
    let primaryTitle: String
    let primarySystemImage: String
    let onPrimary: (Int) -> Void
    let onDiscard: ((Int) -> Void)?
}

/// A diff with its find bar.
struct DiffDocumentView: View {
    let document: SplitDiffDocument
    let prefersSplit: Bool
    var hunkActions: DiffHunkActions? = nil
    @StateObject private var find = SegmentedFindController()

    var body: some View {
        FindPane(find, title: "Find in Diff") {
            DiffTable(document: document, prefersSplit: prefersSplit, hunkActions: hunkActions, find: find,
                      highlights: find.highlightRevision, scrollRequest: find.scrollRequest)
        }
    }
}

private struct DiffTable: UIViewRepresentable {
    let document: SplitDiffDocument
    let prefersSplit: Bool
    let hunkActions: DiffHunkActions?
    let find: SegmentedFindController
    let highlights: Int
    let scrollRequest: Int

    func makeUIView(context: Context) -> DiffTableView {
        let view = DiffTableView()
        view.find = find
        view.shownScrollRequest = scrollRequest
        find.structuredSegments = { [weak view] in view.map { $0.document.findSegments(split: $0.split) } ?? [] }
        return view
    }

    func updateUIView(_ view: DiffTableView, context: Context) {
        view.update(document: document, prefersSplit: prefersSplit, hunkActions: hunkActions)
        view.showMatches(highlights: highlights, scrollRequest: scrollRequest)
    }
}

private enum DiffColors {
    static func adaptive(_ light: UIColor, _ dark: UIColor) -> UIColor {
        UIColor { $0.userInterfaceStyle == .dark ? dark : light }
    }
    static let removedRow = adaptive(.systemRed.withAlphaComponent(0.10), .systemRed.withAlphaComponent(0.15))
    static let removedGutter = adaptive(.systemRed.withAlphaComponent(0.16), .systemRed.withAlphaComponent(0.22))
    static let removedHighlight = adaptive(.systemRed.withAlphaComponent(0.26), .systemRed.withAlphaComponent(0.36))
    static let addedRow = adaptive(.systemGreen.withAlphaComponent(0.10), .systemGreen.withAlphaComponent(0.15))
    static let addedGutter = adaptive(.systemGreen.withAlphaComponent(0.16), .systemGreen.withAlphaComponent(0.22))
    static let addedHighlight = adaptive(.systemGreen.withAlphaComponent(0.26), .systemGreen.withAlphaComponent(0.36))
    static let emptyCell = adaptive(.label.withAlphaComponent(0.03), .label.withAlphaComponent(0.045))
    static let hunkHeader = adaptive(UIColor(red: 0, green: 0.52, blue: 0.62, alpha: 0.08), .systemCyan.withAlphaComponent(0.11))
    static func match(isActive: Bool) -> UIColor { .findHighlightColor.withAlphaComponent(isActive ? 0.62 : 0.26) }
    static let fileHeader = adaptive(.secondarySystemBackground, .paneInputBackground)
}

/// Both layouts in one table: file headers, hunk headers and one row per hunk. Hunk rows are
/// laid out with TextKit 2 only when they come on screen. Selection follows the Mac's rules
/// (`DiffSelection`): it stays on the starting side, can cross hunks within one file, and
/// copies only source text.
final class DiffTableView: UITableView, UITableViewDataSource, UITableViewDelegate, @preconcurrency UIEditMenuInteractionDelegate {
    enum Item: Hashable {
        case preamble(Int)
        case file(Int)
        case header(file: Int, hunk: Int)
        case hunk(file: Int, hunk: Int)
    }

    private(set) var document = SplitDiffDocument(preamble: [], files: [], hasSplitContent: false)
    private var prefersSplit = true
    private var hunkActions: DiffHunkActions?
    private(set) var split = false
    private var items: [Item] = []
    private var layouts: [Int: DiffHunkLayout] = [:]
    private var builtWidth: CGFloat = -1
    let codeFont = UIFont.monospacedSystemFont(ofSize: UIFont.preferredFont(forTextStyle: .body).pointSize, weight: .regular)

    var selection: DiffSelection? {
        didSet { layouts.values.forEach { $0.columns.forEach { $0.setNeedsDisplay() } } }
    }
    private var drag: (initial: DiffSelection, reverseAnchor: DiffSelection.Position, whole: Bool)?
    /// The dragging finger or pointer in content coordinates.
    private var dragPoint: CGPoint?
    private var menuPoint: CGPoint = .zero
    private var displayLink: CADisplayLink?
    private lazy var editMenu = UIEditMenuInteraction(delegate: self)
    weak var find: SegmentedFindController?
    private var shownHighlights = 0
    var shownScrollRequest = 0

    init() {
        super.init(frame: .zero, style: .plain)
        backgroundColor = .clear
        dataSource = self
        delegate = self
        separatorStyle = .none
        allowsSelection = false
        estimatedRowHeight = 80
        register(UITableViewCell.self, forCellReuseIdentifier: "label")
        register(DiffHunkHeaderCell.self, forCellReuseIdentifier: "hunkHeader")
        register(DiffHunkCell.self, forCellReuseIdentifier: "hunk")
        addInteraction(editMenu)

        let direct = [NSNumber(value: UITouch.TouchType.direct.rawValue), NSNumber(value: UITouch.TouchType.pencil.rawValue)]
        // A pointer drag selects; fingers scroll, and select after a long press.
        panGestureRecognizer.allowedTouchTypes = direct
        let pointer = UIPanGestureRecognizer(target: self, action: #selector(pointerDrag(_:)))
        pointer.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.indirectPointer.rawValue)]
        addGestureRecognizer(pointer)
        let press = UILongPressGestureRecognizer(target: self, action: #selector(longPress(_:)))
        press.minimumPressDuration = 0.35
        press.allowedTouchTypes = direct
        addGestureRecognizer(press)
        let triple = UITapGestureRecognizer(target: self, action: #selector(tripleTap(_:)))
        triple.numberOfTapsRequired = 3
        let double = UITapGestureRecognizer(target: self, action: #selector(doubleTap(_:)))
        double.numberOfTapsRequired = 2
        double.require(toFail: triple)
        let single = UITapGestureRecognizer(target: self, action: #selector(singleTap(_:)))
        single.require(toFail: double)
        let secondary = UITapGestureRecognizer(target: self, action: #selector(secondaryClick(_:)))
        secondary.buttonMaskRequired = .secondary
        // UIKit ignores the button mask for direct touches, so without this a finger tap counts
        // as a secondary click and reopens the menu instead of clearing the selection.
        secondary.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.indirectPointer.rawValue)]
        [triple, double, single, secondary].forEach(addGestureRecognizer)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    // MARK: Content

    func update(document next: SplitDiffDocument, prefersSplit prefers: Bool, hunkActions actions: DiffHunkActions? = nil) {
        let actionsChanged = (actions == nil) != (hunkActions == nil) || actions?.primaryTitle != hunkActions?.primaryTitle
        hunkActions = actions
        guard next != document || prefers != prefersSplit || actionsChanged else { return }
        if next != document, let current = selection,
           !next.files.indices.contains(current.fileID) || !document.files.indices.contains(current.fileID)
            || next.files[current.fileID] != document.files[current.fileID] {
            selection = nil
        }
        document = next
        prefersSplit = prefers
        rebuild()
    }

    override func layoutSubviews() {
        if bounds.width != builtWidth, drag == nil { rebuild() }
        super.layoutSubviews()
    }

    private func rebuild() {
        builtWidth = bounds.width
        let nextSplit = prefersSplit && document.hasSplitContent && Double(bounds.width) >= SplitDiffDocument.splitMinimumWidth
        if nextSplit != split, let current = selection, document.files.indices.contains(current.fileID) {
            selection = current.mapped(document.files[current.fileID], split: nextSplit)
        }
        split = nextSplit
        var next: [Item] = document.preamble.indices.map(Item.preamble)
        for file in document.files {
            if file.displayPath != nil || document.files.count > 1 { next.append(.file(file.id)) }
            for hunk in file.hunks {
                next.append(.header(file: file.id, hunk: hunk.id))
                next.append(.hunk(file: file.id, hunk: hunk.id))
            }
        }
        let first = indexPathsForVisibleRows?.first
        let delta = first.map { contentOffset.y - rectForRow(at: $0).minY } ?? 0
        let anchor = first.flatMap { items.indices.contains($0.row) ? items[$0.row] : nil }
        items = next
        layouts.removeAll()
        reloadData()
        // Split and Unified search different text. After this update, which mustn't change the find bar's state.
        DispatchQueue.main.async { [weak find] in
            if let find, find.findState.isPresented { find.updateFindMatches(jumpToNearest: false) }
        }
        if let anchor, let row = items.firstIndex(of: anchor) {
            layoutIfNeeded()
            setContentOffset(CGPoint(x: 0, y: rectForRow(at: IndexPath(row: row, section: 0)).minY + delta), animated: false)
        }
    }

    // MARK: Find

    func showMatches(highlights: Int, scrollRequest: Int) {
        if highlights != shownHighlights {
            shownHighlights = highlights
            layouts.values.forEach { $0.columns.forEach { $0.setNeedsDisplay() } }
            let lines = (indexPathsForVisibleRows ?? []).filter { if case .hunk = items[$0.row] { false } else { true } }
            if !lines.isEmpty { reconfigureRows(at: lines) }
        }
        if scrollRequest != shownScrollRequest {
            shownScrollRequest = scrollRequest
            // Opening the bar resizes the table first.
            DispatchQueue.main.async { [weak self] in self?.revealMatch() }
        }
    }

    private func revealMatch() {
        guard let id = find?.activeMatchTarget?.base as? SplitDiffSegmentID else { return }
        let item: Item
        switch id {
        case .preamble(let index): item = .preamble(index)
        case .fileHeader(let file): item = .file(file)
        case .hunkHeader(let file, let hunk): item = .header(file: file, hunk: hunk)
        case .cell(let file, let hunk, _, _), .unifiedHunk(let file, let hunk): item = .hunk(file: file, hunk: hunk)
        case .top, .bottom: return
        }
        layoutIfNeeded()
        guard let row = items.firstIndex(of: item) else { return }
        let path = IndexPath(row: row, section: 0)
        // Rows not laid out yet have estimated heights, so the first jump can land short.
        for _ in 0..<3 {
            let frame = rectForRow(at: path)
            let y = frame.minY + (layout(at: row)?.activeMatchY ?? frame.height / 2)
            let visible = bounds.inset(by: adjustedContentInset)
            if y > visible.minY + 30, y < visible.maxY - 30 { return }
            let top = -adjustedContentInset.top
            let end = max(top, contentSize.height - bounds.height + adjustedContentInset.bottom)
            setContentOffset(CGPoint(x: 0, y: min(end, max(top, y - bounds.height * 0.4))), animated: false)
            layoutIfNeeded()
        }
    }

    private func mark(_ text: NSMutableAttributedString, _ id: SplitDiffSegmentID) {
        for match in find?.matches(in: id) ?? [] where NSMaxRange(match.range) <= text.length {
            text.addAttribute(.backgroundColor, value: DiffColors.match(isActive: match.isActive), range: match.range)
        }
    }

    func layout(at row: Int) -> DiffHunkLayout? {
        guard case .hunk(let file, let hunk) = items[row] else { return nil }
        if let cached = layouts[row] { return cached }
        if layouts.count > 300 {
            let visible = (indexPathsForVisibleRows ?? []).map(\.row)
            let low = (visible.min() ?? 0) - 40, high = (visible.max() ?? 0) + 40
            layouts = layouts.filter { (low...high).contains($0.key) }
        }
        let made = DiffHunkLayout(owner: self, file: file, hunk: hunk, split: split, width: bounds.width)
        layouts[row] = made
        return made
    }

    func numberOfSections(in tableView: UITableView) -> Int { 1 }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { items.count }

    func tableView(_ tableView: UITableView, heightForRowAt indexPath: IndexPath) -> CGFloat {
        layout(at: indexPath.row)?.height ?? UITableView.automaticDimension
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let item = items[indexPath.row]
        if case .hunk = item, let layout = layout(at: indexPath.row),
           let cell = dequeueReusableCell(withIdentifier: "hunk", for: indexPath) as? DiffHunkCell {
            cell.show(layout)
            return cell
        }
        if case .header(let file, let hunk) = item, let actions = hunkActions,
           let cell = dequeueReusableCell(withIdentifier: "hunkHeader", for: indexPath) as? DiffHunkHeaderCell {
            let section = document.files[file].hunks[hunk]
            let text = NSMutableAttributedString(string: String(section.header.prefix(section.fragmentLength)), attributes: [
                .font: codeFont, .foregroundColor: UIColor(GitToneColors.fragment)
            ])
            text.append(NSAttributedString(string: String(section.header.dropFirst(section.fragmentLength)), attributes: [
                .font: codeFont, .foregroundColor: UIColor.paneSecondaryLabel
            ]))
            mark(text, .hunkHeader(file: file, hunk: hunk))
            let omitted = document.files[file].omittedLines(before: hunk).map { "\($0) \($0 == 1 ? "line" : "lines") omitted" }
            cell.configure(header: text, omitted: omitted, hunkIndex: hunk, actions: actions)
            return cell
        }
        let cell = dequeueReusableCell(withIdentifier: "label", for: indexPath)
        var content = UIListContentConfiguration.cell()
        content.textProperties.numberOfLines = 1
        content.textProperties.lineBreakMode = .byTruncatingMiddle
        content.secondaryTextProperties.color = .paneSecondaryLabel
        content.secondaryTextProperties.font = .preferredFont(forTextStyle: .caption1)
        content.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 5, leading: 10, bottom: 5, trailing: 10)
        var background = UIBackgroundConfiguration.clear()
        switch item {
        case .preamble(let index):
            let line = document.preamble[index]
            content.textProperties.numberOfLines = 0
            content.textProperties.lineBreakMode = .byCharWrapping
            let text = NSMutableAttributedString(string: line.text.isEmpty ? " " : line.text, attributes: [
                .font: codeFont,
                .foregroundColor: GitToneColors.color(line.tone).map(UIColor.init) ?? .paneLabel
            ])
            mark(text, .preamble(index))
            content.attributedText = text
        case .file(let file):
            let section = document.files[file]
            let text = NSMutableAttributedString(string: section.displayPath ?? "File \(file + 1)", attributes: [
                .font: UIFont.monospacedSystemFont(ofSize: UIFont.preferredFont(forTextStyle: .callout).pointSize, weight: .semibold),
                .foregroundColor: UIColor.paneLabel
            ])
            let badges = [section.statusLabel, section.isBinary ? "Binary" : nil, section.modeChange].compactMap { $0 }
            if !badges.isEmpty {
                text.append(NSAttributedString(string: "  " + badges.joined(separator: " · "), attributes: [
                    .font: UIFont.preferredFont(forTextStyle: .caption1), .foregroundColor: UIColor.paneSecondaryLabel
                ]))
            }
            if section.displayPath != nil { mark(text, .fileHeader(file)) }
            content.attributedText = text
            content.directionalLayoutMargins.top = 18
            content.directionalLayoutMargins.bottom = 6
            background.backgroundColor = DiffColors.fileHeader
        case .header(let file, let hunk):
            let section = document.files[file].hunks[hunk]
            let text = NSMutableAttributedString(string: String(section.header.prefix(section.fragmentLength)), attributes: [
                .font: codeFont, .foregroundColor: UIColor(GitToneColors.fragment)
            ])
            text.append(NSAttributedString(string: String(section.header.dropFirst(section.fragmentLength)), attributes: [
                .font: codeFont, .foregroundColor: UIColor.paneSecondaryLabel
            ]))
            mark(text, .hunkHeader(file: file, hunk: hunk))
            content.attributedText = text
            content.textProperties.lineBreakMode = .byTruncatingTail
            if let count = document.files[file].omittedLines(before: hunk) {
                content.secondaryText = "\(count) \(count == 1 ? "line" : "lines") omitted"
            }
            content.prefersSideBySideTextAndSecondaryText = false
            background.backgroundColor = DiffColors.hunkHeader
        case .hunk:
            break
        }
        cell.contentConfiguration = content
        cell.backgroundConfiguration = background
        return cell
    }

    // MARK: Selection

    private struct Target {
        let hunk: Int
        let column: DiffColumnView
        let local: CGPoint
    }

    /// The column at a point inside a hunk row, for presses.
    private func target(at point: CGPoint) -> Target? {
        guard let row = indexPathForRow(at: point)?.row, case .hunk(_, let hunk) = items[row],
              let layout = layout(at: row) else { return nil }
        let column = layout.columns.first { point.x < $0.frame.maxX } ?? layout.columns.last!
        let top = rectForRow(at: IndexPath(row: row, section: 0)).minY
        return Target(hunk: hunk, column: column, local: CGPoint(x: point.x - column.frame.minX, y: point.y - top))
    }

    /// The nearest hunk of `file` for a drag point, clamped to the visible rows like the Mac.
    private func target(dragging point: CGPoint, file: Int, side: DiffColumn.Side) -> Target? {
        let y = min(bounds.maxY - 1, max(bounds.minY + adjustedContentInset.top, point.y))
        let row = indexPathForRow(at: CGPoint(x: 1, y: y))?.row ?? (y > 0 ? items.count : 0)
        let hunks = document.files[file].hunks
        guard let first = items.firstIndex(of: .hunk(file: file, hunk: 0)), !hunks.isEmpty else { return nil }
        // Hunk headers and code alternate within a file.
        let index = min(hunks.count - 1, max(0, (row - first + 1) / 2))
        guard let hunkRow = items.firstIndex(of: .hunk(file: file, hunk: index)),
              let column = layout(at: hunkRow)?.columns.first(where: { $0.side == side }) else { return nil }
        let top = rectForRow(at: IndexPath(row: hunkRow, section: 0)).minY
        return Target(hunk: index, column: column, local: CGPoint(x: point.x - column.frame.minX, y: y - top))
    }

    @discardableResult
    private func begin(at point: CGPoint, words: Bool, lines: Bool, extend: Bool) -> Bool {
        guard let target = target(at: point), target.column.bands.column.length > 0 else { return false }
        let whole = lines || target.local.x < target.column.gutter
        var range = target.column.hit(target.local, whole: whole)
        if words && !whole { range = target.column.wordRange(at: range.location) }
        let started = DiffSelection.begin(file: target.column.file, side: target.column.side, hunk: target.hunk,
                                          range: range, extending: extend ? selection : nil)
        selection = started.selection
        drag = (started.selection, started.reverseAnchor, whole)
        menuPoint = point
        _ = becomeFirstResponder()
        return true
    }

    private func moveDrag() {
        guard let drag, let point = dragPoint,
              let target = target(dragging: point, file: drag.initial.fileID, side: drag.initial.side) else { return }
        let range = target.column.hit(target.local, whole: drag.whole)
        selection = drag.initial.dragged(to: target.hunk, range: range, reverseAnchor: drag.reverseAnchor)
        menuPoint = point
    }

    private func startDragging(_ point: CGPoint) {
        dragPoint = point
        panGestureRecognizer.isEnabled = false
        let link = CADisplayLink(target: self, selector: #selector(autoscroll))
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    private func endDragging(showMenu: Bool) {
        displayLink?.invalidate()
        displayLink = nil
        dragPoint = nil
        drag = nil
        panGestureRecognizer.isEnabled = true
        if bounds.width != builtWidth { setNeedsLayout() }
        if showMenu { presentMenu() }
    }

    /// Scrolls while the drag rests near or beyond the top or bottom edge.
    @objc private func autoscroll() {
        guard let point = dragPoint else { return }
        let inset: CGFloat = 24
        let top = bounds.minY + adjustedContentInset.top + inset, bottom = bounds.maxY - inset
        let distance = point.y < top ? point.y - top : point.y > bottom ? point.y - bottom : 0
        guard distance != 0 else { return }
        let minY = -adjustedContentInset.top
        let maxY = max(minY, contentSize.height - bounds.height + adjustedContentInset.bottom)
        let y = min(maxY, max(minY, contentOffset.y + min(50, max(-50, distance * 0.3))))
        guard y != contentOffset.y else { return }
        dragPoint?.y += y - contentOffset.y
        contentOffset.y = y
        layoutIfNeeded()
        moveDrag()
    }

    @objc private func pointerDrag(_ gesture: UIPanGestureRecognizer) {
        let location = gesture.location(in: self)
        switch gesture.state {
        case .began:
            let translation = gesture.translation(in: self)
            let start = CGPoint(x: location.x - translation.x, y: location.y - translation.y)
            guard begin(at: start, words: false, lines: false, extend: gesture.modifierFlags.contains(.shift)) else {
                gesture.state = .cancelled
                return
            }
            startDragging(location)
            moveDrag()
        case .changed:
            dragPoint = location
            moveDrag()
        case .ended, .cancelled, .failed:
            if drag != nil { endDragging(showMenu: false) }
        default: break
        }
    }

    @objc private func longPress(_ gesture: UILongPressGestureRecognizer) {
        let location = gesture.location(in: self)
        switch gesture.state {
        case .began:
            guard begin(at: location, words: true, lines: false, extend: false) else { return }
            startDragging(location)
        case .changed:
            guard drag != nil else { return }
            dragPoint = location
            moveDrag()
        case .ended, .cancelled, .failed:
            if drag != nil { endDragging(showMenu: gesture.state == .ended) }
        default: break
        }
    }

    @objc private func singleTap(_ gesture: UITapGestureRecognizer) {
        let point = gesture.location(in: self)
        if gesture.buttonMask.isEmpty, !gesture.modifierFlags.contains(.shift),
           let selection, let target = target(at: point), target.local.x >= target.column.gutter,
           selection.side == target.column.side,
           let range = selection.range(file: target.column.file, hunk: target.hunk, length: target.column.bands.column.length),
           NSLocationInRange(target.column.hit(target.local, whole: false).location, range) {
            menuPoint = point
            presentMenu()
            return
        }
        editMenu.dismissMenu()
        // A click in the line numbers selects the line and Shift extends. A click in code leaves an
        // empty selection there, as on the Mac, so Shift-click and ⌘A work from it.
        if begin(at: point, words: false, lines: false, extend: gesture.modifierFlags.contains(.shift)) {
            endDragging(showMenu: true)
        } else {
            selection = nil
        }
    }

    @objc private func doubleTap(_ gesture: UITapGestureRecognizer) {
        if begin(at: gesture.location(in: self), words: true, lines: false, extend: false) { endDragging(showMenu: true) }
    }

    @objc private func tripleTap(_ gesture: UITapGestureRecognizer) {
        if begin(at: gesture.location(in: self), words: false, lines: true, extend: false) { endDragging(showMenu: true) }
    }

    @objc private func secondaryClick(_ gesture: UITapGestureRecognizer) {
        menuPoint = gesture.location(in: self)
        _ = becomeFirstResponder()
        presentMenu(evenIfEmpty: true)
    }

    private var hasSelectedText: Bool { selection.map { $0.anchor != $0.head } == true }

    private func presentMenu(evenIfEmpty: Bool = false) {
        guard evenIfEmpty || hasSelectedText else { return }
        editMenu.presentEditMenu(with: UIEditMenuConfiguration(identifier: nil, sourcePoint: menuPoint))
    }

    func editMenuInteraction(_ interaction: UIEditMenuInteraction, menuFor configuration: UIEditMenuConfiguration,
                             suggestedActions: [UIMenuElement]) -> UIMenu? {
        var actions: [UIMenuElement] = []
        if let selection, hasSelectedText, document.files.indices.contains(selection.fileID) {
            let file = document.files[selection.fileID]
            func action(_ title: String, _ format: DiffSelection.Format) -> UIAction {
                let action = UIAction(title: title) { [weak self] _ in self?.copySelection(as: format) }
                if selection.copy(file, as: format).isEmpty { action.attributes = .disabled }
                return action
            }
            actions.append(action("Copy", .plain))
            if selection.side == .unified {
                if !file.hunks.contains(where: { $0.header.hasPrefix("@@@") }) {
                    actions.append(action("Copy New Code", .new))
                    actions.append(action("Copy Old Code", .old))
                }
                actions.append(action("Copy as Diff", .diff))
            }
        }
        if selection != nil || target(at: menuPoint) != nil {
            actions.append(UIAction(title: "Select All", attributes: .keepsMenuPresented) { [weak self] _ in
                self?.selectAllCode()
                self?.editMenu.reloadVisibleMenu()
            })
        }
        return actions.isEmpty ? nil : UIMenu(children: actions)
    }

    func copySelection(as format: DiffSelection.Format = .plain) {
        guard let selection, document.files.indices.contains(selection.fileID) else { return }
        let value = selection.copy(document.files[selection.fileID], as: format)
        if !value.isEmpty { UIPasteboard.general.string = value }
    }

    /// Select All covers the current file and side, or the column under the menu.
    private func selectAllCode() {
        if let selection, document.files.indices.contains(selection.fileID) {
            self.selection = DiffSelection.all(document.files[selection.fileID], side: selection.side)
        } else if let target = target(at: menuPoint), document.files.indices.contains(target.column.file) {
            selection = DiffSelection.all(document.files[target.column.file], side: target.column.side)
        }
    }

    override var canBecomeFirstResponder: Bool { true }

    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        if action == #selector(copy(_:)) { return hasSelectedText }
        if action == #selector(selectAll(_:)) { return selection != nil || target(at: menuPoint) != nil }
        return super.canPerformAction(action, withSender: sender)
    }

    override func copy(_ sender: Any?) { copySelection() }

    override func selectAll(_ sender: Any?) { selectAllCode() }

    override var keyCommands: [UIKeyCommand]? {
        // Without a selection, Esc closes the find bar or the popup.
        selection == nil ? nil : [UIKeyCommand(input: UIKeyCommand.inputEscape, modifierFlags: [], action: #selector(clearSelection))]
    }

    @objc private func clearSelection() {
        editMenu.dismissMenu()
        selection = nil
    }
}

/// One hunk's columns, measured together so Split rows line up.
@MainActor
final class DiffHunkLayout {
    let columns: [DiffColumnView]
    let height: CGFloat

    init(owner: DiffTableView, file: Int, hunk: Int, split: Bool, width: CGFloat) {
        let section = owner.document.files[file]
        let source = section.hunks[hunk]
        let font = owner.codeFont
        let count = split ? source.rows.count : source.unifiedRows.count
        let columnWidth = max(1, split ? floor((width - 25) / 2) : width - 24)
        var heights = Array(repeating: ceil(font.lineHeight) + 2, count: count)
        let digit = ("0" as NSString).size(withAttributes: [.font: font]).width
        let sides: [DiffColumn.Side] = split ? [.old, .new] : [.unified]
        columns = sides.map { side in
            let view = DiffColumnView(bands: DiffHunkBands(source, side: side), file: file, hunk: hunk, font: font,
                                      numberWidth: CGFloat(section.lineNumberWidth) * digit + 12,
                                      markWidth: max(18, CGFloat(source.unifiedRows.first?.parentMarkers?.count ?? 1) * font.pointSize + 6))
            view.owner = owner
            view.frame = CGRect(x: side == .new ? 13 + columnWidth : 12, y: 0, width: columnWidth, height: 1)
            view.measure(&heights)
            return view
        }
        height = heights.reduce(0, +)
        for view in columns {
            view.frame.size.height = height
            view.align(heights)
        }
    }
}

extension DiffHunkLayout {
    /// The middle of the current Find match, from the top of the hunk.
    var activeMatchY: CGFloat? { columns.lazy.compactMap(\.activeMatchY).first }
}

final class DiffHunkCell: UITableViewCell {
    private var layout: DiffHunkLayout?
    private let divider = UIView()

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        backgroundColor = .clear
        selectionStyle = .none
        divider.backgroundColor = .separator
        contentView.addSubview(divider)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func show(_ next: DiffHunkLayout) {
        guard next !== layout else { return }
        layout?.columns.forEach { if $0.superview === contentView { $0.removeFromSuperview() } }
        layout = next
        next.columns.forEach(contentView.addSubview)
        divider.isHidden = next.columns.count < 2
        if let first = next.columns.first { divider.frame = CGRect(x: first.frame.maxX, y: 0, width: 1, height: next.height) }
    }
}

/// One side of a hunk drawn straight from a TextKit 2 layout: row shading, line numbers,
/// markers, intraline highlights, the selection, then the code.
final class DiffColumnView: UIView {
    weak var owner: DiffTableView?
    private(set) var bands: DiffHunkBands
    let file: Int
    let hunk: Int
    var side: DiffColumn.Side { bands.side }
    private let font: UIFont
    private let numberWidth: CGFloat
    private let markWidth: CGFloat
    private let storage = NSTextContentStorage()
    private let manager = NSTextLayoutManager()
    private let text: NSString
    var gutter: CGFloat { numberWidth * (side == .unified ? 2 : 1) }
    private var textX: CGFloat { gutter + markWidth }

    init(bands: DiffHunkBands, file: Int, hunk: Int, font: UIFont, numberWidth: CGFloat, markWidth: CGFloat) {
        self.bands = bands
        self.file = file
        self.hunk = hunk
        self.font = font
        self.numberWidth = numberWidth
        self.markWidth = markWidth
        text = bands.text as NSString
        super.init(frame: .zero)
        isOpaque = false
        backgroundColor = .clear
        contentMode = .redraw
        storage.addTextLayoutManager(manager)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    private func paragraphStyle(spacing: CGFloat = 0) -> NSParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byCharWrapping
        style.paragraphSpacing = spacing
        return style
    }

    /// Lays out every line at the column's width to find its wrapped height.
    func measure(_ heights: inout [CGFloat]) {
        let container = NSTextContainer(size: CGSize(width: max(16, frame.width - textX - 8), height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        manager.textContainer = container
        storage.attributedString = NSAttributedString(string: text as String, attributes: [
            .font: font, .foregroundColor: UIColor.paneLabel, .paragraphStyle: paragraphStyle()
        ])
        var natural: [Int: CGFloat] = [:]
        manager.enumerateTextLayoutFragments(from: manager.documentRange.location, options: [.ensuresLayout]) { fragment in
            let offset = self.offset(fragment.rangeInElement.location)
            // The final paragraph also gets an empty line fragment for the end of the text.
            let lines = fragment.textLineFragments.filter { $0.characterRange.length > 0 }
            if let first = lines.first, let last = lines.last {
                natural[offset] = last.typographicBounds.maxY - first.typographicBounds.minY
            }
            return true
        }
        bands.measure(natural, into: &heights)
    }

    func align(_ heights: [CGFloat]) {
        let spacing = bands.align(heights)
        let text = NSMutableAttributedString(string: self.text as String, attributes: [
            .font: font, .foregroundColor: UIColor.paneLabel, .paragraphStyle: paragraphStyle()
        ])
        for (range, value) in spacing {
            text.addAttribute(.paragraphStyle, value: paragraphStyle(spacing: value), range: range)
        }
        storage.attributedString = text
        manager.ensureLayout(for: manager.documentRange)
        accessibilityElements = bands.bands.compactMap { band -> UIAccessibilityElement? in
            guard let index = band.line else { return nil }
            let row = bands.column.lines[index].source
            let element = UIAccessibilityElement(accessibilityContainer: self)
            element.accessibilityFrameInContainerSpace = CGRect(x: 0, y: band.y, width: bounds.width, height: band.height)
            element.accessibilityTraits = .staticText
            let change = row.kind == .added ? "Added" : row.kind == .removed ? "Removed" : "Unchanged"
            let column = side == .old ? "Before, " : side == .new ? "After, " : ""
            let number = side == .old ? row.oldLineNumber : row.newLineNumber ?? row.oldLineNumber
            element.accessibilityLabel = column + change + (number.map { ", line \($0)" } ?? "")
            element.accessibilityValue = row.text.isEmpty ? "Blank line" : row.text
            return element
        }
    }

    private func offset(_ location: NSTextLocation) -> Int {
        storage.offset(from: storage.documentRange.location, to: location)
    }

    private func textRange(_ range: NSRange) -> NSTextRange? {
        guard let start = storage.location(storage.documentRange.location, offsetBy: range.location),
              let end = storage.location(start, offsetBy: range.length) else { return nil }
        return NSTextRange(location: start, end: end)
    }

    func hit(_ point: CGPoint, whole: Bool) -> NSRange {
        bands.hit(y: point.y, whole: whole) { characterOffset(at: point) }
    }

    private func characterOffset(at point: CGPoint) -> Int {
        let local = CGPoint(x: point.x - textX, y: point.y - bands.top)
        guard let fragment = manager.textLayoutFragment(for: local) else { return local.y < 0 ? 0 : bands.column.length }
        let base = offset(fragment.rangeInElement.location)
        let frame = fragment.layoutFragmentFrame
        let inside = CGPoint(x: local.x - frame.minX, y: local.y - frame.minY)
        let lines = fragment.textLineFragments
        guard let line = lines.first(where: { $0.typographicBounds.maxY > inside.y }) ?? lines.last else { return base }
        let index = line.characterIndex(for: CGPoint(x: inside.x - line.typographicBounds.minX,
                                                     y: inside.y - line.typographicBounds.minY))
        return index == NSNotFound ? base : base + index
    }

    /// The word (or single character) at `offset`, never including the line break.
    func wordRange(at offset: Int) -> NSRange {
        guard offset < text.length, text.character(at: offset) != 10 else { return NSRange(location: offset, length: 0) }
        let line = text.lineRange(for: NSRange(location: offset, length: 0))
        var found = text.rangeOfComposedCharacterSequence(at: offset)
        text.enumerateSubstrings(in: line, options: .byWords) { _, range, _, stop in
            if NSLocationInRange(offset, range) {
                found = range
                stop.pointee = true
            }
        }
        return found
    }

    private func fill(_ range: NSRange, _ color: UIColor) {
        guard let textRange = textRange(range) else { return }
        color.setFill()
        manager.enumerateTextSegments(in: textRange, type: .selection, options: []) { _, rect, _, _ in
            UIRectFill(rect.offsetBy(dx: self.textX, dy: self.bands.top))
            return true
        }
    }

    private var findMatches: [(range: NSRange, isActive: Bool)] {
        owner?.find?.matches(in: bands, file: file, hunk: hunk) ?? []
    }

    var activeMatchY: CGFloat? {
        guard let match = findMatches.first(where: \.isActive), let range = textRange(match.range) else { return nil }
        var y: CGFloat?
        manager.enumerateTextSegments(in: range, type: .selection, options: [.rangeNotRequired]) { _, rect, _, _ in
            y = rect.midY + self.bands.top
            return false
        }
        return y
    }

    override func draw(_ rect: CGRect) {
        guard let context = UIGraphicsGetCurrentContext() else { return }
        let number: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: UIColor.paneSecondaryLabel]
        for band in bands.bands where band.y + band.height > rect.minY {
            if band.y > rect.maxY { break }
            let area = CGRect(x: 0, y: band.y, width: bounds.width, height: band.height)
            let y = band.y + 1
            guard let index = band.line else {
                DiffColors.emptyCell.setFill()
                UIRectFill(area)
                if let note = band.note {
                    (note as NSString).draw(at: CGPoint(x: gutter, y: y), withAttributes: number)
                }
                continue
            }
            let row = bands.column.lines[index].source
            let removed = row.kind == .removed
            if removed || row.kind == .added {
                (removed ? DiffColors.removedRow : DiffColors.addedRow).setFill()
                UIRectFill(area)
                (removed ? DiffColors.removedGutter : DiffColors.addedGutter).setFill()
                UIRectFill(CGRect(x: 0, y: band.y, width: gutter, height: band.height))
                ((row.parentMarkers ?? (removed ? "−" : "+")) as NSString).draw(at: CGPoint(x: gutter + 4, y: y), withAttributes: [
                    .font: font, .foregroundColor: removed ? UIColor.systemRed : UIColor.systemGreen
                ])
            }
            func draw(_ value: Int?, right: CGFloat) {
                guard let value else { return }
                let label = String(value) as NSString
                let width = label.size(withAttributes: number).width
                label.draw(at: CGPoint(x: right - width - 5, y: y), withAttributes: number)
            }
            if side != .new { draw(row.oldLineNumber, right: numberWidth) }
            if side != .old { draw(row.newLineNumber, right: gutter) }
        }
        for line in bands.column.lines {
            guard let highlight = line.source.highlightRange else { continue }
            var range = NSRange(highlight, in: line.source.text)
            range.location += line.range.location
            fill(range, line.source.kind == .removed ? DiffColors.removedHighlight : DiffColors.addedHighlight)
        }
        for match in findMatches { fill(match.range, DiffColors.match(isActive: match.isActive)) }
        if let owner, let selection = owner.selection, selection.side == side,
           let range = selection.range(file: file, hunk: hunk, length: bands.column.length), range.length > 0 {
            fill(range, tintColor.withAlphaComponent(0.3))
        }
        let visible = CGRect(x: 0, y: rect.minY - bands.top, width: bounds.width, height: rect.height)
        manager.enumerateTextLayoutFragments(from: manager.documentRange.location, options: [.ensuresLayout]) { fragment in
            let frame = fragment.layoutFragmentFrame
            if frame.minY > visible.maxY { return false }
            if frame.maxY >= visible.minY {
                fragment.draw(at: CGPoint(x: frame.minX + self.textX, y: frame.minY + self.bands.top), in: context)
            }
            return true
        }
    }
}

private final class DiffHunkHeaderCell: UITableViewCell {
    private let headerLabel = UILabel()
    private let omittedLabel = UILabel()
    private let primaryButton = UIButton(type: .system)
    private let discardButton = UIButton(type: .system)
    private var hunkIndex = 0
    private var actions: DiffHunkActions?

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        selectionStyle = .none
        backgroundColor = DiffColors.hunkHeader
        contentView.backgroundColor = DiffColors.hunkHeader

        headerLabel.numberOfLines = 1
        headerLabel.lineBreakMode = .byTruncatingTail
        headerLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        omittedLabel.font = .preferredFont(forTextStyle: .caption1)
        omittedLabel.textColor = .paneSecondaryLabel
        omittedLabel.numberOfLines = 1

        var primaryConfig = UIButton.Configuration.plain()
        primaryConfig.contentInsets = NSDirectionalEdgeInsets(top: 4, leading: 8, bottom: 4, trailing: 8)
        primaryConfig.imagePadding = 4
        primaryButton.configuration = primaryConfig
        primaryButton.setContentHuggingPriority(.required, for: .horizontal)
        primaryButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        primaryButton.addTarget(self, action: #selector(primaryTapped), for: .touchUpInside)

        var discardConfig = UIButton.Configuration.plain()
        discardConfig.contentInsets = NSDirectionalEdgeInsets(top: 4, leading: 6, bottom: 4, trailing: 6)
        discardConfig.image = UIImage(systemName: "arrow.uturn.backward.circle")
        discardConfig.baseForegroundColor = .systemRed
        discardButton.configuration = discardConfig
        discardButton.accessibilityLabel = "Discard Hunk"
        discardButton.setContentHuggingPriority(.required, for: .horizontal)
        discardButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        discardButton.addTarget(self, action: #selector(discardTapped), for: .touchUpInside)

        let textStack = UIStackView(arrangedSubviews: [headerLabel, omittedLabel])
        textStack.axis = .vertical
        textStack.spacing = 2

        let row = UIStackView(arrangedSubviews: [textStack, primaryButton, discardButton])
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = 6
        row.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 10),
            row.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -8),
            row.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 4),
            row.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -4),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func configure(header: NSAttributedString, omitted: String?, hunkIndex: Int, actions: DiffHunkActions) {
        self.hunkIndex = hunkIndex
        self.actions = actions
        headerLabel.attributedText = header
        omittedLabel.text = omitted
        omittedLabel.isHidden = omitted == nil
        var config = primaryButton.configuration ?? .plain()
        config.title = actions.primaryTitle
        config.image = UIImage(systemName: actions.primarySystemImage)
        config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var out = incoming
            out.font = UIFont.preferredFont(forTextStyle: .caption1)
            return out
        }
        primaryButton.configuration = config
        discardButton.isHidden = actions.onDiscard == nil
    }

    @objc private func primaryTapped() { actions?.onPrimary(hunkIndex) }
    @objc private func discardTapped() { actions?.onDiscard?(hunkIndex) }
}
#endif
