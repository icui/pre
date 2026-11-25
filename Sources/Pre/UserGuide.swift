import Foundation
import SwiftUI

private struct GuideTopic: Identifiable {
    let id: URL
    let title: String
    let blocks: [Block]

    var icon: (symbol: String, color: Color) {
        switch id.deletingPathExtension().lastPathComponent {
        case "01-workspaces": ("folder.fill", .blue)
        case "02-editing": ("pencil", .orange)
        case "03-unified-input": ("magnifyingglass", .indigo)
        case "04-terminal-and-tasks": ("terminal.fill", .gray)
        case "05-git": ("arrow.triangle.branch", .green)
        case "06-settings": ("gearshape.fill", .gray)
        case "07-on-device-intelligence": ("sparkles", .purple)
        default: ("book.fill", .blue)
        }
    }

    struct Block {
        let kind: PresentationIntent.Kind
        let text: AttributedString
    }

    init(url: URL) throws {
        let source = try String(contentsOf: url, encoding: .utf8)
        let article = try AttributedString(markdown: source)
        id = url
        title = String(source.prefix(while: { !$0.isNewline }).dropFirst(2))
        blocks = article.runs[\.presentationIntent].compactMap { intent, range in
            guard let kind = intent?.components.first?.kind else { return nil }
            return Block(kind: kind, text: AttributedString(article[range]))
        }
    }
}

private final class GuideLibrary: ObservableObject {
    let topics: [GuideTopic]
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
    @StateObject private var library = GuideLibrary()

    var body: some View {
        HSplitView {
            List(library.topics, selection: Binding(
                get: { library.selection },
                set: { if let topic = $0 { library.selection = topic } }
            )) { topic in
                Label {
                    Text(topic.title)
                } icon: {
                    Image(systemName: topic.icon.symbol)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 24, height: 24)
                        .background(topic.icon.color.gradient, in: RoundedRectangle(cornerRadius: 6))
                        .accessibilityHidden(true)
                }
                .padding(.vertical, 3)
                .tag(topic.id)
            }
            .listStyle(.sidebar)
            .accessibilityLabel("Guide topics")
            .frame(minWidth: 210, idealWidth: 245, maxWidth: 310, maxHeight: .infinity)

            if let topic = library.topics.first(where: { $0.id == library.selection }) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        ForEach(topic.blocks.indices, id: \.self) { index in
                            block(topic.blocks[index])
                        }
                    }
                    .textSelection(.enabled)
                    .padding(24)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .id(topic.id)
                .frame(minWidth: 340)
            } else {
                Text(library.error ?? "Choose a topic.").frame(maxWidth: .infinity)
            }
        }
        .frame(minHeight: 320, maxHeight: .infinity)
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
    @MainActor private static let controller: NSWindowController = {
        let window = NSWindow(contentViewController: NSHostingController(rootView: UserGuide()))
        window.title = "Pre User Guide"
        window.setContentSize(NSSize(width: 790, height: 530))
        window.center()
        window.setFrameAutosaveName("Pre User Guide")
        return NSWindowController(window: window)
    }()

    var body: some Commands {
        CommandGroup(replacing: .help) {
            Button("Pre User Guide") { Self.controller.showWindow(nil) }
                .keyboardShortcut("?", modifiers: .command)
        }
    }
}
