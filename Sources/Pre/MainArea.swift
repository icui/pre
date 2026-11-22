import EditorCore
import SwiftUI

/// One entry's content inside a pane or popup card: Home, a folder's file explorer, a file's
/// editor, or a placeholder for kinds not built yet. With no entry, the empty main area.
struct MainArea: View {
    let entry: SmartEntry?
    @ObservedObject var model: WorkspaceWindowModel

    var body: some View {
        if entry?.kind == .home || (entry == nil && model.mainFolder == nil) {
            HomeView(model: model)
        } else if let entry, entry.kind == .mainFolder || entry.kind == .referenceFolder, let url = entry.url {
            let explorer = model.explorer(for: url)
            FileExplorer(model: explorer, window: model)
                .id(explorer.root)
        } else if let entry, entry.kind == .file, let url = entry.url {
            let buffer = model.buffer(for: url)
            if let failure = buffer.failure {
                FileErrorView(url: url, message: failure)
            } else {
                TextEditorView(buffer: buffer)
                    .id(url)
            }
        } else if let entry {
            ContentUnavailableView {
                Label(entry.title, systemImage: entry.kind.symbolName)
            } description: {
                Text(entry.detail ?? "This view isn't built yet.")
            }
        } else {
            ContentUnavailableView("No View Open", systemImage: "sidebar.left",
                                   description: Text("Choose an entry in the sidebar."))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
                .onTapGesture { model.escape() }
        }
    }
}

/// Home: open a folder or pick a recent one. Pinned while the window has no folder; with one,
/// Go › Home brings it back.
struct HomeView: View {
    @ObservedObject var model: WorkspaceWindowModel
    @ObservedObject private var registry = WorkspaceRegistry.shared
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        ContentUnavailableView {
            Label(model.mainFolder == nil ? "No Folder Open" : "Home", systemImage: "house")
        } description: {
            Text(model.mainFolder == nil
                 ? "Open a main folder for this window. Add reference folders beside it later."
                 : "Open another folder in a new window, or add one to this window as a reference.")
        } actions: {
            VStack(spacing: 8) {
                HStack {
                    Button("Open Folder…") {
                        registry.chooseFolder(from: model, openWindow: openWindow)
                    }
                    .buttonStyle(.borderedProminent)
                    if model.mainFolder != nil {
                        Button("Add Reference Folder…") { registry.chooseReferences(for: model) }
                    }
                }
                .padding(.bottom, 4)
                ForEach(registry.recents.urls, id: \.self) { url in
                    Button(url.lastPathComponent) {
                        registry.open(url, from: model, openWindow: openWindow)
                    }
                    .buttonStyle(.link)
                    .help(url.path)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            Color.clear.contentShape(Rectangle()).onTapGesture { model.escape() }
        }
    }
}
