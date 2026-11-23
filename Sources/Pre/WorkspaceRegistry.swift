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
    private let models = NSHashTable<WorkspaceWindowModel>.weakObjects()
    /// Cancelling runs handed off by recently closed windows, kept visible to app quit
    /// until their process groups finish exiting (including any SIGKILL grace period).
    private var drainingRuns: [ProcessRunID: ProcessRun] = [:]

    /// Every open window, for quitting with unsaved files.
    var windows: [WorkspaceWindowModel] { models.allObjects }

    /// Every active run across open windows, recently closed windows still draining,
    /// and app-level probes (login-shell capture and CLI version checks) on `ProcessRunner.shared`.
    var allActiveRuns: [ProcessRun] {
        var byID: [ProcessRunID: ProcessRun] = drainingRuns
        for window in windows {
            for run in window.processes.activeRuns {
                byID[run.id] = run
            }
        }
        for run in ProcessRunner.shared.activeRuns {
            byID[run.id] = run
        }
        return Array(byID.values)
    }

    private init() {
        var recents = RecentFolders(paths: UserDefaults.standard.stringArray(forKey: Self.recentsKey) ?? [])
        recents.removeMissing()
        self.recents = recents
    }

    func isOpen(_ url: URL) -> Bool {
        openFolders.values.contains { $0.path == url.standardizedFileURL.path }
    }

    func window(_ window: WorkspaceWindowModel, holds folder: URL?) {
        models.add(window)
        openFolders[ObjectIdentifier(window)] = folder?.standardizedFileURL
    }

    func windowClosed(_ window: WorkspaceWindowModel) {
        trackDrainingRuns(window.processes.drainActiveRuns())
        models.remove(window)
        openFolders[ObjectIdentifier(window)] = nil
    }

    private func trackDrainingRuns(_ runs: [ProcessRun]) {
        for run in runs {
            drainingRuns[run.id] = run
            Task { @MainActor [weak self] in
                _ = await run.wait()
                self?.drainingRuns.removeValue(forKey: run.id)
            }
        }
    }

    func noteRecent(_ url: URL) { update { $0.note(url) } }
    func clearRecents() { update { $0.clear() } }

    private func update(_ change: (inout RecentFolders) -> Void) {
        change(&recents)
        UserDefaults.standard.set(recents.paths, forKey: Self.recentsKey)
    }

    /// Shows the folder as a main folder: in the asking window if it has none yet, in the
    /// window whose main folder it already is, or in a new window.
    func open(_ url: URL, from window: WorkspaceWindowModel?, openWindow: OpenWindowAction) {
        let url = url.standardizedFileURL
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            update { $0.remove(url) }
            NSSound.beep()
            return
        }
        noteRecent(url)
        if let window, window.mainFolder == nil, !isOpen(url) {
            window.open(main: url)
        } else {
            // A window presenting this value is brought to the front instead of duplicated.
            openWindow(id: WorkspaceWindow.sceneID, value: url)
        }
    }

    /// File › Open Folder…
    func chooseFolder(from window: WorkspaceWindowModel?, openWindow: OpenWindowAction) {
        guard let url = Self.runPanel(prompt: "Open", message: "Choose a folder to open as a window's main folder.").first else { return }
        open(url, from: window, openWindow: openWindow)
    }

    /// File › Add Reference Folder…: folders to read and edit beside the main folder.
    func chooseReferences(for window: WorkspaceWindowModel) {
        let urls = Self.runPanel(prompt: "Add", message: "Choose folders to add as references. Git and tasks stay with the main folder.",
                                 multiple: true)
        for url in urls where window.addReference(url) == .alreadyMain { NSSound.beep() }
    }

    private static func runPanel(prompt: String, message: String, multiple: Bool = false) -> [URL] {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = multiple
        panel.prompt = prompt
        panel.message = message
        return panel.runModal() == .OK ? panel.urls : []
    }
}
