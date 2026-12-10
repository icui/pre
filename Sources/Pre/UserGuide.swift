import EditorCore
import Foundation
import SwiftUI

private extension GuideTopic {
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
        default: "book"
        }
    }
}

final class GuideLibrary: ObservableObject {
    let topics: [GuideTopic]
    @Published var filter = ""
    @Published var selection: URL?
    let error: String?

    init() {
        do {
            let urls = Bundle.main.urls(forResourcesWithExtension: "md", subdirectory: "Help") ?? []
            topics = try urls.sorted { $0.lastPathComponent < $1.lastPathComponent }.map(GuideTopic.init)
            selection = topics.first?.id
            error = topics.isEmpty ? "The bundled guide is missing." : nil
        } catch {
            topics = []
            self.error = error.localizedDescription
        }
    }
}

struct UserGuide: View {
    @ObservedObject var library: GuideLibrary
    @ObservedObject var window: WorkspaceWindowModel
    @StateObject private var findController = SegmentedFindController(displayName: "Pre User Guide")

    private var topics: [GuideTopic] {
        library.filter.isEmpty ? library.topics : library.topics.filter { $0.score(library.filter) != nil }
    }

    private var selected: GuideTopic? {
        topics.first { $0.id == library.selection } ?? topics.first
    }

    var body: some View {
        GeometryReader { geometry in
            if geometry.size.width >= 500 {
                HStack(spacing: 0) {
                    VStack(spacing: 4) {
                        search
                        ScrollView {
                            VStack(spacing: 2) {
                                ForEach(topics) { topic in
                                    Button {
                                        library.selection = topic.id
                                    } label: {
                                        let isSelected = topic.id == selected?.id
                                        HStack(spacing: 8) {
                                            Image(systemName: topic.symbolName)
                                                .font(.system(size: 13))
                                                .foregroundStyle(isSelected ? Color.accentColor : .secondary)
                                                .frame(width: 18)
                                            Text(topic.title)
                                                .font(.callout)
                                                .foregroundStyle(isSelected ? .primary : .secondary)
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
                    .frame(width: 190)
                    Divider()
                    article
                }
            } else {
                VStack(spacing: 0) {
                    search
                    if let selected {
                        Menu(selected.title) {
                            ForEach(topics) { topic in
                                Button(topic.title) { library.selection = topic.id }
                            }
                        }
                        .padding(.horizontal, 10)
                        .padding(.bottom, 6)
                    }
                    Divider()
                    article
                }
            }
        }
        .accessibilityIdentifier("PreUserGuide")
        .registerPaneFind(findController, entryID: SmartEntry.userGuide.id, in: window)
    }

    private var search: some View {
        PaneSearchField(placeholder: "Filter help…", text: $library.filter,
                        accessibilityID: "PreGuideSearchField")
            .padding(.horizontal, 8)
            .paneInputSurface(cornerRadius: 6)
            .padding(8)
    }

    @ViewBuilder
    private var article: some View {
        if let topic = selected {
            UserGuideArticleView(topic: topic, findController: findController, findState: findController.findState)
        } else {
            Text(library.error ?? "No matching topics").foregroundStyle(.paneSecondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

private struct UserGuideArticleView: View {
    let topic: GuideTopic
    @ObservedObject var findController: SegmentedFindController
    @ObservedObject var findState: EditorFindState

    var body: some View {
        let _ = findController.highlightRevision
        VStack(spacing: 0) {
            if findState.isPresented {
                EditorFindBar(buffer: findController, state: findState, title: "Find in User Guide")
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
        .onAppear { syncSegments() }
        .onChange(of: topic.id) {
            syncSegments()
            if findState.isPresented {
                findController.updateFindMatches(jumpToNearest: true)
            }
        }
    }

    private func syncSegments() {
        let structured = topic.blocks.enumerated().flatMap { index, block in
            block.findSegments(blockIndex: index)
        }
        findController.structuredSegments = { structured }
    }

    @ViewBuilder
    private func block(_ block: ChatMarkdownBlock, index: Int) -> some View {
        let blockTarget = AnyHashable(MarkdownFindTarget.block(index))
        switch block {
        case let .heading(text, level):
            Text(findController.highlighted(text, id: blockTarget))
                .font(level == 1 ? .title : (level == 2 ? .title3.weight(.semibold) : .headline))
                .padding(.top, level == 1 ? 0 : (level == 2 ? 6 : 2))
                .accessibilityAddTraits(.isHeader)
                .id(blockTarget)
        case let .paragraph(text, quoteDepth):
            quoted(depth: quoteDepth) {
                Text(findController.highlighted(text, id: blockTarget))
                    .fixedSize(horizontal: false, vertical: true)
            }
            .id(blockTarget)
        case let .listItem(text, marker, checked, depth, quoteDepth):
            quoted(depth: quoteDepth) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    if let checked {
                        if let marker, marker != "•" {
                            Text(marker)
                                .foregroundStyle(.secondary)
                                .frame(minWidth: 18, alignment: .trailing)
                        }
                        Image(systemName: checked ? "checkmark.square.fill" : "square")
                            .foregroundStyle(checked ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.secondary))
                            .frame(minWidth: 14, alignment: .center)
                            .accessibilityLabel(checked ? "Checked" : "Unchecked")
                    } else {
                        Text(marker ?? "")
                            .foregroundStyle(.secondary)
                            .frame(minWidth: marker == "•" ? 10 : 18, alignment: .trailing)
                    }
                    Text(findController.highlighted(text, id: blockTarget))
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
                            Text(findController.highlighted(header[col], id: target))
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
                            Text(findController.highlighted(rows[row][col], id: target))
                                .fixedSize(horizontal: false, vertical: true)
                                .id(target)
                        }
                    }
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 8).strokeBorder(.separator))
        case let .code(text):
            let chunks = MarkdownCodeChunks.chunks(for: text)
            ScrollView(.horizontal, showsIndicators: true) {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(chunks, id: \.index) { chunk in
                        Text(findController.highlighted(AttributedString(chunk.text), id: blockTarget, sliceUTF16Range: chunk.utf16Range))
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
                    .foregroundStyle(.secondary)
            }
            .padding(.leading, CGFloat(max(depth - 1, 0)) * 12)
        } else {
            content()
        }
    }
}

struct GuideCommands: Commands {
    @FocusedObject private var window: WorkspaceWindowModel?
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(replacing: .help) {
            Button(EditorCommand.quickStart.descriptor.title) {
                openGuide(quickStart: true)
            }
            .commandShortcut(.quickStart, window?.commands ?? CommandRegistry())
            Button(EditorCommand.userGuide.descriptor.title) {
                openGuide(quickStart: false)
            }
            .commandShortcut(.userGuide, window?.commands ?? CommandRegistry())
        }
    }

    private func openGuide(quickStart: Bool) {
        let registry = WorkspaceRegistry.shared
        if let target = window ?? registry.activeWindow ?? registry.windows.first {
            target.window?.makeKeyAndOrderFront(nil)
            if quickStart { target.showQuickStart() } else { target.showGuide() }
        } else {
            registry.pendingUtility = quickStart ? .quickStart : .userGuide
            openWindow(id: WorkspaceWindow.sceneID)
        }
    }
}
