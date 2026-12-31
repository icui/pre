import Foundation

/// The folders one window holds: at most one main folder, which owns Git, `.pre/` and tasks,
/// and any number of reference folders, which are browsed and edited only (DESIGN.md §3).
public struct WindowFolders: Equatable, Sendable {
    public private(set) var main: URL?
    /// The project’s name, when `main` is a workspace checkout in a folder named by its ID.
    public var mainName: String?
    public private(set) var references: [URL] = []
    /// Home was opened from the menu while a folder is open, so it shows as a recent entry.
    public var isHomeShown = false
    public var isGuideShown = false
    /// Settings was opened in this window (`⌘,`), so it shows as a dynamic smart entry.
    public var isSettingsShown = false
    /// Find in Files was opened in this window (`⇧⌘F`), so it shows as a dynamic smart entry.
    public var isFindShown = false
    /// Problems was opened in this window (`⇧⌘M`), so it shows as a dynamic smart entry.
    public var isProblemsShown = false
    /// History was opened in this window (`⌘Y`), so it shows as a dynamic smart entry.
    public var isHistoryShown = false
    /// Configure Build / Tasks Editor was explicitly opened in this window while workspace tasks exist.
    public var isTasksEditorShown = false
    /// Worktrees was explicitly opened or pinned in a single-checkout Git repo.
    public var isWorktreesShown = false
    /// GitHub was explicitly opened or pinned in this window.
    public var isGitHubShown = false

    public init(main: URL? = nil, references: [URL] = []) {
        self.main = main.map(FileNode.canonical)
        for url in references { _ = addReference(url) }
    }

    public enum AddResult: Equatable, Sendable {
        case added, alreadyMain, alreadyReferenced, noMainFolder
    }

    /// Sets the main folder once; a window never swaps it (Make Main Folder is deferred).
    @discardableResult
    public mutating func setMain(_ url: URL) -> Bool {
        guard main == nil else { return false }
        let url = FileNode.canonical(url)
        main = url
        references.removeAll { $0 == url }
        return true
    }

    public mutating func addReference(_ url: URL) -> AddResult {
        let url = FileNode.canonical(url)
        guard let main else { return .noMainFolder }
        if url == main { return .alreadyMain }
        if references.contains(url) { return .alreadyReferenced }
        references.append(url)
        return .added
    }

    /// Adds a reference at `index` in the list (an undone removal).
    public mutating func insertReference(_ url: URL, at index: Int) {
        guard addReference(url) == .added else { return }
        let url = references.removeLast()
        references.insert(url, at: min(max(index, 0), references.count))
    }

    public mutating func removeReference(_ url: URL) {
        let url = FileNode.canonical(url)
        references.removeAll { $0 == url }
    }

    /// Replaces the references, as when loading them from `.pre/`.
    public mutating func setReferences(_ urls: [URL]) {
        references = []
        for url in urls { _ = addReference(url) }
    }

    /// The window's real sidebar entries: Home or the folders first, then the other persistent
    /// entries. Changes joins with Git (PLAN step 7); chats, terminals and builds with their steps.
    public var entries: [SmartEntry] {
        guard let main else {
            var entries = [SmartEntry.home(pinned: true)]
            if isSettingsShown { entries.append(.settings(pinned: false)) }
            if isGuideShown { entries.append(.userGuide) }
            return entries
        }
        var entries = [SmartEntry.mainFolder(main, name: mainName)] + references.map(SmartEntry.referenceFolder)
        if isHomeShown { entries.append(.home(pinned: false)) }
        if isFindShown { entries.append(.find(pinned: false)) }
        if isHistoryShown { entries.append(.history(pinned: false)) }
        if isSettingsShown { entries.append(.settings(pinned: false)) }
        if isGuideShown { entries.append(.userGuide) }
        return entries
    }

    /// The folder an entry opens, for the main folder and references.
    public func folder(for id: SmartEntry.ID) -> URL? {
        ([main].compactMap { $0 } + references).first { SmartEntry.folderID($0) == id }
    }
}

/// Reference folders are saved in the main folder's `.pre/references.json`, so the window
/// returns with them. Paths are absolute: references are often outside the main folder.
public enum ReferenceStore {
    public static func fileURL(main: URL) -> URL {
        PreFolder.url(main: main).appending(path: "references.json", directoryHint: .notDirectory)
    }

    private struct File: Codable {
        var version = 1
        var references: [String]
    }

    /// Folders that no longer exist are skipped.
    public static func load(main: URL, fileManager: FileManager = .default) -> [URL] {
        guard let data = try? Data(contentsOf: fileURL(main: main)),
              let file = try? JSONDecoder().decode(File.self, from: data) else { return [] }
        return file.references.compactMap { path in
            var isDirectory: ObjCBool = false
            guard fileManager.fileExists(atPath: path, isDirectory: &isDirectory), isDirectory.boolValue else { return nil }
            return URL(filePath: path, directoryHint: .notDirectory)
        }
    }

    /// Writes nothing, and creates no `.pre/`, while a folder has never had references.
    public static func save(_ references: [URL], main: URL, keepOutOfGit: Bool = true) throws {
        let url = fileURL(main: main)
        if references.isEmpty, !FileManager.default.fileExists(atPath: url.path) { return }
        try PreFolder.prepare(main: main, keepOutOfGit: keepOutOfGit)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try encoder.encode(File(references: references.map { $0.path })).write(to: url, options: .atomic)
    }
}
