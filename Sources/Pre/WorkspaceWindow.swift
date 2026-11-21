import Combine
import EditorCore
import SwiftUI

/// Per-window state. `@State` is a macro in the macOS 27 SDK and the Command Line Tools ship
/// no SwiftUI macro plugin, so window state lives in an `ObservableObject` held by `@StateObject`.
/// It is also the focused scene object that the File and Go menus act on.
@MainActor
final class WorkspaceWindowModel: ObservableObject {
    /// The main folder (the scene's value, restored with the window) and reference folders.
    @Published private(set) var folders = WindowFolders()
    @Published var selection: SmartEntry.ID?
    @Published var columnVisibility = NavigationSplitViewVisibility.all
    @Published var inputText = ""
    /// For the Go menu, which lists them even when hidden from the sidebar.
    @Published var persistentEntries: [SmartEntry] = []
    /// One explorer per folder, kept so expansion and selection survive switching entries.
    private var explorers: [URL: FileExplorerModel] = [:]
    /// What the main area shows, and the files opened in this window (listed in the sidebar).
    @Published var layout = MainAreaLayout()
    @Published private(set) var recentFiles = RecentFiles()
    /// One buffer per open file, kept so edits survive switching entries.
    private var buffers: [URL: FileBuffer] = [:]

    func buffer(for url: URL) -> FileBuffer {
        let url = FileNode.canonical(url)
        if let buffer = buffers[url] { return buffer }
        let buffer = FileBuffer(url: url)
        buffers[url] = buffer
        return buffer
    }

    /// Opens a file from an explorer: lists it in the sidebar and selects it. The window's
    /// layout follows the selection.
    func openFile(_ url: URL, relativeTo folder: URL?) {
        let entry = SmartEntry.file(url, relativeTo: folder)
        recentFiles.record(entry)
        selection = entry.id
    }

    var mainFolder: URL? { folders.main }

    /// Sets the main folder once, loads its references from `.pre/`, and shows its files.
    func open(main url: URL) {
        guard folders.setMain(url), let main = folders.main else { return }
        folders.setReferences(ReferenceStore.load(main: main))
        // Follows the setting for an existing `.pre/`; a new one gets it when first written.
        try? PreFolder.applyGitSetting(main: main, keepOutOfGit: Self.keepsDotPreOutOfGit)
        selection = SmartEntry.folderID(main)
    }

    /// Adds a reference folder and shows it; an existing folder is just shown.
    @discardableResult
    func addReference(_ url: URL) -> WindowFolders.AddResult {
        let result = folders.addReference(url)
        if result == .added { saveReferences() }
        if result != .noMainFolder { selection = SmartEntry.folderID(url) }
        return result
    }

    func removeReference(_ url: URL) {
        if selection == SmartEntry.folderID(url) { selection = folders.main.map(SmartEntry.folderID) }
        folders.removeReference(url)
        explorers[FileNode.canonical(url)] = nil
        saveReferences()
    }

    /// Go › Home: pinned without a folder, otherwise shown as an ordinary entry.
    func showHome() {
        if folders.main != nil { folders.isHomeShown = true }
        selection = SmartEntry.homeID
    }

    /// On unless turned off (`-PreKeepDotPreOutOfGit NO` until the Settings switch, step 16).
    static var keepsDotPreOutOfGit: Bool {
        // `bool(forKey:)`, not `as? Bool`: a launch argument arrives as the string "NO".
        let defaults = UserDefaults.standard
        return defaults.object(forKey: PreFolder.keepOutOfGitKey) == nil || defaults.bool(forKey: PreFolder.keepOutOfGitKey)
    }

    func explorer(for folder: URL) -> FileExplorerModel {
        let folder = FileNode.canonical(folder)
        if let explorer = explorers[folder] { return explorer }
        let explorer = FileExplorerModel(root: folder)
        explorers[folder] = explorer
        return explorer
    }

    private func saveReferences() {
        guard let main = folders.main else { return }
        do {
            try ReferenceStore.save(folders.references, main: main, keepOutOfGit: Self.keepsDotPreOutOfGit)
        } catch {
            NSLog("Pre: couldn't save reference folders: \(error)")
        }
    }
}

/// What the sidebar shows: the window's own entries, or a prototype fixture.
enum SidebarSource {
    static let defaultsKey = SidebarFixture.defaultsKey
    /// Stored value for the real entries; any other value names a `SidebarFixture`.
    static let workspace = "workspace"

    static func entries(for name: String, folders: WindowFolders, recentFiles: [SmartEntry] = []) -> [SmartEntry] {
        if let fixture = SidebarFixture(rawValue: name) { return fixture.entries }
        return folders.entries + recentFiles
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
        SidebarList(entries: SidebarSource.entries(for: sourceName, folders: model.folders,
                              recentFiles: model.recentFiles.entries))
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
            MainArea(entry: model.layout.focusedEntry.flatMap { list.entry(id: $0) }, model: model)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame in
                    swipe.mainAreaFrame = frame
                }
        }
        .navigationTitle(model.mainFolder?.lastPathComponent ?? "Pre")
        .modifier(ProxyIcon(url: model.mainFolder))
        .focusedSceneObject(model)
        // Selecting an entry opens it at its kind's default location.
        .onChange(of: model.selection) {
            if let id = model.selection, let entry = list.entry(id: id) {
                model.layout.openAtDefault(entry)
            }
        }
        .onChange(of: sourceName) {
            model.layout = MainAreaLayout()
            model.selection = nil
            refreshEntries()
        }
        .onChange(of: folder) { if let folder { model.open(main: folder) } }
        .onChange(of: model.folders) {
            if folder != model.mainFolder { folder = model.mainFolder }
            WorkspaceRegistry.shared.window(model, holds: model.mainFolder)
            refreshEntries()
        }
        // Popups float over the whole window so the transform can start at a sidebar row.
        .overlay { PopupLayer(controller: swipe).ignoresSafeArea() }
        // After the overlay, so the popup's content sees them too.
        .environmentObject(swipe)
        .environmentObject(model)
        .background { WindowReader { swipe.window = $0 } }
        .onAppear {
            if let folder { model.open(main: folder) } else { model.selection = SmartEntry.homeID }
            WorkspaceRegistry.shared.window(model, holds: model.mainFolder)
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
