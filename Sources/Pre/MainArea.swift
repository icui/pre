import EditorCore
import SwiftUI

/// The main area. Views, splits and popups arrive in step 2; for now it shows the opened entry,
/// and `Projects` shows the folder's files.
struct MainArea: View {
    let entry: SmartEntry?
    @ObservedObject var model: WorkspaceWindowModel

    var body: some View {
        if model.folder == nil, entry == nil || entry?.kind == .projects {
            NoFolderView(model: model)
        } else if entry?.kind == .projects, let explorer = model.explorer {
            FileExplorer(model: explorer)
                .id(explorer.root)
        } else if let entry {
            ContentUnavailableView {
                Label(entry.title, systemImage: entry.kind.symbolName)
            } description: {
                Text(entry.detail ?? "This view isn't built yet.")
            }
        } else {
            ContentUnavailableView("No View Open", systemImage: "sidebar.left",
                                   description: Text("Choose an entry in the sidebar."))
        }
    }
}

/// A window without a folder offers to open one here; File › Open Folder… does the same.
struct NoFolderView: View {
    @ObservedObject var model: WorkspaceWindowModel
    @ObservedObject private var registry = WorkspaceRegistry.shared
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        ContentUnavailableView {
            Label("No Folder Open", systemImage: "folder")
        } description: {
            Text("Each window works in one folder.")
        } actions: {
            VStack(spacing: 8) {
                Button("Open Folder…") {
                    registry.chooseFolder(from: model, openWindow: openWindow)
                }
                .buttonStyle(.borderedProminent)
                .padding(.bottom, 4)
                ForEach(registry.recents.urls.prefix(5), id: \.self) { url in
                    Button(url.lastPathComponent) {
                        registry.open(url, from: model, openWindow: openWindow)
                    }
                    .buttonStyle(.link)
                    .help(url.path)
                }
            }
        }
    }
}
