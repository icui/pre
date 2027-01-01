import EditorCore
import Foundation
import PreWorkspaceUI
import SwiftUI

struct UserGuide: View {
    @ObservedObject var library: GuideLibrary
    @ObservedObject var window: WorkspaceWindowModel
    @StateObject private var findController = SegmentedFindController(displayName: "Pre Help")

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
            GuideArticle(topic: topic, findController: findController)
        } else {
            Text(library.error ?? "No matching topics").foregroundStyle(.paneSecondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

struct GuideCommands: Commands {
    @FocusedObject private var window: WorkspaceWindowModel?
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(replacing: .help) {
            Button(EditorCommand.userGuide.descriptor.title) {
                openGuide()
            }
            .commandShortcut(.userGuide, window?.commands ?? CommandRegistry())
        }
    }

    private func openGuide() {
        let registry = WorkspaceRegistry.shared
        if let target = window ?? registry.activeWindow ?? registry.windows.first {
            target.window?.makeKeyAndOrderFront(nil)
            target.showGuide()
        } else {
            registry.pendingUtility = .userGuide
            openWindow(id: WorkspaceWindow.sceneID)
        }
    }
}
