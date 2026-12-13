import AppKit
import EditorCore
import SwiftUI

/// User preference for diff views across Pre. When set to `.split`, wide panes render a
/// GitHub-style two-column layout and narrow panes/popups automatically fall back to unified.
enum DiffLayoutMode: String, CaseIterable {
    case split
    case unified

    /// Minimum pane width (in points) required to render two columns comfortably.
    static let splitMinimumWidth: CGFloat = 760

    static func from(_ settings: ResolvedSettings) -> DiffLayoutMode {
        DiffLayoutMode(rawValue: settings.string(for: .editorDiffLayout)) ?? .split
    }
}

/// Adaptive light/dark colors for GitHub-style split and unified diffs.
enum SplitDiffColors {
    enum NS {
        static let removedRow = adaptiveNS(
            light: NSColor.systemRed.withAlphaComponent(0.10),
            dark: NSColor.systemRed.withAlphaComponent(0.15)
        )
        static let removedGutter = adaptiveNS(
            light: NSColor.systemRed.withAlphaComponent(0.16),
            dark: NSColor.systemRed.withAlphaComponent(0.22)
        )
        static let removedHighlight = adaptiveNS(
            light: NSColor.systemRed.withAlphaComponent(0.26),
            dark: NSColor.systemRed.withAlphaComponent(0.36)
        )
        static let addedRow = adaptiveNS(
            light: NSColor.systemGreen.withAlphaComponent(0.10),
            dark: NSColor.systemGreen.withAlphaComponent(0.15)
        )
        static let addedGutter = adaptiveNS(
            light: NSColor.systemGreen.withAlphaComponent(0.16),
            dark: NSColor.systemGreen.withAlphaComponent(0.22)
        )
        static let addedHighlight = adaptiveNS(
            light: NSColor.systemGreen.withAlphaComponent(0.26),
            dark: NSColor.systemGreen.withAlphaComponent(0.36)
        )
        static let emptyCell = adaptiveNS(
            light: NSColor.labelColor.withAlphaComponent(0.03),
            dark: NSColor.labelColor.withAlphaComponent(0.045)
        )
        static let hunkHeader = adaptiveNS(
            light: NSColor(srgbRed: 0, green: 0.52, blue: 0.62, alpha: 0.08),
            dark: NSColor.systemCyan.withAlphaComponent(0.11)
        )
        static let fileHeader = adaptiveNS(
            light: NSColor.windowBackgroundColor.withAlphaComponent(0.75),
            dark: NSColor.controlBackgroundColor.withAlphaComponent(0.45)
        )

        private static func adaptiveNS(light: NSColor, dark: NSColor) -> NSColor {
            NSColor(name: nil) { appearance in
                appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
            }
        }
    }

    static let removedRow = Color(nsColor: NS.removedRow)
    static let removedGutter = Color(nsColor: NS.removedGutter)
    static let removedHighlight = Color(nsColor: NS.removedHighlight)
    static let addedRow = Color(nsColor: NS.addedRow)
    static let addedGutter = Color(nsColor: NS.addedGutter)
    static let addedHighlight = Color(nsColor: NS.addedHighlight)
    static let emptyCell = Color(nsColor: NS.emptyCell)
    static let hunkHeader = Color(nsColor: NS.hunkHeader)
    static let fileHeader = Color(nsColor: NS.fileHeader)
    static let divider = Color(nsColor: .separatorColor).opacity(0.65)
    static let border = Color(nsColor: .separatorColor).opacity(0.55)
}

/// Hosts a GitHub-style diff in either two-column (Split) or single-column (Unified) layout
/// with ⌘F Find, falling back to `SearchablePatchView` for patches without standard hunks.
struct DiffPatchView: View {
    let document: SplitDiffDocument
    let unifiedText: AttributedString
    let entryID: SmartEntry.ID
    var title: String = "Find in Diff"
    var prefersFileOutline: Bool = false
    @ObservedObject var window: WorkspaceWindowModel

    private var prefersSplit: Bool {
        DiffLayoutMode.from(window.settings) == .split
    }

    var body: some View {
        GeometryReader { geometry in
            if document.hasSplitContent {
                let effectiveLayout: DiffLayoutMode = (prefersSplit
                    && geometry.size.width >= DiffLayoutMode.splitMinimumWidth)
                    ? .split
                    : .unified
                SearchableSplitDiffView(
                    document: document,
                    layout: effectiveLayout,
                    entryID: entryID,
                    title: title,
                    prefersFileOutline: prefersFileOutline,
                    window: window
                )
            } else {
                SearchablePatchView(
                    text: unifiedText,
                    entryID: entryID,
                    title: title,
                    window: window
                )
            }
        }
    }
}

// MARK: - Searchable Diff (Split & Unified)

/// Segment IDs for `SegmentedFindController` in split and unified diffs.
enum SplitDiffSegmentID: Hashable {
    case top
    case bottom
    /// Scroll-only ID of a Split row. It sits on the lazy stack's direct child, because
    /// `ScrollViewReader` can't find an ID deeper inside a row that isn't drawn yet.
    case row(file: Int, hunk: Int, row: Int)

