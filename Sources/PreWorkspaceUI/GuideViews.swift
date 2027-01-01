import EditorCore
import Foundation
import SwiftUI

public extension GuideTopic {
    var symbolName: String {
        switch id.deletingPathExtension().lastPathComponent {
        case "00-quick-start": "bolt"
        case "01-workspaces": "folder"
        case "02-editing": "pencil"
        case "03-unified-input": "magnifyingglass"
        case "04-terminal-and-tasks": "terminal"
        case "05-git": "arrow.triangle.branch"
        case "06-settings": "gearshape"
        case "07-on-device-intelligence": "sparkles"
        case "08-chats": "bubble.left.and.bubble.right"
        case "09-plan": "list.bullet.clipboard"
        case "10-execution-hosts": "server.rack"
        default: "book"
        }
    }
}

/// The bundled guide (`Help/*.md` in the app's resources), its filter and selected topic.
@MainActor
public final class GuideLibrary: ObservableObject {
    public let topics: [GuideTopic]
    @Published public var filter = ""
    @Published public var selection: URL?
    public let error: String?

    public init(bundle: Bundle = .main) {
        do {
            let urls = bundle.urls(forResourcesWithExtension: "md", subdirectory: "Help") ?? []
            topics = try urls.sorted { $0.lastPathComponent < $1.lastPathComponent }.map(GuideTopic.init)
            selection = topics.first?.id
            error = topics.isEmpty ? "Pre Help is missing from the app." : nil
        } catch {
            topics = []
            self.error = error.localizedDescription
        }
    }

    public var filteredTopics: [GuideTopic] {
        filter.isEmpty ? topics : topics.filter { $0.score(filter) != nil }
    }

    public var selected: GuideTopic? {
        let topics = filteredTopics
        return topics.first { $0.id == selection } ?? topics.first
    }
}

/// The guide's topic column: one row per matching topic.
public struct GuideTopicList: View {
    @ObservedObject var library: GuideLibrary

    public init(library: GuideLibrary) { self.library = library }

