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
    /// Most recently focused workspace window, for routing app-level commands such as `⌘,`.
    @Published private(set) var activeWindow: WorkspaceWindowModel?
    /// App command to present after opening a Home window from a zero-window state.
    var pendingUtility: EditorCommand?
    /// Files to open in the Home window that opening from outside started with no window open.
    var pendingFiles: [URL] = []
    private var openFolders: [ObjectIdentifier: URL] = [:]
    private var resolvedFolders: [ObjectIdentifier: String] = [:]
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

    /// Resolves symlinks so `/tmp/repo` and `/private/tmp/repo` match the same open window.
    private static func resolvedPath(for url: URL) -> String {
        FileNode.canonical(url).resolvingSymlinksInPath().standardizedFileURL.path
    }

    /// Fast check for a path already resolved by Git (e.g. `GitWorktree.path`).
    func isOpenResolvedPath(_ path: String) -> Bool {
        if resolvedFolders.values.contains(path) { return true }
        let target = Self.resolvedPath(for: URL(filePath: path))
        return resolvedFolders.values.contains(target)
    }

    func window(for url: URL) -> WorkspaceWindowModel? {
        let target = Self.resolvedPath(for: url)
        return windows.first { model in
            if let cached = resolvedFolders[ObjectIdentifier(model)] {
                return cached == target
            }
            guard let main = model.mainFolder else { return false }
            let resolved = Self.resolvedPath(for: main)
            resolvedFolders[ObjectIdentifier(model)] = resolved
            return resolved == target
        }
    }

    /// What in this app is using a managed worktree: runs, terminals and windows on it.
    func worktreeUsers(of folder: URL) -> [String] {
        let root = Self.resolvedPath(for: folder)
        func isInside(_ url: URL) -> Bool {
            let path = Self.resolvedPath(for: url)
            return path == root || path.hasPrefix(root + "/")
        }
        var users = RunWorktreeLeases.shared.users(of: folder).map { "“\($0.label)”" }
        for window in windows {
            if let main = window.mainFolder, isInside(main) { users.append("its window") }
            // Where each shell is now, after any `cd`. One at its prompt would lose its folder too.
            users += window.terminals.sessions.filter { session in
                guard session.isAlive, session.host == nil else { return false }
                let controller = window.terminalControllers[session.id]
                controller?.refreshDirectory()
                return isInside(controller?.directory ?? session.workingDirectory)
            }.map { "terminal “\($0.title)”" }
        }
        return users
    }

    func isOpen(_ url: URL) -> Bool {
        let target = Self.resolvedPath(for: url)
        if resolvedFolders.values.contains(target) { return true }
        return window(for: url) != nil
    }

    func noteActive(_ window: WorkspaceWindowModel) {
        models.add(window)
        if activeWindow !== window {
            activeWindow = window
        }
    }

    func window(_ window: WorkspaceWindowModel, holds folder: URL?) {
        models.add(window)
        openFolders[ObjectIdentifier(window)] = folder?.standardizedFileURL
        resolvedFolders[ObjectIdentifier(window)] = folder.map(Self.resolvedPath(for:))
        if activeWindow == nil || activeWindow === window {
            activeWindow = window
            objectWillChange.send()
        }
    }

    func windowClosed(_ window: WorkspaceWindowModel) {
        trackDrainingRuns(window.processes.drainActiveRuns())
        models.remove(window)
        openFolders[ObjectIdentifier(window)] = nil
        resolvedFolders[ObjectIdentifier(window)] = nil
        if activeWindow === window {
            activeWindow = windows.first(where: { $0.mainFolder != nil }) ?? windows.first
        }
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

    /// Shows the folder as a main folder: brings an existing window for that folder forward
    /// (comparing resolved paths so symlinks never duplicate a window), opens in the asking
    /// window if it has no main folder yet, or opens a new window.
    func open(_ url: URL, from window: WorkspaceWindowModel?, openWindow: OpenWindowAction) {
        let url = FileNode.canonical(url)
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            update { $0.remove(url) }
            NSSound.beep()
            return
        }
        noteRecent(url)
        if let existing = self.window(for: url) {
            existing.window?.makeKeyAndOrderFront(nil)
            return
        }
        if let window, window.mainFolder == nil, !isOpen(url) {
            window.open(main: url)
        } else {
            // A window presenting this value is brought to the front instead of duplicated.
            openWindow(id: WorkspaceWindow.sceneID, value: url)
        }
    }

    /// Folders open as workspace windows; each file opens in the window whose main or reference
    /// folder holds it (including a folder opened by this same call), else the frontmost window,
    /// else a new Home window.
    func openFromOutside(_ urls: [URL], openWindow: OpenWindowAction) {
        var files: [URL] = []
        var newFolders: [URL] = []
        for url in urls.map(FileNode.canonical) {
            if (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                open(url, from: activeWindow, openWindow: openWindow)
                // Its new window registers only once it appears.
                if window(for: url) == nil { newFolders.append(url) }
            } else if FileManager.default.fileExists(atPath: url.path) {
                files.append(url)
            }
        }
        guard !files.isEmpty else { return }
        let fallback = activeWindow ?? windows.first
        var byWindow: [(window: WorkspaceWindowModel, files: [URL])] = []
        var needsHome = false
        for file in files {
            if let target = windows.first(where: { $0.containingFolder(of: file) != nil }) {
                if let index = byWindow.firstIndex(where: { $0.window === target }) {
                    byWindow[index].files.append(file)
                } else {
                    byWindow.append((target, [file]))
                }
            } else if newFolders.contains(where: { DiskChanges.url(file, isAtOrUnder: $0) }) {
                pendingFiles.append(file)
            } else if let fallback {
                if let index = byWindow.firstIndex(where: { $0.window === fallback }) {
                    byWindow[index].files.append(file)
                } else {
                    byWindow.append((fallback, [file]))
                }
            } else {
                pendingFiles.append(file)
                needsHome = true
            }
        }
        // Last to the front is the window holding the first file named.
        for (window, files) in byWindow.reversed() {
            window.window?.makeKeyAndOrderFront(nil)
            window.openAll(files)
        }
        if needsHome { openWindow(id: WorkspaceWindow.sceneID) }
        NSApp.activate()
    }

    /// Takes the pending files a newly shown window should open: those under its folders, or
    /// all of them for a Home window.
    func takePendingFiles(for window: WorkspaceWindowModel) -> [URL] {
        let mine = pendingFiles.filter { window.mainFolder == nil || window.containingFolder(of: $0) != nil }
        pendingFiles.removeAll { mine.contains($0) }
        return mine
    }

    func chooseItem(for window: WorkspaceWindowModel) {
        guard let selected = Self.runPanel(prompt: "Open", message: "Choose a file or folder to open in this window.",
                                           files: true).first else { return }
        window.openItem(selected)
    }

    /// Workspace › Open Workspace Folder…
    func chooseFolder(from window: WorkspaceWindowModel?, openWindow: OpenWindowAction) {
        guard let url = Self.runPanel(prompt: "Open", message: "Choose a folder to open as a window's main folder.").first else { return }
        open(url, from: window, openWindow: openWindow)
    }

    /// Workspace › Add Reference Folder…: folders to read and edit beside the main folder.
    func chooseReferences(for window: WorkspaceWindowModel) {
        let urls = Self.runPanel(prompt: "Add", message: "Choose folders to add as references. Git and tasks stay with the main folder.",
                                 multiple: true)
        for url in urls where window.addReference(url) == .alreadyMain { NSSound.beep() }
    }

    private static func runPanel(prompt: String, message: String, files: Bool = false, multiple: Bool = false) -> [URL] {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = files
        panel.treatsFilePackagesAsDirectories = files
        panel.allowsMultipleSelection = multiple
        panel.prompt = prompt
        panel.message = message
        return panel.runModal() == .OK ? panel.urls : []
    }
}