    case preamble(Int)
    case fileHeader(Int)
    case hunkHeader(file: Int, hunk: Int)
    case cell(file: Int, hunk: Int, row: Int, isRight: Bool)
    case unifiedHunk(file: Int, hunk: Int)

    static func scrollItems(_ document: SplitDiffDocument, layout: DiffLayoutMode) -> [Self] {
        var items: [Self] = [.top]
        items.append(contentsOf: document.preamble.indices.map(Self.preamble))
        for file in document.files {
            if file.displayPath != nil || document.files.count > 1 { items.append(.fileHeader(file.id)) }
            for hunk in file.hunks {
                items.append(.hunkHeader(file: file.id, hunk: hunk.id))
                switch layout {
                case .split:
                    items.append(contentsOf: hunk.rows.map { .row(file: file.id, hunk: hunk.id, row: $0.id) })
                case .unified:
                    items.append(.unifiedHunk(file: file.id, hunk: hunk.id))
                }
            }
        }
        items.append(.bottom)
        return items
    }

}

/// Scrolls to a find match. A unified hunk's text view reveals its own match. Unanimated, because
/// animating across a lazy stack draws every row on the way.
@MainActor
func scrollToDiffMatch(_ target: AnyHashable, using proxy: ScrollViewProxy) {
    guard let segment = target.base as? SplitDiffSegmentID else { return }
    switch segment {
    case .unifiedHunk:
        break
    case .cell(let file, let hunk, let row, _):
        proxy.scrollTo(SplitDiffSegmentID.row(file: file, hunk: hunk, row: row), anchor: .center)
    default:
        proxy.scrollTo(segment, anchor: .center)
    }
}

private struct SearchableSplitDiffView: View {
    let document: SplitDiffDocument
    let layout: DiffLayoutMode
    let entryID: SmartEntry.ID
    let title: String
    let prefersFileOutline: Bool
    @ObservedObject var window: WorkspaceWindowModel
    @StateObject private var findController = SegmentedFindController()
    @StateObject private var outlineController = DiffOutlineController()

    var body: some View {
        SearchableSplitDiffContent(
            document: document,
            layout: layout,
            title: title,
            items: SplitDiffSegmentID.scrollItems(document, layout: layout),
            prefersFileOutline: prefersFileOutline,
            findController: findController,
            findState: findController.findState,
            outlineController: outlineController
        )
        .registerPaneFind(findController, entryID: entryID, in: window)
        .registerDiffOutline(outlineController, entryID: entryID, in: window)
    }
}

private struct SearchableSplitDiffContent: View {
    let document: SplitDiffDocument
    let layout: DiffLayoutMode
    let title: String
    let items: [SplitDiffSegmentID]
    let prefersFileOutline: Bool
    @ObservedObject var findController: SegmentedFindController
    @ObservedObject var findState: EditorFindState
    @ObservedObject var outlineController: DiffOutlineController