    public var body: some View {
        let selected = library.selected
        VStack(spacing: 2) {
            ForEach(library.filteredTopics) { topic in
                Button {
                    library.selection = topic.id
                } label: {
                    let isSelected = topic.id == selected?.id
                    HStack(spacing: 8) {
                        Image(systemName: topic.symbolName)
                            .font(.system(size: 13))
                            .foregroundStyle(isSelected ? Color.accentColor : PaneColors.secondary)
                            .frame(width: 18)
                        Text(topic.title)
                            .font(.callout)
                            .foregroundStyle(isSelected ? Color.primary : PaneColors.secondary)
                            .multilineTextAlignment(.leading)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                    .background(isSelected ? Color.accentColor.opacity(0.14) : .clear,
                                in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(topic.id == selected?.id ? .isSelected : [])
            }
        }
        .padding(.horizontal, 8)
    }
}

/// Scroll and highlight target inside Markdown Preview and Pre Help articles.
public enum MarkdownFindTarget: Hashable, Sendable {
    case block(Int)
    case codeChunk(block: Int, chunk: Int)
    case tableHeader(block: Int, col: Int)
    case tableCell(block: Int, row: Int, col: Int)

    public var blockIndex: Int {
        switch self {
        case .block(let block), .codeChunk(let block, _), .tableHeader(let block, _), .tableCell(let block, _, _): block
        }
    }
}

/// Splits tall code blocks into screen-sized display/scroll chunks while preserving their
/// UTF-16 ranges in the full code string so multiline regex matches crossing chunk boundaries
/// are still found and highlighted.
public enum MarkdownCodeChunks {
    public struct Chunk: Sendable {
        public let index: Int
        public let text: String
        public let utf16Range: NSRange
    }

    public static let maxSingleBlockLines = 20
    public static let linesPerChunk = 15

    public static func chunks(for code: String) -> [Chunk] {
        let lines = code.split(separator: "\n", omittingEmptySubsequences: false)
        guard lines.count > maxSingleBlockLines else {
            return [Chunk(index: 0, text: code, utf16Range: NSRange(location: 0, length: code.utf16.count))]
        }
        var result: [Chunk] = []
        result.reserveCapacity((lines.count + linesPerChunk - 1) / linesPerChunk)
        var start = 0
        var utf16Offset = 0
        while start < lines.count {
            let end = min(start + linesPerChunk, lines.count)
            let text = lines[start..<end].joined(separator: "\n")
            let length = text.utf16.count
            result.append(Chunk(index: result.count, text: text, utf16Range: NSRange(location: utf16Offset, length: length)))
            utf16Offset += length + 1 // +1 for the '\n' separator between chunks
            start = end
        }
        return result
    }
}

/// One rendered Markdown block of a guide article. `highlight` marks find matches (the Mac's
/// find bar); without it the text shows as is.
public struct MarkdownBlockView: View {
    public typealias Highlight = (AttributedString, AnyHashable, NSRange?) -> AttributedString

    let block: ChatMarkdownBlock
    let index: Int
    let bordersTables: Bool
    let highlight: Highlight

    /// `highlight` gets the text to show, its find target and, for a chunk of a long code block,
    /// the chunk's UTF-16 range within the whole block. Turn `bordersTables` off inside a card that has its own border.
    public init(block: ChatMarkdownBlock, index: Int, bordersTables: Bool = true, highlight: @escaping Highlight = { text, _, _ in text }) {
        self.block = block
        self.index = index
        self.bordersTables = bordersTables
        self.highlight = highlight
    }

    public var body: some View {
        let blockTarget = AnyHashable(MarkdownFindTarget.block(index))
        switch block {
        case let .heading(text, level):
            Text(highlight(text, blockTarget, nil))
                .font(level == 1 ? .title : (level == 2 ? .title3.weight(.semibold) : .headline))
                .padding(.top, level == 1 ? 0 : (level == 2 ? 6 : 2))
                .accessibilityAddTraits(.isHeader)
                .id(blockTarget)
        case let .paragraph(text, quoteDepth):
            quoted(depth: quoteDepth) {
                Text(highlight(text, blockTarget, nil))
                    .fixedSize(horizontal: false, vertical: true)
            }
            .id(blockTarget)
        case let .listItem(text, marker, checked, depth, quoteDepth):
            quoted(depth: quoteDepth) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    if let checked {
                        if let marker, marker != "•" {
                            Text(marker)
                                .foregroundStyle(.paneSecondary)
                                .frame(minWidth: 18, alignment: .trailing)
                        }
                        Image(systemName: checked ? "checkmark.square.fill" : "square")
                            .foregroundStyle(checked ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.paneSecondary))
                            .frame(minWidth: 14, alignment: .center)
                            .accessibilityLabel(checked ? "Checked" : "Unchecked")
                    } else {
                        Text(marker ?? "")
                            .foregroundStyle(.paneSecondary)
                            .frame(minWidth: marker == "•" ? 10 : 18, alignment: .trailing)
                    }
                    Text(highlight(text, blockTarget, nil))
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.leading, CGFloat(max(depth - 1, 0)) * 16)
            }
            .id(blockTarget)
        case let .table(header, rows):
            Grid(alignment: .topLeading, horizontalSpacing: 16, verticalSpacing: 6) {
                if !header.isEmpty {
                    GridRow {
                        ForEach(header.indices, id: \.self) { col in
                            let target = AnyHashable(MarkdownFindTarget.tableHeader(block: index, col: col))
                            Text(highlight(header[col], target, nil))
                                .bold()
                                .id(target)
                        }
                    }
                    Divider()
                }
                ForEach(rows.indices, id: \.self) { row in
                    GridRow {
                        ForEach(rows[row].indices, id: \.self) { col in
                            let target = AnyHashable(MarkdownFindTarget.tableCell(block: index, row: row, col: col))
                            Text(highlight(rows[row][col], target, nil))
                                .fixedSize(horizontal: false, vertical: true)
                                .id(target)
                        }
                    }
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background { if bordersTables { RoundedRectangle(cornerRadius: 8).strokeBorder(.separator) } }
        case let .code(text):
            let chunks = MarkdownCodeChunks.chunks(for: text)
            ScrollView(.horizontal, showsIndicators: true) {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(chunks, id: \.index) { chunk in
                        Text(highlight(AttributedString(chunk.text), blockTarget, chunk.utf16Range))
                            .font(.system(.body, design: .monospaced))
                            .id(AnyHashable(MarkdownFindTarget.codeChunk(block: index, chunk: chunk.index)))
                    }
                }
                .padding(10)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.quaternary, in: RoundedRectangle(cornerRadius: 6))
        case .rule:
            Divider().padding(.vertical, 2)
        }
    }

    @ViewBuilder
    private func quoted<Content: View>(depth: Int, @ViewBuilder content: () -> Content) -> some View {
        if depth > 0 {
            HStack(alignment: .top, spacing: 8) {
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(.separator)
                    .frame(width: 3)
                content()
                    .foregroundStyle(.paneSecondary)
            }
            .padding(.leading, CGFloat(max(depth - 1, 0)) * 12)
        } else {
            content()
        }
    }
}

/// A help topic's article with its find bar.
public struct GuideArticle: View {
    let topic: GuideTopic
    @ObservedObject var findController: SegmentedFindController
    @ObservedObject var findState: EditorFindState

    public init(topic: GuideTopic, findController: SegmentedFindController) {
        self.topic = topic
        self.findController = findController
        self.findState = findController.findState
    }

    public var body: some View {
        let _ = findController.highlightRevision
        VStack(spacing: 0) {
            if findState.isPresented {
                EditorFindBar(buffer: findController, state: findState, title: "Find in Pre Help")
                Divider()
            }
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(topic.blocks.indices, id: \.self) { index in
                            block(topic.blocks[index], index: index)
                        }
                    }
                    .popupSafeTextSelection()
                    .padding(16)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .id(topic.id)
                .onChange(of: findController.scrollRequest) {
                    if let target = findController.activeMatchTarget {
                        withAnimation(.easeInOut(duration: 0.15)) {
                            proxy.scrollTo(target, anchor: .center)
                        }
                    }
                }
            }
        }
        // Filtering to no topics and back makes a new view, maybe for another article.
        .onAppear { syncSegments() }
        .onChange(of: topic.id) { syncSegments() }
    }

    private func syncSegments() {
        let structured = topic.blocks.enumerated().flatMap { index, block in
            block.findSegments(blockIndex: index)
        }
        findController.structuredSegments = { structured }
        if findState.isPresented { findController.updateFindMatches(jumpToNearest: true) }
    }

    private func block(_ block: ChatMarkdownBlock, index: Int) -> some View {
        MarkdownBlockView(block: block, index: index) { text, id, slice in
            findController.highlighted(text, id: id, sliceUTF16Range: slice)
        }
    }
}
