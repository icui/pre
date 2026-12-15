import AppKit
import EditorCore
import SwiftUI

/// Both layouts share one scroll view. The table keeps offsets for every section,
/// but creates text views and measures wrapping only for the visible sections.
struct PatchTable: NSViewRepresentable {
    let layout: DiffLayoutMode
    let font = NSFont.monospacedSystemFont(ofSize: NSFont.preferredFont(forTextStyle: .body).pointSize, weight: .regular)
    let document: SplitDiffDocument
    let items: [SplitDiffSegmentID]
    let findController: SegmentedFindController
    let outlineController: DiffOutlineController
    let highlightRevision: Int
    let findRequest: Int
    let outlineRequest: Int
    let content: (SplitDiffSegmentID) -> AnyView
    @Environment(\.isOccludedByPopup) var occluded

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        let table = PatchTableView()
        table.coordinator = context.coordinator
        table.headerView = nil
        table.backgroundColor = .clear
        table.style = .plain
        table.intercellSpacing = .zero
        table.selectionHighlightStyle = .none
        let column = NSTableColumn(identifier: .init("patch"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        context.coordinator.table = table
        table.dataSource = context.coordinator
        table.delegate = context.coordinator
        scroll.documentView = table
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let table = scroll.documentView as? NSTableView else { return }
        let coordinator = context.coordinator
        let previous = coordinator.patch
        coordinator.update(self, table: table)
        if outlineRequest != previous.outlineRequest {
            switch outlineController.pendingTarget {
            case .top: coordinator.jump(.top, table: table)
            case .bottom: coordinator.jump(.bottom, table: table)
            case .segment(let id): coordinator.jump(id, table: table)
            default: break
            }
        } else if findRequest != previous.findRequest, let id = findController.activeMatchTarget?.base as? SplitDiffSegmentID {
            let target: SplitDiffSegmentID
            if case .cell(let file, let hunk, _, _) = id { target = .unifiedHunk(file: file, hunk: hunk) }
            else { target = id }
            coordinator.jump(target, table: table)
            DispatchQueue.main.async { [weak coordinator] in coordinator?.visible { $0.reveal() } }
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSTableViewDelegate, NSTableViewDataSource {
        weak var table: NSTableView?
        var selection: DiffSelection?
        var dragging = false
        private var resizedDuringDrag = false
        var deferred: PatchTable?
        private let hunkID = NSUserInterfaceItemIdentifier("native hunk")

        func finishDrag() {
            dragging = false
            if let deferred, let table {
                self.deferred = nil
                update(deferred, table: table)
            }
            if resizedDuringDrag, let table {
                resizedDuringDrag = false
                reload(table)
            }
        }

        func visible(_ action: (DiffCodeView) -> Void) {
            guard let table else { return }
            let rows = table.rows(in: table.visibleRect)
            for row in rows.location..<NSMaxRange(rows) {
                if let view = table.view(atColumn: 0, row: row, makeIfNecessary: false) as? SplitHunkNSView {
                    view.columns.forEach(action)
                }
            }
        }

        func update(_ next: PatchTable, table: NSTableView) {
            if dragging {
                deferred = next
                return
            }
            let previous = patch
            patch = next
            let changed = next.document != previous.document
            if changed || next.layout != previous.layout || next.font != previous.font {
                if let current = selection {
                    let file = current.fileID
                    if !next.document.files.indices.contains(file) || next.document.files[file] != previous.document.files[file] {
                        selection = nil
                    } else if next.layout != previous.layout {
                        selection = current.mapped(next.document.files[file], split: next.layout == .split)
                    }
                }
                reload(table)
            } else if next.highlightRevision != previous.highlightRevision || next.occluded != previous.occluded || next.findRequest != previous.findRequest {
                visible { $0.refresh() }
                let rows = table.rows(in: table.visibleRect)
                let headers = IndexSet((rows.location..<NSMaxRange(rows)).filter {
                    if case .unifiedHunk = patch.items[$0] { return false }
                    return true
                })
                table.reloadData(forRowIndexes: headers, columnIndexes: [0])
            }
        }

        func reload(_ table: NSTableView) {
            let focused = (table.window?.firstResponder as? DiffCodeView)?.owner === self || table.window?.firstResponder === table
            let first = table.rows(in: table.visibleRect).location
            let delta = first < table.numberOfRows ? table.visibleRect.minY - table.rect(ofRow: first).minY : 0
            heights.removeAll()
            anchor = nil
            table.reloadData()
            if first < table.numberOfRows {
                table.scroll(NSPoint(x: 0, y: table.rect(ofRow: first).minY + delta))
            }
            if focused && selection != nil {
                DispatchQueue.main.async { [weak self] in self?.focusHead() }
            }
        }

        var canCopy: Bool {
            !patch.occluded && selection.map { $0.anchor != $0.head } == true
        }

        func copySelection(as format: DiffSelection.Format = .plain) {
            guard !patch.occluded, let selection,
                  patch.document.files.indices.contains(selection.fileID) else { return }
            let value = selection.copy(patch.document.files[selection.fileID], as: format)
            guard !value.isEmpty else { return }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(value, forType: .string)
        }

        func set(_ next: DiffSelection?) {
            selection = next
            visible { $0.restore() }
        }

        func code(file: Int, hunk: Int, side: DiffColumn.Side) -> DiffCodeView? {
            guard let table, let index = patch.items.firstIndex(of: .unifiedHunk(file: file, hunk: hunk)),
                  let view = table.view(atColumn: 0, row: index, makeIfNecessary: true) as? SplitHunkNSView else { return nil }
            return view.columns.first { $0.side == side }
        }

        func focusHead() {
            guard let selection, !patch.occluded,
                  let view = code(file: selection.fileID, hunk: selection.head.hunk, side: selection.side) else { return }
            view.window?.makeFirstResponder(view)
            view.restore()
            view.scrollRangeToVisible(NSRange(location: selection.head.offset, length: 0))
        }

        func drag(_ location: NSPoint, initial: DiffSelection, reverseAnchor: DiffSelection.Position, whole: Bool) {
            guard let table, !patch.occluded else { return }
            let point = table.convert(location, from: nil)
            let viewport = table.visibleRect
            let distance = point.y - min(viewport.maxY, max(viewport.minY, point.y))
            if distance != 0 {
                table.scroll(NSPoint(x: 0, y: viewport.minY + min(100, max(-100, distance * 0.6))))
                table.layoutSubtreeIfNeeded()
            }
            let y = min(table.visibleRect.maxY - 1, max(table.visibleRect.minY, table.convert(location, from: nil).y))
            let row = table.row(at: NSPoint(x: 1, y: y))
            let file = initial.fileID
            let hunks = patch.document.files[file].hunks
            guard let first = patch.items.firstIndex(of: .unifiedHunk(file: file, hunk: 0)) else { return }
            // Hunk headers and code alternate within a file.
            let effectiveRow = row >= 0 ? row : (y > 0 ? table.numberOfRows : 0)
            let index = min(hunks.count - 1, max(0, (effectiveRow - first + 1) / 2))
            guard let view = code(file: file, hunk: index, side: initial.side) else { return }
            let range = view.hit(view.convert(NSPoint(x: point.x, y: y), from: table), whole: whole)
            let start = DiffSelection.Position(index, range.location)
            let reverse = start < initial.anchor
            set(.init(fileID: file, side: initial.side, anchor: reverse ? reverseAnchor : initial.anchor,
                      head: reverse ? start : .init(index, NSMaxRange(range))))
            if view.isSelectable { table.window?.makeFirstResponder(view) }
        }

        var patch: PatchTable
        var heights: [Int: CGFloat] = [:]
        var anchor: Int?
        private var pending = IndexSet()
        private let identifier = NSUserInterfaceItemIdentifier("diff section")

        init(_ patch: PatchTable) { self.patch = patch }

        func numberOfRows(in tableView: NSTableView) -> Int { patch.items.count }

        func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { false }

        func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
            if let height = heights[row] { return height }
            switch patch.items[row] {
            case .unifiedHunk(let file, let hunk):
                return CGFloat(max(1, patch.document.files[file].hunks[hunk].unifiedRows.count)) * 18
            case .top, .bottom: return 12
            case .fileHeader: return 38
            case .hunkHeader: return 26
            default: return 18
            }
        }

        func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
            let width = max(1, (column?.width ?? tableView.bounds.width) - 24)
            let item = patch.items[row]
            if case .unifiedHunk(let file, let hunk) = item {
                let view = tableView.makeView(withIdentifier: hunkID, owner: self) as? SplitHunkNSView ?? SplitHunkNSView()
                view.identifier = hunkID
                view.configure(self, file: file, hunk: hunk, width: width + 24)
                if view.height != self.tableView(tableView, heightOfRow: row) {
                    heights[row] = view.height
                    invalidate(row, in: tableView)
                }
                return view
            }
            let section = patch.content(item)
            let document = patch.document
            let content = AnyView(VStack(spacing: 0) {
                if case .hunkHeader(let file, let hunk) = item,
                   let count = document.files[file].omittedLines(before: hunk) {
                    Text("\(count) \(count == 1 ? "line" : "lines") omitted")
                        .font(.caption).foregroundStyle(.secondary).padding(.vertical, 3)
                        .textSelection(.disabled)
                }
                section
            }
                .id(item)
                .popupSafeTextSelection()
                .forwardReadOnlyTyping()
                .environment(\.isOccludedByPopup, patch.occluded)
                .frame(width: width, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 12)
                .onGeometryChange(for: CGFloat.self) { ceil($0.size.height) } action: { [weak self, weak tableView] height in
                    guard let self, let tableView, height > 0, self.patch.items.indices.contains(row),
                          self.patch.items[row] == item, height != self.tableView(tableView, heightOfRow: row) else { return }
                    self.heights[row] = height
                    self.invalidate(row, in: tableView)
                })
            let view: NSHostingView<AnyView>
            if let reused = tableView.makeView(withIdentifier: identifier, owner: self) as? NSHostingView<AnyView> {
                reused.rootView = content
                view = reused
            } else {
                view = NSHostingView(rootView: content)
                view.identifier = identifier
            }
            return view
        }

        func tableViewColumnDidResize(_ notification: Notification) {
            guard let table = notification.object as? NSTableView else { return }
            if dragging { resizedDuringDrag = true } else { reload(table) }
        }

        private func invalidate(_ row: Int, in table: NSTableView) {
            let scheduled = !pending.isEmpty
            pending.insert(row)
            guard !scheduled else { return }
            DispatchQueue.main.async { [weak self, weak table] in
                guard let self, let table else { return }
                let changed = self.pending.intersection(IndexSet(integersIn: 0..<table.numberOfRows))
                self.pending.removeAll()
                NSAnimationContext.runAnimationGroup { context in
                    context.duration = 0
                    table.noteHeightOfRows(withIndexesChanged: changed)
                }
                if let anchor = self.anchor, anchor < table.numberOfRows {
                    table.scroll(NSPoint(x: 0, y: table.rect(ofRow: anchor).minY))
                }
                self.anchor = nil
            }
        }

        func jump(_ target: SplitDiffSegmentID, table: NSTableView) {
            guard let index = patch.items.firstIndex(of: target) else { return }
            anchor = index
            table.scroll(NSPoint(x: 0, y: table.rect(ofRow: index).minY))
            table.layoutSubtreeIfNeeded()
            DispatchQueue.main.async { [weak self, weak table] in
                guard let self, let table, self.anchor == index else { return }
                table.scroll(NSPoint(x: 0, y: table.rect(ofRow: index).minY))
                if self.pending.isEmpty { self.anchor = nil }
            }
        }
    }
}

/// Keeps copy, select-all, Esc and arrow-key routing alive when the focused hunk scrolls offscreen.
final class PatchTableView: NSTableView {
    weak var coordinator: PatchTable.Coordinator?