    var body: some View {
        let _ = findController.highlightRevision
        VStack(spacing: 0) {
            if findState.isPresented {
                EditorFindBar(buffer: findController, state: findState, title: title)
                Divider()
            }
            if layout == .unified {
                UnifiedPatchTable(document: document, items: items, findController: findController,
                                  outlineController: outlineController, highlightRevision: findController.highlightRevision,
                                  findRequest: findController.scrollRequest, outlineRequest: outlineController.scrollRequest) { item in
                    AnyView(patchItem(item))
                }
            } else {
                ScrollViewReader { proxy in
                    ScrollView(.vertical) {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(items, id: \.self) { item in
                                patchItem(item)
                            }
                        }
                        .padding(12)
                        .popupSafeTextSelection()
                        .forwardReadOnlyTyping()
                    }
                    .onChange(of: findController.scrollRequest) {
                        if let target = findController.activeMatchTarget {
                            scrollToDiffMatch(target, using: proxy)
                        }
                    }
                    .onChange(of: outlineController.scrollRequest) {
                        guard let target = outlineController.pendingTarget else { return }
                        switch target {
                        case .top:
                            proxy.scrollTo(SplitDiffSegmentID.top, anchor: .top)
                        case .bottom:
                            proxy.scrollTo(SplitDiffSegmentID.bottom, anchor: .bottom)
                        case .segment(let segment):
                            proxy.scrollTo(segment, anchor: .top)
                        default:
                            break
                        }
                    }
                }
            }
        }
        .onAppear {
            syncSegments()
            syncOutline()
        }
        .onChange(of: document) {
            syncSegments()
            syncOutline()
            if findState.isPresented {
                findController.updateFindMatches(jumpToNearest: false)
            }
        }
        .onChange(of: layout) {
            syncSegments()
            if findState.isPresented {
                findController.updateFindMatches(jumpToNearest: false)
            }
        }
    }

    @ViewBuilder
    private func patchItem(_ item: SplitDiffSegmentID) -> some View {
        switch item {
        case .top, .bottom:
            Color.clear.frame(height: 1)
        case .preamble(let index):
            SplitDiffPreambleLine(line: document.preamble[index], index: index, findController: findController)
                .padding(.horizontal, 4)
        case .fileHeader(let index):
            let file = document.files[index]
            SplitDiffFileHeader(file: file, path: file.displayPath ?? "File \(index + 1)", findController: findController)
                .padding(.top, 12)
        case .hunkHeader(let file, let hunk):
            let section = document.files[file].hunks[hunk]
            SplitDiffHunkHeaderRow(header: section.header, fragmentLength: section.fragmentLength,
                                   segmentID: item, findController: findController)
                .overlay(alignment: .bottom) { SplitDiffColors.divider.frame(height: 1) }
        case .row(let file, let hunk, let row):
            let section = document.files[file]
            SplitDiffRowView(row: section.hunks[hunk].rows[row], fileID: file, hunkID: hunk,
                             lineNumberWidth: section.lineNumberWidth, findController: findController)
        case .unifiedHunk(let file, let hunk):
            let section = document.files[file]
            UnifiedHunkTextView(rows: section.hunks[hunk].unifiedRows, lineNumberWidth: section.lineNumberWidth,
                                segmentID: item, findController: findController, scrollRequest: findController.scrollRequest)
        case .cell:
            EmptyView() // Find addresses individual cells in the scrollable row.
        }
    }

    private func syncOutline() {
        outlineController.onShowFind = { [weak findController] query in
            findController?.presentFind(query: query)
        }
        outlineController.update(from: document, prefersFileOutline: prefersFileOutline)
    }

    private func syncSegments() {
        let doc = document
        let currentLayout = layout
        findController.structuredSegments = {
            var segments: [SegmentedFindController.Segment] = []
            for (idx, line) in doc.preamble.enumerated() where !line.text.isEmpty {
                segments.append(.init(id: SplitDiffSegmentID.preamble(idx), text: line.text))
            }
            for file in doc.files {
                if let path = file.displayPath {
                    segments.append(.init(id: SplitDiffSegmentID.fileHeader(file.id), text: path))
                }
                for hunk in file.hunks {
                    segments.append(.init(
                        id: SplitDiffSegmentID.hunkHeader(file: file.id, hunk: hunk.id),
                        text: hunk.header
                    ))
                    switch currentLayout {
                    case .split:
                        for row in hunk.rows {
                            if let left = row.left, !left.text.isEmpty {
                                segments.append(.init(
                                    id: SplitDiffSegmentID.cell(file: file.id, hunk: hunk.id, row: row.id, isRight: false),
                                    text: left.text
                                ))
                            }
                            if let right = row.right, !right.text.isEmpty {
                                segments.append(.init(
                                    id: SplitDiffSegmentID.cell(file: file.id, hunk: hunk.id, row: row.id, isRight: true),
                                    text: right.text
                                ))
                            }
                        }
                    case .unified:
                        let joined = hunk.unifiedRows.map(\.text).joined(separator: "\n")
                        if !joined.isEmpty {
                            segments.append(.init(
                                id: SplitDiffSegmentID.unifiedHunk(file: file.id, hunk: hunk.id),
                                text: joined
                            ))
                        }
                    }
                }
            }
            return segments
        }
    }
}

// MARK: - Shared Building Blocks

private struct SplitDiffPreambleLine: View {
    let line: SplitDiffDocument.PreambleLine
    let index: Int
    let findController: SegmentedFindController

