import EditorCore
import Foundation
import PreWorkspaceUI
import SwiftUI

struct UserGuide: View {
    @ObservedObject var library: GuideLibrary
    @ObservedObject var window: WorkspaceWindowModel
    @StateObject private var findController = SegmentedFindController(displayName: "Pre User Guide")

    private var topics: [GuideTopic] { library.filteredTopics }

    private var selected: GuideTopic? { library.selected }

    var body: some View {
        GeometryReader { geometry in
            if geometry.size.width >= 500 {
                HStack(spacing: 0) {
                    VStack(spacing: 4) {
                        search
                        ScrollView {
                            GuideTopicList(library: library)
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

    private func block(_ block: ChatMarkdownBlock, index: Int) -> some View {
        MarkdownBlockView(block: block, index: index) { text, id, slice in
            findController.highlighted(text, id: id, sliceUTF16Range: slice)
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
