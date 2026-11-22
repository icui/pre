import Combine
import EditorCore
import SwiftUI

/// The workspace file explorer that `Projects` opens. Kept by the window, so expanded folders
/// and the selection survive switching to another entry and back.
@MainActor
final class FileExplorerModel: ObservableObject {
    @Published var outline: FileOutline
    @Published var selection: URL?

    var root: URL { outline.root }

    init(root: URL) {
        outline = FileOutline(root: root)
    }
}

/// A flat `List` of the outline's visible rows, with the disclosure chevrons drawn here.
/// Nested `DisclosureGroup`s left stale rows on screen after collapsing and re-expanding.
struct FileExplorer: View {
    @ObservedObject var model: FileExplorerModel
    @ObservedObject var window: WorkspaceWindowModel

    var body: some View {
        List(selection: $model.selection) {
            ForEach(model.outline.rows) { row in
                FileExplorerRow(row: row) { model.outline.toggle(row.node.url) }
                    .tag(row.node.url)
                    .listRowSeparator(.hidden)
            }
        }
        .scrollContentBackground(.hidden)
        // Double-click or Return: a folder opens or closes, a file opens in the main area.
        .contextMenu(forSelectionType: URL.self) { _ in
            EmptyView()
        } primaryAction: { urls in
            for url in urls {
                guard let row = model.outline.rows.first(where: { $0.id == url }) else { continue }
                if row.node.isDirectory {
                    model.outline.toggle(url)
                } else {
                    window.openFile(url, relativeTo: model.root)
                }
            }
        }
        .onKeyPress(.rightArrow) { moveSelection { $0.moveRight(from: $1) } }
        .onKeyPress(.leftArrow) { moveSelection { $0.moveLeft(from: $1) } }
        // Escape gives the keys back to the window, as in an editor.
        .onExitCommand { window.window?.makeFirstResponder(nil) }
        .overlay {
            if let failure = model.outline.failures[model.root] {
                ContentUnavailableView("Can't Read Folder", systemImage: "exclamationmark.triangle",
                                       description: Text(failure))
            } else if model.outline.rows.isEmpty {
                ContentUnavailableView("Empty Folder", systemImage: "folder")
            }
        }
        .accessibilityLabel("Files in \(model.root.lastPathComponent)")
    }

    private func moveSelection(_ move: (inout FileOutline, URL) -> URL) -> KeyPress.Result {
        guard let selection = model.selection else { return .ignored }
        model.selection = move(&model.outline, selection)
        return .handled
    }
}

struct FileExplorerRow: View {
    let row: FileOutline.Row
    let toggle: () -> Void

    var body: some View {
        HStack(spacing: 4) {
            if row.node.isDirectory {
                Button(action: toggle) {
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .rotationEffect(.degrees(row.isExpanded ? 90 : 0))
                        .frame(width: 16, height: 16)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(row.isExpanded ? "Collapse \(row.node.name)" : "Expand \(row.node.name)")
            } else {
                Color.clear.frame(width: 16, height: 16)
            }
            Label(row.node.name, systemImage: row.node.isDirectory ? "folder" : "doc")
        }
        .padding(.leading, CGFloat(row.depth) * 16)
    }
}
