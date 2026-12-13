import AppKit
import EditorCore
import SwiftUI

/// A unified hunk stays one selectable text view. The table keeps offsets for every section,
/// but creates text views and measures wrapping only for the visible sections.
struct UnifiedPatchTable: NSViewRepresentable {
    let document: SplitDiffDocument
    let items: [SplitDiffSegmentID]
    let findController: SegmentedFindController
    let outlineController: DiffOutlineController
    let highlightRevision: Int
    let findRequest: Int
    let outlineRequest: Int
    let content: (SplitDiffSegmentID) -> AnyView
    @Environment(\.isOccludedByPopup) private var occluded

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        let table = NSTableView()
        table.headerView = nil
        table.backgroundColor = .clear
        table.style = .plain
        table.intercellSpacing = .zero
        table.selectionHighlightStyle = .none
        let column = NSTableColumn(identifier: .init("patch"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.dataSource = context.coordinator
        table.delegate = context.coordinator
        scroll.documentView = table
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let table = scroll.documentView as? NSTableView else { return }
        let coordinator = context.coordinator
        let previous = coordinator.patch
        coordinator.patch = self
        if document != previous.document {
            coordinator.heights.removeAll()
            coordinator.anchor = nil
            table.reloadData()
        } else if highlightRevision != previous.highlightRevision || occluded != previous.occluded || findRequest != previous.findRequest {
            let range = table.rows(in: table.visibleRect)
            if range.length > 0 { table.reloadData(forRowIndexes: IndexSet(integersIn: range.location..<NSMaxRange(range)), columnIndexes: [0]) }
        }
        if outlineRequest != previous.outlineRequest {
            switch outlineController.pendingTarget {
            case .top: coordinator.jump(.top, table: table)
            case .bottom: coordinator.jump(.bottom, table: table)
            case .segment(let id): coordinator.jump(id, table: table)
            default: break
            }
        } else if findRequest != previous.findRequest, let id = findController.activeMatchTarget?.base as? SplitDiffSegmentID {
            coordinator.jump(id, table: table)
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSTableViewDelegate, NSTableViewDataSource {
        var patch: UnifiedPatchTable
        var heights: [Int: CGFloat] = [:]
        var anchor: Int?
        private var pending = IndexSet()
        private let identifier = NSUserInterfaceItemIdentifier("diff section")

        init(_ patch: UnifiedPatchTable) { self.patch = patch }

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
            let content = AnyView(patch.content(item)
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
            heights.removeAll()
            table.reloadData()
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
