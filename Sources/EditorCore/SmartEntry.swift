import Foundation

/// Anything that can open in the main area. The sidebar lists only smart entries.
public struct SmartEntry: Identifiable, Hashable, Sendable {
    public enum Kind: String, Sendable, CaseIterable {
        case home, mainFolder, referenceFolder, changes
        case chat, terminal, build, problems, settings, find
        case file, folder, diff, commit, recentlyClosed
    }

    /// The state shown at the trailing edge of the row.
    public enum Badge: Hashable, Sendable {
        case count(Int)
        case git(String)
        case modified
        case unsaved
        case running
        case needsYou
        case exited(code: Int32)
        case stopped
    }

    public let id: String
    public var kind: Kind
    public var title: String
    /// Secondary text, such as a folder path or "2 min ago".
    public var detail: String?
    public var badge: Badge?
    /// Persistent entries keep a stable order at the top of the sidebar.
    public var isPersistent: Bool
    /// The file or folder behind the entry, if any.
    public var url: URL?

    public init(
        id: String,
        kind: Kind,
        title: String,
        detail: String? = nil,
        badge: Badge? = nil,
        isPersistent: Bool = false,
        url: URL? = nil
    ) {
        self.id = id
        self.kind = kind
        self.title = title
        self.detail = detail
        self.badge = badge
        self.isPersistent = isPersistent
        self.url = url
    }
}

public extension SmartEntry {
    static let homeID = "home"
    static let settingsID = "settings"
    static let findID = "find"
    static let problemsID = "problems"
    static let terminalLauncherID = "terminal"

    /// Persistent while no terminal runs; opening it starts one in the main folder.
    static let terminalLauncher = SmartEntry(id: terminalLauncherID, kind: .terminal, title: "Terminal", isPersistent: true)

    /// Pinned while the window has no folder; afterwards an ordinary entry, shown once opened.
    static func home(pinned: Bool) -> SmartEntry {
        SmartEntry(id: homeID, kind: .home, title: "Home", isPersistent: pinned)
    }

    /// Dynamic by default, opened as a popup via `⌘,` and expandable into a split view or pinnable.
    static func settings(pinned: Bool = false) -> SmartEntry {
        SmartEntry(id: settingsID, kind: .settings, title: "Settings", isPersistent: pinned)
    }

    /// Dynamic by default, opened as a popup via `⇧⌘F` and expandable into a split view or pinnable.
    static func find(pinned: Bool = false, badge: Badge? = nil) -> SmartEntry {
        SmartEntry(id: findID, kind: .find, title: "Find", badge: badge, isPersistent: pinned)
    }

    /// Dynamic by default, opened as a popup via `⇧⌘M` (or from a build run) and expandable into a split view or pinnable.
    static func problems(pinned: Bool = false, count: Int = 0) -> SmartEntry {
        SmartEntry(id: problemsID, kind: .problems, title: "Problems",
                   badge: count > 0 ? .count(count) : nil, isPersistent: pinned)
    }

    static func mainFolder(_ url: URL) -> SmartEntry {
        SmartEntry(id: folderID(url), kind: .mainFolder, title: url.lastPathComponent,
                   isPersistent: true, url: FileNode.canonical(url))
    }

    static func referenceFolder(_ url: URL) -> SmartEntry {
        SmartEntry(id: folderID(url), kind: .referenceFolder, title: url.lastPathComponent,
                   isPersistent: true, url: FileNode.canonical(url))
    }

    /// Keyed by path, so a folder keeps its entry when it changes role.
    static func folderID(_ url: URL) -> ID { "folder:" + FileNode.canonical(url).path }

    /// A file opened from a folder's explorer. Not persistent; `folder` makes the detail a relative path.
    static func file(_ url: URL, relativeTo folder: URL?) -> SmartEntry {
        let file = FileNode.canonical(url)
        var detail: String?
        if let folder {
            let prefix = FileNode.canonical(folder).path + "/"
            if file.path.hasPrefix(prefix) {
                let parent = file.deletingLastPathComponent().path
                detail = parent.count + 1 > prefix.count ? String(parent.dropFirst(prefix.count)) : nil
            }
        }
        return SmartEntry(id: "file:" + file.path, kind: .file, title: file.lastPathComponent,
                          detail: detail, url: file)
    }

    static func changes(count: Int) -> SmartEntry {
        SmartEntry(id: "persistent.changes", kind: .changes, title: "Changes",
                   badge: count > 0 ? .count(count) : nil, isPersistent: true)
    }
}
