import Combine
import EditorCore
import SwiftUI

/// Per-window state. `@State` is a macro in the macOS 27 SDK and the Command Line Tools ship
/// no SwiftUI macro plugin, so window state lives in an `ObservableObject` held by `@StateObject`.
/// It is also the focused scene object that the File and Go menus act on.
@MainActor
final class WorkspaceWindowModel: ObservableObject {
    /// The one folder this window owns, or nil for a window that hasn't opened one yet.
    @Published var folder: URL? {
        didSet {
            guard folder != oldValue else { return }
            explorer = folder.map(FileExplorerModel.init(root:))
        }
    }
    @Published private(set) var explorer: FileExplorerModel?
    @Published var selection: SmartEntry.ID?
    @Published var columnVisibility = NavigationSplitViewVisibility.all
    @Published var inputText = ""
    /// For the Go menu, which lists them even when hidden from the sidebar.
    @Published var persistentEntries: [SmartEntry] = []
}

/// What the sidebar shows: the window's own entries, or a prototype fixture.
enum SidebarSource {
    static let defaultsKey = SidebarFixture.defaultsKey
    /// Stored value for the real entries; any other value names a `SidebarFixture`.
    static let workspace = "workspace"

    static func entries(for name: String, folder: URL?) -> [SmartEntry] {
        if let fixture = SidebarFixture(rawValue: name) { return fixture.entries }
        // Changes joins once Git status exists (PLAN step 6), chats, terminals and builds
        // with their own steps.
        return [.projects, .workspaces]
    }
}

/// One window: the smart-entry sidebar and the main area. Each window owns its own state
/// and at most one folder, which the scene restores with the window.
struct WorkspaceWindow: View {
    static let sceneID = "workspace"

    @Binding var folder: URL?
    @AppStorage(SidebarSource.defaultsKey) private var sourceName = SidebarSource.workspace
    @StateObject private var model = WorkspaceWindowModel()
    @StateObject private var swipe = SwipeController()

    private var list: SidebarList {
        SidebarList(entries: SidebarSource.entries(for: sourceName, folder: model.folder))
    }

    var body: some View {
        NavigationSplitView(columnVisibility: $model.columnVisibility) {
            SmartEntrySidebar(list: list, selection: $model.selection, inputText: $model.inputText)
                .navigationSplitViewColumnWidth(min: 200, ideal: 240, max: 360)
                // Without this, every window after the first opened with a 144 pt sidebar:
                // the column width alone wasn't applied to new windows.
                .frame(minWidth: 200, idealWidth: 240)
                .toolbar(removing: .sidebarToggle)
                // The sidebar's toolbar item stays beside the traffic lights when the sidebar
                // collapses, so one button serves both states. While the sidebar is shown, a
                // flexible spacer pushes it to the sidebar's trailing edge.
                .toolbar {
                    ToolbarSpacer(.flexible, placement: .primaryAction)
                    ToolbarItem(placement: .primaryAction) {
                        SidebarToggleButton(columnVisibility: $model.columnVisibility)
                    }
                    .sharedBackgroundVisibility(.hidden)
                }
        } detail: {
            MainArea(entry: model.selection.flatMap { list.entry(id: $0) }, model: model)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame in
                    swipe.mainAreaFrame = frame
                }
        }
        .navigationTitle(model.folder?.lastPathComponent ?? "Pre")
        .modifier(ProxyIcon(url: model.folder))
        .focusedSceneObject(model)
        .onChange(of: sourceName) {
            model.selection = nil
            refreshEntries()
        }
        .onChange(of: folder) { model.folder = folder }
        .onChange(of: model.folder) {
            folder = model.folder
            WorkspaceRegistry.shared.window(model, holds: model.folder)
            // A newly opened folder shows its files.
            if model.folder != nil { model.selection = SmartEntry.projects.id }
            refreshEntries()
        }
        // Popups float over the whole window so the transform can start at a sidebar row.
        .overlay { PopupLayer(controller: swipe).ignoresSafeArea() }
        // After the overlay, so the popup's content sees them too.
        .environmentObject(swipe)
        .environmentObject(model)
        .background { WindowReader { swipe.window = $0 } }
        .onAppear {
            model.folder = folder
            WorkspaceRegistry.shared.window(model, holds: model.folder)
            refreshEntries()
        }
        .onDisappear { WorkspaceRegistry.shared.window(model, holds: nil) }
    }

    private func refreshEntries() {
        let list = list
        model.persistentEntries = list.persistent
        swipe.entryLookup = { list.entry(id: $0) }
    }
}

/// The folder's proxy icon in the title bar, Command-click for its path.
private struct ProxyIcon: ViewModifier {
    let url: URL?

    func body(content: Content) -> some View {
        if let url {
            content.navigationDocument(url)
        } else {
            content
        }
    }
}
