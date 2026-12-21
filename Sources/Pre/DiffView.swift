import AppKit
import EditorCore
import SwiftUI

/// User preference for diff views across Pre. When set to `.split`, wide panes render a
/// GitHub-style two-column layout and narrow panes/popups automatically fall back to unified.
enum DiffLayoutMode: String, CaseIterable {
    case split
    case unified

    /// Minimum pane width (in points) required to render two columns comfortably.
    static let splitMinimumWidth = CGFloat(SplitDiffDocument.splitMinimumWidth)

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
            if document.files.contains(where: { !$0.hunks.isEmpty }) || (prefersFileOutline && !document.files.isEmpty
                && document.files.allSatisfy({ $0.displayPath != nil })) {
                let effectiveLayout: DiffLayoutMode = (prefersSplit && document.hasSplitContent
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
                items.append(.unifiedHunk(file: file.id, hunk: hunk.id))
            }
        }
        items.append(.bottom)
        return items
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
            window: window,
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

struct AddHunkToContext: View {
    let window: WorkspaceWindowModel
    let path: String
    let patch: () -> String

    var body: some View {
        AddToChatAction(window: window, title: "Add Hunk to Context", systemImage: "plus.bubble") {
            let text = patch()
            let header = String(text.prefix { !$0.isNewline })
            let range = SplitDiffDocument.Hunk.parseOutlineSummary(header: header, fragmentLength: header.count).lineLabel
            return ChatAttachment(kind: .changes, title: "\((path as NSString).lastPathComponent) · \(range)",
                                  text: ChatAttachment.bounded("File: \(path)\n\n\(text)"), path: path)
        }
        .buttonStyle(.borderless)
        .help("Add Hunk to Context")
    }
}

struct SearchableSplitDiffContent: View {
    let window: WorkspaceWindowModel
    var filePath: String? = nil
    let document: SplitDiffDocument
    let layout: DiffLayoutMode
    let title: String
    let items: [SplitDiffSegmentID]
    // Run reviews supply their own cross-file outline.
    let prefersFileOutline: Bool?
    var openInContext: ((Int) -> Void)? = nil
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
            PatchTable(layout: layout, document: document, items: items, findController: findController,
                                  outlineController: outlineController, highlightRevision: findController.highlightRevision,
                                  findRequest: findController.scrollRequest, outlineRequest: outlineController.scrollRequest) { item in
                AnyView(patchItem(item))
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
                                   segmentID: item, findController: findController) {
                AddHunkToContext(window: window, path: filePath ?? document.files[file].displayPath ?? "File \(file + 1)") {
                    section.unifiedPatch
                }
                if let openInContext {
                    Button("Open in Context") { openInContext(hunk) }
                        .buttonStyle(.link)
                        .font(.caption)
                        .help("Open the file at this change. Back (⌃⌘←) returns to where you were.")
                }
            }
                .overlay(alignment: .bottom) { SplitDiffColors.divider.frame(height: 1) }
        case .unifiedHunk, .cell:
            EmptyView()
        }
    }

    private func syncOutline() {
        outlineController.onShowFind = { [weak findController] query in
            findController?.presentFind(query: query)
        }
        if let prefersFileOutline {
            outlineController.update(from: document, prefersFileOutline: prefersFileOutline)
        }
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
                            if let left = row.left, left.kind != .note, !left.text.isEmpty {
                                segments.append(.init(
                                    id: SplitDiffSegmentID.cell(file: file.id, hunk: hunk.id, row: row.id, isRight: false),
                                    text: left.text
                                ))
                            }
                            if let right = row.right, right.kind != .note, !right.text.isEmpty {
                                segments.append(.init(
                                    id: SplitDiffSegmentID.cell(file: file.id, hunk: hunk.id, row: row.id, isRight: true),
                                    text: right.text
                                ))
                            }
                        }
                    case .unified:
                        let joined = hunk.unifiedRows.filter { $0.kind != .note }.map(\.text).joined(separator: "\n")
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
    @ObservedObject var findController: SegmentedFindController

    var body: some View {
        var text = AttributedString(line.text.isEmpty ? " " : line.text)
        let _ = { text.foregroundColor = GitColors.color(line.tone) }()
        Text(findController.highlighted(text, id: SplitDiffSegmentID.preamble(index)))
            .font(.body.monospaced())
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct SplitDiffFileHeader: View {
    let file: SplitDiffDocument.FileSection
    let path: String
    @ObservedObject var findController: SegmentedFindController

    var body: some View {
        let id = SplitDiffSegmentID.fileHeader(file.id)
        let base = AttributedString(path)
        let rendered = findController.highlighted(base, id: id)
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

/// Hunk header row (`@@ -a,b +c,d @@ context`) with optional trailing action buttons (e.g. Stage/Discard Hunk).
struct SplitDiffHunkHeaderRow<Trailing: View>: View {
    let header: String
    let fragmentLength: Int
    var segmentID: AnyHashable? = nil
    @ObservedObject var findController: SegmentedFindController
    var font: Font = .body.monospaced()
    @ViewBuilder let trailing: () -> Trailing

    init(
        header: String,
        fragmentLength: Int,
        segmentID: AnyHashable? = nil,
        findController: SegmentedFindController,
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
        if let segmentID {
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
        findController: SegmentedFindController,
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
