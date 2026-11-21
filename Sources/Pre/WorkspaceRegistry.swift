import AppKit
import Combine
import EditorCore
import SwiftUI

/// App-wide record of which folder each window holds and of File › Open Recent. Everything
/// else belongs to a window.
@MainActor
final class WorkspaceRegistry: ObservableObject {
    static let shared = WorkspaceRegistry()
    static let recentsKey = "PreRecentFolders"

    @Published private(set) var recents: RecentFolders
    private var openFolders: [ObjectIdentifier: URL] = [:]

    private init() {
        var recents = RecentFolders(paths: UserDefaults.standard.stringArray(forKey: Self.recentsKey) ?? [])
        recents.removeMissing()
        self.recents = recents
    }

    func isOpen(_ url: URL) -> Bool {
        openFolders.values.contains { $0.path == url.standardizedFileURL.path }
    }

    func window(_ window: WorkspaceWindowModel, holds folder: URL?) {
        openFolders[ObjectIdentifier(window)] = folder?.standardizedFileURL
    }

    func noteRecent(_ url: URL) { update { $0.note(url) } }
    func clearRecents() { update { $0.clear() } }

    private func update(_ change: (inout RecentFolders) -> Void) {
        change(&recents)
        UserDefaults.standard.set(recents.paths, forKey: Self.recentsKey)
    }

    /// Shows the folder in a window: the asking window if it has none yet, the window that
    /// already holds it, or a new one. One folder per window.
    func open(_ url: URL, from window: WorkspaceWindowModel?, openWindow: OpenWindowAction) {
        let url = url.standardizedFileURL
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            update { $0.remove(url) }
            NSSound.beep()
            return
        }
        noteRecent(url)
        if let window, window.folder == nil, !isOpen(url) {
            window.folder = url
        } else {
            // A window presenting this value is brought to the front instead of duplicated.
            openWindow(id: WorkspaceWindow.sceneID, value: url)
        }
    }

    /// File › Open Folder…
    func chooseFolder(from window: WorkspaceWindowModel?, openWindow: OpenWindowAction) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Open"
        panel.message = "Choose a folder to open in its own window."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        open(url, from: window, openWindow: openWindow)
    }
}
