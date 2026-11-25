import EditorCore
import Foundation
import SwiftUI

private extension GuideTopic {
    var symbolName: String {
        switch id.deletingPathExtension().lastPathComponent {
        case "01-workspaces": "folder"
        case "02-editing": "pencil"
        case "03-unified-input": "magnifyingglass"
        case "04-terminal-and-tasks": "terminal"
        case "05-git": "arrow.triangle.branch"
        case "06-settings": "gearshape"
        case "07-on-device-intelligence": "sparkles"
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
                    PaneDivider()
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
                    PaneDivider()
                    article
                }
            }
        }
        .accessibilityIdentifier("PreUserGuide")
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
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    ForEach(topic.blocks.indices, id: \.self) { index in
                        block(topic.blocks[index])
                    }
                }
                .popupSafeTextSelection()
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .id(topic.id)
        } else {
            Text(library.error ?? "No matching topics").foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    @ViewBuilder
    private func block(_ block: GuideTopic.Block) -> some View {
        switch block.kind {
        case .header(let level):
            Text(block.text).font(level == 1 ? .title : .headline)
                .accessibilityAddTraits(.isHeader)
        case .codeBlock:
            Text(String(block.text.characters).trimmingCharacters(in: .newlines))
                .font(.system(.body, design: .monospaced))
                .padding(10)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 6))
        default:
            Text(block.text)
        }
    }
}

struct GuideCommands: Commands {
    @FocusedObject private var window: WorkspaceWindowModel?
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(replacing: .help) {
            Button(EditorCommand.userGuide.descriptor.title) {
                let registry = WorkspaceRegistry.shared
                if let target = window ?? registry.activeWindow ?? registry.windows.first {
                    target.window?.makeKeyAndOrderFront(nil)
                    target.showGuide()
                } else {
                    registry.pendingUtility = .userGuide
                    openWindow(id: WorkspaceWindow.sceneID)
                }
            }
            .commandShortcut(.userGuide, window?.commands ?? CommandRegistry())
        }
    }
}