    override var acceptsFirstResponder: Bool { true }

    override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        if item.action == #selector(NSText.copy(_:)) {
            return coordinator?.canCopy == true
        }
        if item.action == #selector(NSResponder.selectAll(_:)) {
            return coordinator?.selection != nil && coordinator?.patch.occluded == false
        }
        return super.validateUserInterfaceItem(item)
    }

    @objc func copy(_ sender: Any?) {
        coordinator?.copySelection()
    }

    override func selectAll(_ sender: Any?) {
        guard let coordinator, !coordinator.patch.occluded, let selection = coordinator.selection,
              coordinator.patch.document.files.indices.contains(selection.fileID) else { return }
        let hunks = coordinator.patch.document.files[selection.fileID].hunks
        guard let last = hunks.last else { return }
        coordinator.set(.init(fileID: selection.fileID, side: selection.side, anchor: .init(0, 0),
                              head: .init(hunks.count - 1, DiffColumn(last, side: selection.side).length)))
    }

    override func keyDown(with event: NSEvent) {
        guard let coordinator, !coordinator.patch.occluded else { return }
        if event.keyCode == 53, coordinator.selection != nil {
            coordinator.set(nil)
            return
        }
        if event.forwardToUnifiedInput() { return }
        if [123, 124, 125, 126].contains(event.keyCode), coordinator.selection != nil {
            coordinator.focusHead()
            if let code = window?.firstResponder as? DiffCodeView {
                code.keyDown(with: event)
                return
            }
        }
        super.keyDown(with: event)
    }
}
