import AppKit
import Combine
import EditorCore
import Foundation

/// App-wide global tasks store backed by `~/Library/Application Support/Pre/tasks.json`
/// (or `-PreTasksPath <path>` for isolated test runs), reloaded live through `FolderWatcher`,
/// plus workspace task trust persistence (`trusted-tasks.json` in the same directory).
@MainActor
final class TasksManager: ObservableObject {
    static let shared = TasksManager()
    static let tasksPathOverrideKey = "PreTasksPath"

    let globalURL: URL
    let trustURL: URL

    @Published private(set) var globalLayer: TasksLayer
    private var trustStore: TaskTrustStore

    let globalChanged = PassthroughSubject<Void, Never>()

    private var watcher: FolderWatcher?

    private init() {
        let overridePath = UserDefaults.standard.string(forKey: Self.tasksPathOverrideKey)?
            .trimmingCharacters(in: .whitespacesAndNewlines)

        if let overridePath, !overridePath.isEmpty {
            let expanded = (overridePath as NSString).expandingTildeInPath
            self.globalURL = URL(fileURLWithPath: expanded).standardizedFileURL
            self.trustURL = self.globalURL.deletingLastPathComponent()
                .appending(path: TaskTrustStore.fileName, directoryHint: .notDirectory)
        } else {
            self.globalURL = TasksFile.globalURL()
            self.trustURL = TaskTrustStore.defaultURL()
        }

        self.globalLayer = TasksFile.load(url: self.globalURL, source: .global)
        self.trustStore = TaskTrustStore.load(from: self.trustURL)

        let parentDir = self.globalURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: parentDir, withIntermediateDirectories: true)
        self.watcher = FolderWatcher(folders: [parentDir]) { [weak self] events in
            guard let self else { return }
            if SettingsManager.affects(self.globalURL, events) {
                self.reloadGlobal()
            }
        }
    }

    func reloadGlobal() {
        let loaded = TasksFile.load(url: globalURL, source: .global)
        let changed = loaded != globalLayer
        globalLayer = loaded
        if changed {
            globalChanged.send()
        }
    }

    func isTrusted(_ task: TaskDefinition, resolved: ResolvedTaskLaunch, host: TaskHost = .thisMac, workspaceRoot: URL) -> Bool {
        let executable = host == .thisMac ? resolved.executable : nil
        return trustStore.isTrusted(task, executable: executable, host: host, workspaceRoot: workspaceRoot)
    }

    func trust(_ task: TaskDefinition, resolved: ResolvedTaskLaunch, host: TaskHost = .thisMac, workspaceRoot: URL) {
        let executable = host == .thisMac ? resolved.executable : nil
        trustStore.trust(task, executable: executable, host: host, workspaceRoot: workspaceRoot)
        try? trustStore.save(to: trustURL)
    }
}