    var body: some View {
        var text = AttributedString(line.text.isEmpty ? " " : line.text)
        let _ = { text.foregroundColor = GitColors.color(line.tone) }()
        Text(findController.highlighted(text, id: SplitDiffSegmentID.preamble(index)))
            .font(.body.monospaced())
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct SplitDiffFileHeader: View {
    let file: SplitDiffDocument.FileSection
    let path: String
    var findController: SegmentedFindController?

    var body: some View {
        let id = SplitDiffSegmentID.fileHeader(file.id)
        let base = AttributedString(path)
        let rendered = findController?.highlighted(base, id: id) ?? base
        HStack(spacing: 8) {
            Text(rendered)
                .font(.callout.monospaced().weight(.semibold))
                .lineLimit(1)
                .truncationMode(.middle)
            if let status = file.statusLabel {
                Text(status)
                    .font(.caption)
                    .foregroundStyle(.paneSecondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1)
                    .background(Capsule().fill(Color(nsColor: .quaternaryLabelColor).opacity(0.25)))
            }
            if file.isBinary {
                Text("Binary")
                    .font(.caption)
                    .foregroundStyle(.paneSecondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1)
                    .background(Capsule().fill(Color(nsColor: .quaternaryLabelColor).opacity(0.25)))
            }
            if let modeChange = file.modeChange {
                Text(modeChange)
                    .font(.caption.monospaced())
                    .foregroundStyle(.paneSecondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1)
                    .background(Capsule().fill(Color(nsColor: .quaternaryLabelColor).opacity(0.25)))
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(SplitDiffColors.fileHeader)
    }
}

struct SplitDiffFileCard: View {
    let file: SplitDiffDocument.FileSection
    var layout: DiffLayoutMode = .split
    var showFileHeader: Bool = true
    var findController: SegmentedFindController? = nil
    var scrollRequest = 0
    var font: Font = .body.monospaced()
    var textStyle: NSFont.TextStyle = .body

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if showFileHeader, let path = file.displayPath {
                SplitDiffFileHeader(file: file, path: path, findController: findController)
                if !file.hunks.isEmpty {
                    SplitDiffColors.divider.frame(height: 1)
                }
            }

            ForEach(file.hunks, id: \.id) { hunk in
                if hunk.id > 0 {
                    SplitDiffColors.divider.frame(height: 1)
                }
                SplitDiffHunkHeaderRow(
                    header: hunk.header,
                    fragmentLength: hunk.fragmentLength,
                    segmentID: SplitDiffSegmentID.hunkHeader(file: file.id, hunk: hunk.id),
                    findController: findController,
                    font: font
                )
                SplitDiffColors.divider.frame(height: 1)
                switch layout {
                case .split:
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(hunk.rows, id: \.id) { row in
                            SplitDiffRowView(
                                row: row,
                                fileID: file.id,
                                hunkID: hunk.id,
                                lineNumberWidth: file.lineNumberWidth,
                                findController: findController,
                                font: font
                            )
                            .id(SplitDiffSegmentID.row(file: file.id, hunk: hunk.id, row: row.id))
                        }
                    }
                case .unified:
                    let segmentID = SplitDiffSegmentID.unifiedHunk(file: file.id, hunk: hunk.id)
                    UnifiedHunkTextView(
                        rows: hunk.unifiedRows,
                        lineNumberWidth: file.lineNumberWidth,
                        segmentID: segmentID,
                        findController: findController,
                        scrollRequest: scrollRequest,
                        textStyle: textStyle
                    )
                    .id(segmentID)
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .strokeBorder(SplitDiffColors.border, lineWidth: 0.75)
        )
    }
}

/// Hunk header row (`@@ -a,b +c,d @@ context`) with optional trailing action buttons (e.g. Stage/Discard Hunk).
struct SplitDiffHunkHeaderRow<Trailing: View>: View {
    let header: String
    let fragmentLength: Int
    var segmentID: AnyHashable? = nil
    var findController: SegmentedFindController? = nil
    var font: Font = .body.monospaced()
    @ViewBuilder let trailing: () -> Trailing

    init(
        header: String,
        fragmentLength: Int,
        segmentID: AnyHashable? = nil,
        findController: SegmentedFindController? = nil,
        font: Font = .body.monospaced(),
        @ViewBuilder trailing: @escaping () -> Trailing
    ) {
        self.header = header
        self.fragmentLength = fragmentLength
        self.segmentID = segmentID
        self.findController = findController
        self.font = font
        self.trailing = trailing
    }

    var body: some View {
        HStack(spacing: 8) {
            Text(renderedHeader)
                .font(font)
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 8)
            trailing()
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(SplitDiffColors.hunkHeader)
        .id(segmentID ?? AnyHashable(header))
    }

    private var renderedHeader: AttributedString {
        var result = AttributedString()
        var rangePart = AttributedString(String(header.prefix(fragmentLength)))
        rangePart.foregroundColor = GitColors.fragment
        result += rangePart
        let rest = String(header.dropFirst(fragmentLength))
        if !rest.isEmpty {
            var contextPart = AttributedString(rest)
            contextPart.foregroundColor = Color(nsColor: .paneSecondaryLabel)
            result += contextPart
        }
        if let findController, let segmentID {
            return findController.highlighted(result, id: segmentID)
        }
        return result
    }
}

extension SplitDiffHunkHeaderRow where Trailing == EmptyView {
    init(
        header: String,
        fragmentLength: Int,
        segmentID: AnyHashable? = nil,
        findController: SegmentedFindController? = nil,
        font: Font = .body.monospaced()
    ) {
        self.init(
            header: header,
            fragmentLength: fragmentLength,
            segmentID: segmentID,
            findController: findController,
            font: font,
            trailing: { EmptyView() }
        )
    }
}

/// One aligned two-column diff row (left = old, right = new).
struct SplitDiffRowView: View {
    let row: SplitDiffDocument.Row
    let fileID: Int
    let hunkID: Int
    let lineNumberWidth: Int
    var findController: SegmentedFindController? = nil
    var font: Font = .body.monospaced()

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            SplitDiffCellView(
                cell: row.left,
                isRight: false,
                segmentID: SplitDiffSegmentID.cell(file: fileID, hunk: hunkID, row: row.id, isRight: false),
                lineNumberWidth: lineNumberWidth,
                findController: findController,
                font: font
            )
            SplitDiffColors.divider.frame(width: 1)
            SplitDiffCellView(
                cell: row.right,
                isRight: true,
                segmentID: SplitDiffSegmentID.cell(file: fileID, hunk: hunkID, row: row.id, isRight: true),
                lineNumberWidth: lineNumberWidth,
                findController: findController,
                font: font
            )
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

private struct SplitDiffCellView: View {
    let cell: SplitDiffDocument.Cell?
    let isRight: Bool
    let segmentID: SplitDiffSegmentID
    let lineNumberWidth: Int
    var findController: SegmentedFindController? = nil
    var font: Font

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            if lineNumberWidth > 0 {
                Text(gutterString)
                    .font(font)
                    .foregroundStyle(GitColors.gutterNumber)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1)
                    .frame(minWidth: gutterMinWidth, maxHeight: .infinity, alignment: .topTrailing)
                    .background(gutterBackground)
            }
            Text(signString)
                .font(font)
                .foregroundStyle(signColor)
                .padding(.leading, 4)
                .padding(.trailing, 2)
                .padding(.vertical, 1)
            Text(codeText)
                .font(font)
                .foregroundStyle(textColor)
                .frame(maxWidth: .infinity, alignment: .topLeading)
                .padding(.trailing, 8)
                .padding(.vertical, 1)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(rowBackground)
    }

    private var gutterMinWidth: CGFloat {
        // Monospaced digit width (~8pt per digit) + horizontal padding.
        CGFloat(max(2, lineNumberWidth)) * 8.2 + 12
    }

    private var gutterString: String {
        guard let num = cell?.lineNumber else { return " " }
        return String(num)
    }

    private var signString: String {
        switch cell?.kind {
        case .removed: "−"
        case .added: "+"
        case .context, .note, nil: " "
        }
    }

    private var signColor: Color {
        switch cell?.kind {
        case .removed: GitColors.removed
        case .added: GitColors.added
        case .context, .note, nil: .clear
        }
    }

    private var textColor: Color {
        switch cell?.kind {
        case .note: Color(nsColor: .paneSecondaryLabel)
        default: Color(nsColor: .labelColor)
        }
    }

    private var rowBackground: Color {
        switch cell?.kind {
        case .removed: SplitDiffColors.removedRow
        case .added: SplitDiffColors.addedRow
        case .context, .note: .clear
        case nil: SplitDiffColors.emptyCell
        }
    }

    private var gutterBackground: Color {
        switch cell?.kind {
        case .removed: SplitDiffColors.removedGutter
        case .added: SplitDiffColors.addedGutter
        case .context, .note: .clear
        case nil: SplitDiffColors.emptyCell
        }
    }

    private var codeText: AttributedString {
        guard let cell else { return AttributedString(" ") }
        if cell.text.isEmpty { return AttributedString(" ") }
        var attr = AttributedString(cell.text)
        if let range = cell.highlightRange,
           let lower = AttributedString.Index(range.lowerBound, within: attr),
           let upper = AttributedString.Index(range.upperBound, within: attr) {
            attr[lower..<upper].backgroundColor = cell.kind == .removed
                ? SplitDiffColors.removedHighlight
                : SplitDiffColors.addedHighlight
        }
        if let findController {
            return findController.highlighted(attr, id: segmentID)
        }
        return attr
    }
}

/// Renders a single-column (unified) hunk in a selectable `NSTextView` so users can drag-select
/// and copy across multiple lines, while matching `SplitDiffRowView`'s dual line-number gutters,
/// full-width row shading, `−`/`+` signs, and intraline highlights.
struct UnifiedHunkTextView: NSViewRepresentable {
    let rows: [SplitDiffDocument.UnifiedRow]
    let lineNumberWidth: Int
    let segmentID: SplitDiffSegmentID
    var findController: SegmentedFindController? = nil
    var scrollRequest: Int
    var textStyle: NSFont.TextStyle = .body
    @Environment(\.isOccludedByPopup) private var isOccluded

    struct FindMatch: Equatable {
        let range: NSRange
        let isActive: Bool
    }

    private var activeFindMatches: [FindMatch] {
        guard let findController, findController.isHighlighting else { return [] }
        let activeGlobal = findController.findState.activeMatchIndex
        let targetID = AnyHashable(segmentID)
        var result: [FindMatch] = []
        for (idx, match) in findController.segmentMatches.enumerated() where match.id == targetID {
            result.append(FindMatch(range: match.range, isActive: idx == activeGlobal))
        }
        return result
    }

    func makeNSView(context: Context) -> UnifiedHunkNSTextView {
        let storage = NSTextStorage()
        let layoutManager = NSLayoutManager()
        storage.addLayoutManager(layoutManager)
        let container = NSTextContainer(size: NSSize(width: 600, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = false
        container.lineFragmentPadding = 0
        layoutManager.addTextContainer(container)

        let textView = UnifiedHunkNSTextView(frame: .zero, textContainer: container)
        textView.isEditable = false
        textView.isSelectable = true
        textView.drawsBackground = false
        textView.isRichText = true
        textView.isHorizontallyResizable = false
        textView.isVerticallyResizable = false
        textView.textContainerInset = .zero
        return textView
    }

    func updateNSView(_ textView: UnifiedHunkNSTextView, context: Context) {
        let matches = activeFindMatches
        let fontSize = NSFont.preferredFont(forTextStyle: textStyle).pointSize
        let font = NSFont.monospacedSystemFont(ofSize: fontSize, weight: .regular)

        textView.isOccludedByPopup = isOccluded
        textView.isSelectable = !isOccluded

        let coordinator = context.coordinator
        let contentChanged = coordinator.rows != rows
            || coordinator.lineNumberWidth != lineNumberWidth
            || coordinator.fontSize != fontSize
            || coordinator.findMatches != matches

        if contentChanged {
            coordinator.rows = rows
            coordinator.lineNumberWidth = lineNumberWidth
            coordinator.fontSize = fontSize
            coordinator.findMatches = matches
            textView.apply(
                rows: rows,
                lineNumberWidth: lineNumberWidth,
                font: font,
                findMatches: matches
            )
            textView.invalidateIntrinsicContentSize()
        }

        if coordinator.scrollRequest != scrollRequest {
            coordinator.scrollRequest = scrollRequest
            if scrollRequest > 0, let match = matches.first(where: { $0.isActive }) {
                DispatchQueue.main.async { [weak textView, weak findController] in
                    guard findController?.scrollRequest == scrollRequest,
                          findController?.activeMatchTarget == AnyHashable(segmentID),
                          findController?.isHighlighting == true else { return }
                    textView?.revealMatch(match.range)
                }
            }
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: UnifiedHunkNSTextView, context: Context) -> CGSize? {
        let width = max(120, proposal.width ?? 600)
        return nsView.preferredSize(forWidth: width)
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator {
        var rows: [SplitDiffDocument.UnifiedRow]?
        var lineNumberWidth: Int = -1
        var scrollRequest = 0
        var fontSize: CGFloat = 0
        var findMatches: [FindMatch] = []
    }
}

final class UnifiedHunkNSTextView: NSTextView, PopupOccludableView {
    var isOccludedByPopup = false
    private var rows: [SplitDiffDocument.UnifiedRow] = []
    private var rowRanges: [NSRange] = []
    private var lineNumberWidth: Int = 0
    private var codeFont: NSFont = NSFont.monospacedSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)

    private var gutterColumnWidth: CGFloat {
        lineNumberWidth > 0 ? CGFloat(max(2, lineNumberWidth)) * 8.2 + 10 : 0
    }

    private var gutterWidth: CGFloat {
        lineNumberWidth > 0 ? gutterColumnWidth * 2 : 0
    }

    private let signWidth: CGFloat = 18
    private let trailingPadding: CGFloat = 8

    override var textContainerOrigin: NSPoint {
        NSPoint(x: gutterWidth + signWidth, y: 0)
    }

    override func keyDown(with event: NSEvent) {
        if !event.forwardToUnifiedInput() { super.keyDown(with: event) }
    }

    func apply(
        rows: [SplitDiffDocument.UnifiedRow],
        lineNumberWidth: Int,
        font: NSFont,
        findMatches: [UnifiedHunkTextView.FindMatch]
    ) {
        self.rows = rows
        self.lineNumberWidth = lineNumberWidth
        self.codeFont = font

        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byCharWrapping
        paragraph.paragraphSpacingBefore = 1
        paragraph.paragraphSpacing = 1

        let attributed = NSMutableAttributedString()
        var ranges: [NSRange] = []
        ranges.reserveCapacity(rows.count)

        for (index, row) in rows.enumerated() {
            if index > 0 {
                attributed.append(NSAttributedString(string: "\n", attributes: [
                    .font: font,
                    .paragraphStyle: paragraph,
                ]))
            }
            let startUTF16 = attributed.length
            let textColor: NSColor = row.kind == .note ? .paneSecondaryLabel : .labelColor
            let lineAttr = NSMutableAttributedString(string: row.text, attributes: [
                .font: font,
                .foregroundColor: textColor,
                .paragraphStyle: paragraph,
            ])
            if let range = row.highlightRange {
                let nsRange = NSRange(range, in: row.text)
                if nsRange.length > 0 {
                    let color = row.kind == .removed
                        ? SplitDiffColors.NS.removedHighlight
                        : SplitDiffColors.NS.addedHighlight
                    lineAttr.addAttribute(.backgroundColor, value: color, range: nsRange)
                }
            }
            attributed.append(lineAttr)
            ranges.append(NSRange(location: startUTF16, length: attributed.length - startUTF16))
        }

        let totalLength = attributed.length
        for match in findMatches where match.range.location >= 0 && NSMaxRange(match.range) <= totalLength {
            let color = NSColor.findHighlightColor.withAlphaComponent(match.isActive ? 0.62 : 0.26)
            attributed.addAttribute(.backgroundColor, value: color, range: match.range)
        }

        self.rowRanges = ranges
        let savedSelection = selectedRanges
        textStorage?.setAttributedString(attributed)
        // Preserve selection only if still within bounds (e.g. when find highlights update).
        let validSelection = savedSelection.filter {
            let r = $0.rangeValue
            return r.location >= 0 && NSMaxRange(r) <= totalLength
        }
        if !validSelection.isEmpty, validSelection != selectedRanges {
            setSelectedRanges(validSelection, affinity: selectionAffinity, stillSelecting: false)
        }
        needsDisplay = true
    }

    /// Centers `range` in the diff's scroll view. `scrollRangeToVisible` can stop short of the match
    /// here, so ask for a viewport-tall area around it.
    func revealMatch(_ range: NSRange) {
        guard let layoutManager, let textContainer, NSMaxRange(range) <= (textStorage?.length ?? 0) else { return }
        let glyphs = layoutManager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
        let match = layoutManager.boundingRect(forGlyphRange: glyphs, in: textContainer)
        let viewport = enclosingScrollView?.contentView.bounds.height ?? match.height
        let margin = max(0, (viewport - match.height) / 2)
        // Full width so the horizontal position never matters.
        scrollToVisible(NSRect(x: 0, y: match.minY - margin, width: bounds.width, height: match.height + margin * 2))
    }

    func preferredSize(forWidth width: CGFloat) -> CGSize {
        guard let layoutManager, let textContainer else {
            return CGSize(width: width, height: 20)
        }
        let contentWidth = max(40, width - textContainerOrigin.x - trailingPadding)
        if abs(textContainer.containerSize.width - contentWidth) > 0.5 {
            textContainer.containerSize = NSSize(width: contentWidth, height: CGFloat.greatestFiniteMagnitude)
        }
        layoutManager.ensureLayout(for: textContainer)
        var used = layoutManager.usedRect(for: textContainer)
        let extra = layoutManager.extraLineFragmentRect
        if !extra.isEmpty {
            used = used.union(extra)
        }
        let minLineHeight = ceil(codeFont.ascender - codeFont.descender + codeFont.leading) + 2
        return CGSize(width: width, height: max(minLineHeight, ceil(used.height)))
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        if let textContainer {
            let contentWidth = max(40, newSize.width - textContainerOrigin.x - trailingPadding)
            if abs(textContainer.containerSize.width - contentWidth) > 0.5 {
                textContainer.containerSize = NSSize(width: contentWidth, height: CGFloat.greatestFiniteMagnitude)
            }
        }
    }

    override func drawBackground(in rect: NSRect) {
        guard let layoutManager, let textContainer else { return }
        layoutManager.ensureLayout(for: textContainer)

        let numberParagraph = NSMutableParagraphStyle()
        numberParagraph.alignment = .right
        let numberAttrs: [NSAttributedString.Key: Any] = [
            .font: codeFont,
            .foregroundColor: NSColor.paneSecondaryLabel,
            .paragraphStyle: numberParagraph,
        ]
        let removedSignAttrs: [NSAttributedString.Key: Any] = [
            .font: codeFont,
            .foregroundColor: NSColor.systemRed,
        ]
        let addedSignAttrs: [NSAttributedString.Key: Any] = [
            .font: codeFont,
            .foregroundColor: NSColor.systemGreen,
        ]

        let totalGlyphs = layoutManager.numberOfGlyphs
        let originY = textContainerOrigin.y
        let currentGutterWidth = gutterWidth
        let currentGutterColWidth = gutterColumnWidth

        // Ask TextKit which characters intersect this repaint. Row starts are already sorted.
        let visibleBand = NSRect(x: 0, y: rect.minY - originY, width: textContainer.size.width, height: rect.height)
        let glyphs = layoutManager.glyphRange(forBoundingRect: visibleBand, in: textContainer)
        let characters = layoutManager.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        var lower = 0
        var upper = rowRanges.count
        while lower < upper {
            let middle = lower + (upper - lower) / 2
            if NSMaxRange(rowRanges[middle]) < characters.location { lower = middle + 1 }
            else { upper = middle }
        }
        for index in lower..<rowRanges.count {
            if rowRanges[index].location > NSMaxRange(characters) { break }
            let row = rows[index]
            let charRange = rowRanges[index]
            let bandMinY: CGFloat
            let bandMaxY: CGFloat
            let firstLineY: CGFloat
            let firstLineHeight: CGFloat

            if charRange.length == 0 {
                if index == rows.count - 1 {
                    let extra = layoutManager.extraLineFragmentRect
                    guard !extra.isEmpty else { continue }
                    bandMinY = extra.minY + originY
                    bandMaxY = extra.maxY + originY
                    firstLineY = bandMinY
                    firstLineHeight = extra.height
                } else {
                    let glyphIdx = layoutManager.glyphIndexForCharacter(at: charRange.location)
                    guard glyphIdx < totalGlyphs else { continue }
                    let frag = layoutManager.lineFragmentRect(forGlyphAt: glyphIdx, effectiveRange: nil)
                    bandMinY = frag.minY + originY
                    bandMaxY = frag.maxY + originY
                    firstLineY = bandMinY
                    firstLineHeight = frag.height
                }
            } else {
                let glyphRange = layoutManager.glyphRange(forCharacterRange: charRange, actualCharacterRange: nil)
                guard glyphRange.length > 0 else { continue }
                var minY = CGFloat.greatestFiniteMagnitude
                var maxY = -CGFloat.greatestFiniteMagnitude
                var firstY: CGFloat = 0
                var firstH: CGFloat = 0
                var sawFirst = false
                layoutManager.enumerateLineFragments(forGlyphRange: glyphRange) { fragRect, _, _, _, _ in
                    let y = fragRect.minY + originY
                    if !sawFirst {
                        firstY = y
                        firstH = fragRect.height
                        sawFirst = true
                    }
                    minY = min(minY, y)
                    maxY = max(maxY, fragRect.maxY + originY)
                }
                guard sawFirst else { continue }
                bandMinY = minY
                bandMaxY = maxY
                firstLineY = firstY
                firstLineHeight = firstH
            }

            let bandRect = NSRect(x: 0, y: bandMinY, width: bounds.width, height: bandMaxY - bandMinY)
            guard bandRect.intersects(rect) else { continue }

            switch row.kind {
            case .removed:
                SplitDiffColors.NS.removedRow.setFill()
                bandRect.fill()
                if currentGutterWidth > 0 {
                    SplitDiffColors.NS.removedGutter.setFill()
                    NSRect(x: 0, y: bandMinY, width: currentGutterWidth, height: bandRect.height).fill()
                }
            case .added:
                SplitDiffColors.NS.addedRow.setFill()
                bandRect.fill()
                if currentGutterWidth > 0 {
                    SplitDiffColors.NS.addedGutter.setFill()
                    NSRect(x: 0, y: bandMinY, width: currentGutterWidth, height: bandRect.height).fill()
                }
            case .context, .note:
                break
            }

            // Center text vertically within the first line fragment (matching paragraphSpacingBefore = 1).
            let textY = firstLineY + 1

            if currentGutterWidth > 0 {
                if let oldNum = row.oldLineNumber {
                    let r = NSRect(x: 6, y: textY, width: currentGutterColWidth - 10, height: firstLineHeight)
                    (String(oldNum) as NSString).draw(in: r, withAttributes: numberAttrs)
                }
                if let newNum = row.newLineNumber {
                    let r = NSRect(x: currentGutterColWidth + 4, y: textY, width: currentGutterColWidth - 10, height: firstLineHeight)
                    (String(newNum) as NSString).draw(in: r, withAttributes: numberAttrs)
                }
            }

            switch row.kind {
            case .removed:
                ("−" as NSString).draw(at: NSPoint(x: currentGutterWidth + 4, y: textY), withAttributes: removedSignAttrs)
            case .added:
                ("+" as NSString).draw(at: NSPoint(x: currentGutterWidth + 4, y: textY), withAttributes: addedSignAttrs)
            case .context, .note:
                break
            }
        }
    }
}

/// Inline single-hunk diff view for Chat run-review cards. Follows the `editor.diffLayout`
/// setting and automatically switches to two columns when the chat pane is wide enough.
struct InlineHunkDiffView: View {
    let hunkText: String
    let gutterWidth: Int
    @ObservedObject var window: WorkspaceWindowModel
    @StateObject private var widthTracker = InlineWidthTracker()

    private var prefersSplit: Bool {
        DiffLayoutMode.from(window.settings) == .split
    }

    var body: some View {
        let doc = SplitDiffDocument.parse(hunkText, insideFile: true, minLineNumberWidth: gutterWidth)
        let effectiveLayout: DiffLayoutMode = (prefersSplit
            && widthTracker.width >= DiffLayoutMode.splitMinimumWidth)
            ? .split
            : .unified
        Group {
            if doc.hasSplitContent, let file = doc.files.first {
                SplitDiffFileCard(
                    file: file,
                    layout: effectiveLayout,
                    showFileHeader: false,
                    font: .callout.monospaced(),
                    textStyle: .callout
                )
                .popupSafeTextSelection()
            } else {
                ScrollView(.horizontal) {
                    Text(GitColors.patch(hunkText, insideFile: true, minLineNumberWidth: gutterWidth))
                        .font(.callout.monospaced())
                        .popupSafeTextSelection()
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.size.width
        } action: { newWidth in
            if abs(widthTracker.width - newWidth) > 1 {
                widthTracker.width = newWidth
            }
        }
    }
}

private final class InlineWidthTracker: ObservableObject {
    @Published var width: CGFloat = 0
}
