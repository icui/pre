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

/// Adaptive light/dark colors for GitHub-style two-column diffs.
enum SplitDiffColors {
    static let removedRow = adaptive(
        light: NSColor.systemRed.withAlphaComponent(0.10),
        dark: NSColor.systemRed.withAlphaComponent(0.15)
    )
    static let removedGutter = adaptive(
        light: NSColor.systemRed.withAlphaComponent(0.16),
        dark: NSColor.systemRed.withAlphaComponent(0.22)
    )
    static let removedHighlight = adaptive(
        light: NSColor.systemRed.withAlphaComponent(0.26),
        dark: NSColor.systemRed.withAlphaComponent(0.36)
    )
    static let addedRow = adaptive(
        light: NSColor.systemGreen.withAlphaComponent(0.10),
        dark: NSColor.systemGreen.withAlphaComponent(0.15)
    )
    static let addedGutter = adaptive(
        light: NSColor.systemGreen.withAlphaComponent(0.16),
        dark: NSColor.systemGreen.withAlphaComponent(0.22)
    )
    static let addedHighlight = adaptive(
        light: NSColor.systemGreen.withAlphaComponent(0.26),
        dark: NSColor.systemGreen.withAlphaComponent(0.36)
    )
    static let emptyCell = adaptive(
        light: NSColor.labelColor.withAlphaComponent(0.03),
        dark: NSColor.labelColor.withAlphaComponent(0.045)
    )
    static let hunkHeader = adaptive(
        light: NSColor(srgbRed: 0, green: 0.52, blue: 0.62, alpha: 0.08),
        dark: NSColor.systemCyan.withAlphaComponent(0.11)
    )
    static let fileHeader = adaptive(
        light: NSColor.windowBackgroundColor.withAlphaComponent(0.75),
        dark: NSColor.controlBackgroundColor.withAlphaComponent(0.45)
    )
    static let divider = Color(nsColor: .separatorColor).opacity(0.65)
    static let border = Color(nsColor: .separatorColor).opacity(0.55)

    private static func adaptive(light: NSColor, dark: NSColor) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
        })
    }
}

/// Hosts either a GitHub-style two-column diff (when Split is selected in Settings and the pane
/// is wide enough) or the unified `SearchablePatchView`, with ⌘F Find.
struct DiffPatchView: View {
    let document: SplitDiffDocument
    let unifiedText: AttributedString
    let entryID: SmartEntry.ID
    var title: String = "Find in Diff"
    @ObservedObject var window: WorkspaceWindowModel

    private var prefersSplit: Bool {
        DiffLayoutMode.from(window.settings) == .split
    }

    var body: some View {
        GeometryReader { geometry in
            let showSplit = prefersSplit
                && geometry.size.width >= DiffLayoutMode.splitMinimumWidth
                && document.hasSplitContent
            if showSplit {
                SearchableSplitDiffView(
                    document: document,
                    entryID: entryID,
                    title: title,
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

// MARK: - Searchable Two-Column Diff

/// Segment IDs for `SegmentedFindController` in a two-column diff.
enum SplitDiffSegmentID: Hashable {
    case preamble(Int)
    case fileHeader(Int)
    case hunkHeader(file: Int, hunk: Int)
    case cell(file: Int, hunk: Int, row: Int, isRight: Bool)
}

private struct SearchableSplitDiffView: View {
    let document: SplitDiffDocument
    let entryID: SmartEntry.ID
    let title: String
    @ObservedObject var window: WorkspaceWindowModel
    @StateObject private var findController = SegmentedFindController()

    var body: some View {
        SearchableSplitDiffContent(
            document: document,
            title: title,
            findController: findController,
            findState: findController.findState
        )
        .registerPaneFind(findController, entryID: entryID, in: window)
    }
}

private struct SearchableSplitDiffContent: View {
    let document: SplitDiffDocument
    let title: String
    @ObservedObject var findController: SegmentedFindController
    @ObservedObject var findState: EditorFindState

    var body: some View {
        let _ = findController.highlightRevision
        VStack(spacing: 0) {
            if findState.isPresented {
                EditorFindBar(buffer: findController, state: findState, title: title)
                Divider()
            }
            ScrollViewReader { proxy in
                ScrollView(.vertical) {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        if !document.preamble.isEmpty {
                            SplitDiffPreambleView(
                                lines: document.preamble,
                                findController: findController
                            )
                        }
                        ForEach(document.files, id: \.id) { file in
                            SplitDiffFileCard(
                                file: file,
                                showFileHeader: document.files.count > 1 || file.displayPath != nil,
                                findController: findController
                            )
                        }
                    }
                    .padding(12)
                    .popupSafeTextSelection()
                    .forwardReadOnlyTyping()
                }
                .onChange(of: findController.scrollRequest) {
                    if let target = findController.activeMatchTarget {
                        withAnimation(.easeInOut(duration: 0.15)) {
                            proxy.scrollTo(target, anchor: .center)
                        }
                    }
                }
            }
        }
        .onAppear { syncSegments() }
        .onChange(of: document) {
            syncSegments()
            if findState.isPresented {
                findController.updateFindMatches(jumpToNearest: false)
            }
        }
    }

    private func syncSegments() {
        let doc = document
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
                }
            }
            return segments
        }
    }
}

// MARK: - Shared Building Blocks

private struct SplitDiffPreambleView: View {
    let lines: [SplitDiffDocument.PreambleLine]
    var findController: SegmentedFindController? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(lines.indices, id: \.self) { idx in
                let line = lines[idx]
                let id = SplitDiffSegmentID.preamble(idx)
                var base = AttributedString(line.text.isEmpty ? " " : line.text)
                let _ = {
                    if let color = GitColors.color(line.tone) {
                        base.foregroundColor = color
                    }
                }()
                let rendered = findController?.highlighted(base, id: id) ?? base
                Text(rendered)
                    .font(.body.monospaced())
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .id(id)
            }
        }
        .padding(.horizontal, 4)
    }
}

struct SplitDiffFileCard: View {
    let file: SplitDiffDocument.FileSection
    var showFileHeader: Bool = true
    var findController: SegmentedFindController? = nil
    var font: Font = .body.monospaced()

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if showFileHeader, let path = file.displayPath {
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
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(SplitDiffColors.fileHeader)
                .id(id)
                SplitDiffColors.divider.frame(height: 1)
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
                    }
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
                .id(segmentID)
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
        let showSplit = prefersSplit
            && widthTracker.width >= DiffLayoutMode.splitMinimumWidth
            && doc.hasSplitContent
            && !doc.files.isEmpty
        Group {
            if showSplit, let file = doc.files.first {
                SplitDiffFileCard(
                    file: file,
                    showFileHeader: false,
                    font: .callout.monospaced()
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
