import AppKit
import Combine
import EditorCore
import Foundation

/// App-wide global settings store backed by `~/Library/Application Support/Pre/settings.json`
/// (or `-PreSettingsPath <path>` for isolated test runs), reloaded live through `FolderWatcher`.
@MainActor
final class SettingsManager: ObservableObject {
    static let shared = SettingsManager()
    static let settingsPathOverrideKey = "PreSettingsPath"

    let registry: SettingsRegistry = .builtIn
    let globalURL: URL

    @Published private(set) var globalLayer: SettingsLayer
    @Published var writeError: String?

    let globalChanged = PassthroughSubject<Void, Never>()

    private var watcher: FolderWatcher?

    private init() {
        let overridePath = UserDefaults.standard.string(forKey: Self.settingsPathOverrideKey)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let isCustomPath = overridePath != nil && !(overridePath?.isEmpty ?? true)

        if let overridePath, !overridePath.isEmpty {
            let expanded = (overridePath as NSString).expandingTildeInPath
            self.globalURL = URL(fileURLWithPath: expanded).standardizedFileURL
        } else {
            self.globalURL = SettingsFile.globalURL()
        }

        if !isCustomPath {
            Self.migrateLegacyUserDefaultsIfNeeded(to: self.globalURL, registry: .builtIn)
        }

        self.globalLayer = SettingsFile.load(url: self.globalURL, kind: .global, registry: .builtIn)

        let parentDir = self.globalURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: parentDir, withIntermediateDirectories: true)
        self.watcher = FolderWatcher(folders: [parentDir]) { [weak self] events in
            guard let self else { return }
            if Self.affects(self.globalURL, events) {
                self.reloadGlobal()
            }
        }
    }

    var globalProblems: [String] {
        globalLayer.diagnostics.map(\.formatted)
    }

    func resolved(workspace: SettingsLayer? = nil) -> ResolvedSettings {
        ResolvedSettings(registry: registry, global: globalLayer, workspace: workspace)
    }

    func globalResolved() -> ResolvedSettings {
        resolved(workspace: nil)
    }

    func reloadGlobal() {
        let loaded = SettingsFile.load(url: globalURL, kind: .global, registry: registry)
        let changed = loaded != globalLayer
        globalLayer = loaded
        if !loaded.isMalformed {
            writeError = nil
        }
        if changed {
            globalChanged.send()
        }
    }

    func setGlobal(_ value: SettingValue?, forKey key: String) {
        do {
            try SettingsFile.update(
                key: key,
                value: value,
                in: globalURL,
                kind: .global,
                registry: registry
            )
            writeError = nil
            reloadGlobal()
        } catch {
            writeError = error.localizedDescription
        }
    }

    func resetGlobal(key: String) {
        setGlobal(nil, forKey: key)
    }

    /// Updates a single key in the given window's `.pre/settings.json` non-destructively,
    /// preserving unknown keys and `[lang]` blocks, and reloads the window's resolved settings.
    func setWorkspace(_ value: SettingValue?, forKey key: String, in window: WorkspaceWindowModel) {
        guard let mainFolder = window.mainFolder else { return }
        let url = SettingsFile.workspaceURL(mainFolder: mainFolder)
        do {
            try SettingsFile.update(
                key: key,
                value: value,
                in: url,
                kind: .workspace,
                registry: registry,
                createPreFolder: mainFolder,
                keepOutOfGit: window.keepsDotPreOutOfGit
            )
            window.settingsViewState.workspaceWriteError = nil
            window.reloadSettings()
        } catch {
            window.settingsViewState.workspaceWriteError = error.localizedDescription
        }
    }

    func resetWorkspace(key: String, in window: WorkspaceWindowModel) {
        setWorkspace(nil, forKey: key, in: window)
    }

    /// Opens the global `settings.json` in the active Pre window (or via Finder/default editor if none).
    func openGlobalSettings(in window: WorkspaceWindowModel?) {
        do {
            try SettingsFile.ensureExists(at: globalURL)
        } catch {
            writeError = error.localizedDescription
            return
        }
        if let window {
            window.dismissSettingsPopupIfOpen()
            window.openFile(globalURL, relativeTo: nil)
            window.window?.makeKeyAndOrderFront(nil)
        } else {
            NSWorkspace.shared.open(globalURL)
        }
    }

    /// Opens the active workspace's `.pre/settings.json` in its Pre window.
    func openWorkspaceSettings(in window: WorkspaceWindowModel) {
        guard let mainFolder = window.mainFolder else { return }
        let url = SettingsFile.workspaceURL(mainFolder: mainFolder)
        do {
            try SettingsFile.ensureExists(
                at: url,
                createPreFolder: mainFolder,
                keepOutOfGit: window.keepsDotPreOutOfGit
            )
        } catch {
            window.settingsViewState.workspaceWriteError = error.localizedDescription
            return
        }
        window.dismissSettingsPopupIfOpen()
        window.openFile(url, relativeTo: mainFolder)
        window.window?.makeKeyAndOrderFront(nil)
    }

    func revealGlobalSettingsInFinder() {
        try? SettingsFile.ensureExists(at: globalURL)
        NSWorkspace.shared.activateFileViewerSelecting([globalURL])
    }

    func revealWorkspaceSettingsInFinder(in window: WorkspaceWindowModel) {
        guard let mainFolder = window.mainFolder else { return }
        let url = SettingsFile.workspaceURL(mainFolder: mainFolder)
        try? SettingsFile.ensureExists(
            at: url,
            createPreFolder: mainFolder,
            keepOutOfGit: window.keepsDotPreOutOfGit
        )
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    static func affects(_ fileURL: URL, _ events: [DiskEvent]) -> Bool {
        let canonicalFile = FileNode.canonical(fileURL)
        let canonicalParent = FileNode.canonical(fileURL.deletingLastPathComponent())
        return events.contains { event in
            let eventURL = FileNode.canonical(event.url)
            return eventURL == canonicalFile
                || DiskChanges.url(canonicalFile, isAtOrUnder: eventURL)
                || (eventURL == canonicalParent && event.mustRescan)
        }
    }

    /// One-time migration from pre–step-9 `UserDefaults` keys when `settings.json` doesn't exist yet.
    private static func migrateLegacyUserDefaultsIfNeeded(to url: URL, registry: SettingsRegistry) {
        guard !FileManager.default.fileExists(atPath: url.path) else { return }
        let defaults = UserDefaults.standard
        var migrated: [String: SettingValue] = [:]

        if let theme = defaults.string(forKey: "PreSyntaxTheme"), !theme.isEmpty {
            migrated[SettingKey.editorTheme.rawValue] = .string(theme)
        }
        if let pathOverride = defaults.string(forKey: "PrePathOverride"), !pathOverride.isEmpty {
            migrated[SettingKey.environmentPathOverride.rawValue] = .string(pathOverride)
        }
        if defaults.object(forKey: PreFolder.keepOutOfGitKey) != nil,
           defaults.bool(forKey: PreFolder.keepOutOfGitKey) == false {
            migrated[SettingKey.workspaceKeepPreOutOfGit.rawValue] = .bool(false)
        }

        guard !migrated.isEmpty else { return }
        for (key, value) in migrated {
            try? SettingsFile.update(key: key, value: value, in: url, kind: .global, registry: registry)
        }
    }
}
