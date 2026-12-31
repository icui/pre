import Foundation

/// Anything that can open in the main area. The sidebar lists only smart entries.
public struct SmartEntry: Identifiable, Hashable, Sendable {
    public enum Kind: String, Codable, Sendable, CaseIterable {
        case home, mainFolder, referenceFolder, changes, worktrees, github
        case chat, plan, terminal, build, tasksEditor, problems, settings, help, find, history
        case file, folder, diff, commit, recentlyClosed, popupLauncher

        /// Main, reference and opened folders all show a file explorer.
        public var showsExplorer: Bool { self == .mainFolder || self == .referenceFolder || self == .folder }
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
        /// A chat's run reported edits that haven't been reviewed yet.
        case review
        /// A chat's last turn failed.
        case failed
        /// A chat that isn't replying has background commands running.
        case backgroundWork
    }

    public static let popupLauncher = SmartEntry(id: "popup.launcher", kind: .popupLauncher, title: "New Popup")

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
    /// A chat whose last reply hasn't been seen: the row shows a dot beside its title.
    public var isUnread = false
    /// The provider behind a `.chat` entry, if it belongs to a session (nil for the launcher).
    public var chatProvider: ChatProvider? = nil

    public init(
        id: String,
        kind: Kind,
        title: String,
        detail: String? = nil,
        badge: Badge? = nil,
        isPersistent: Bool = false,
        url: URL? = nil,
        chatProvider: ChatProvider? = nil
    ) {
        self.id = id
        self.kind = kind
        self.title = title
        self.detail = detail
        self.badge = badge
        self.isPersistent = isPersistent
        self.url = url
        self.chatProvider = chatProvider
    }

    /// Filename used to resolve a `.file` entry's icon in an `IconPack`, or `nil` for non-files
    /// and untitled buffers.
    public var fileIconName: String? {
        guard kind == .file, !Self.isUntitledID(id) else { return nil }
        return url?.lastPathComponent ?? title
    }
}

public extension SmartEntry {
    static let homeID = "home"
    static let userGuide = SmartEntry(id: "user-guide", kind: .help, title: "Pre Help")
    static let settingsID = "settings"
    static let findID = "find"
    static let problemsID = "problems"
    static let historyID = "history"
    static let planID = "plan"
    static let planStepIDPrefix = "plan-step:"
    static let terminalLauncherID = "terminal"
    static let chatLauncherID = "chat"
    static let configureBuildID = "configure-build"
    static let configuredTaskIDPrefix = "task:"
    static let untitledPrefix = "untitled:"
    static let worktreesID = "persistent.worktrees"
    static let githubID = "github"

    static func isUntitledID(_ id: ID) -> Bool { id.hasPrefix(untitledPrefix) }

    /// A blank unsaved file buffer created by New File (before it has a path on disk).
    static func untitled(number: Int) -> SmartEntry {
        let title = number == 1 ? "Untitled" : "Untitled-\(number)"
        return SmartEntry(id: "\(untitledPrefix)\(number)", kind: .file, title: title)
    }

    /// Persistent while no terminal runs; opening it starts one in the main folder.
    static let terminalLauncher = SmartEntry(id: terminalLauncherID, kind: .terminal, title: "Terminal", isPersistent: true)

    /// Persistent while no chat is active; opening it starts a new chat.
    static let chatLauncher = SmartEntry(id: chatLauncherID, kind: .chat, title: "Chat", isPersistent: true)

    /// Stable ID for a configured workspace task in `.pre/tasks.json`.
    static func configuredTaskID(label: String) -> ID { configuredTaskIDPrefix + label }

    static func isConfiguredTaskID(_ id: ID) -> Bool { id.hasPrefix(configuredTaskIDPrefix) }

    static func configuredTaskLabel(from id: ID) -> String? {
        guard isConfiguredTaskID(id) else { return nil }
        return String(id.dropFirst(configuredTaskIDPrefix.count))
    }

    /// Persistent entry for a configured workspace task when idle (before its first run).
    static func configuredTask(_ task: TaskDefinition, pinned: Bool = true) -> SmartEntry {
        SmartEntry(
            id: configuredTaskID(label: task.label),
            kind: .build,
            title: task.label,
            detail: nil,
            badge: nil,
            isPersistent: pinned
        )
    }

    /// Persistent while the workspace has no configured tasks in `.pre/tasks.json`; otherwise
    /// dynamic while open from `Tasks › Configure Tasks…` or a task view's Edit button.
    static func configureBuild(pinned: Bool = true, hasError: Bool = false) -> SmartEntry {
        SmartEntry(
            id: configureBuildID,
            kind: .tasksEditor,
            title: "Configure Task",
            detail: hasError ? "Invalid tasks.json" : nil,
            badge: hasError ? .exited(code: 1) : nil,
            isPersistent: pinned
        )
    }

    /// Pinned while the window has no folder; afterwards an ordinary entry, shown once opened.
    static func home(pinned: Bool) -> SmartEntry {
        SmartEntry(id: homeID, kind: .home, title: "Home", isPersistent: pinned)
    }

    /// Dynamic by default, opened as a popup via `⌘,` and expandable into a pane or pinnable.
    static func settings(pinned: Bool = false) -> SmartEntry {
        SmartEntry(id: settingsID, kind: .settings, title: "Settings", isPersistent: pinned)
    }

    /// Dynamic by default, opened as a popup via `⇧⌘F` and expandable into a pane or pinnable.
    static func find(pinned: Bool = false, badge: Badge? = nil) -> SmartEntry {
        SmartEntry(id: findID, kind: .find, title: "Find", badge: badge, isPersistent: pinned)
    }

    /// Persistent project plan entry (`.pre/plan/` by default). Shows the next step when a plan
    /// exists, or stays clean before a plan is created.
    static func plan(for plan: PlanDocument?) -> SmartEntry {
        let detail: String?
        if let plan {
            if let next = plan.nextStep {
                detail = "Next: " + next.title
            } else if !plan.activeSteps.isEmpty {
                detail = "All steps done"
            } else {
                detail = "No steps yet"
            }
        } else {
            detail = nil
        }
        return SmartEntry(id: planID, kind: .plan, title: "Plan", detail: detail, isPersistent: true)
    }

    static func planStepID(_ stepID: String) -> ID { planStepIDPrefix + stepID }

    static func parsePlanStepID(_ id: ID) -> String? {
        guard id.hasPrefix(planStepIDPrefix) else { return nil }
        let stepID = String(id.dropFirst(planStepIDPrefix.count))
        return stepID.isEmpty ? nil : stepID
    }

    static func isPlanEntry(_ id: ID) -> Bool {
        id == planID || parsePlanStepID(id) != nil
    }

    /// Dynamic entry for a single project plan step, opened as a popup from a narrow Plan pane
    /// or explicitly popped out from a wide Plan pane, and expandable into its own docked pane.
    static func planStep(_ step: PlanStep) -> SmartEntry {
        SmartEntry(
            id: planStepID(step.id),
            kind: .plan,
            title: step.title,
            detail: "Step \(step.id)",
            isPersistent: false
        )
    }

    /// Dynamic by default, opened as a popup via Go › History (`⌘Y`) and expandable into a pane or pinnable.
    static func history(pinned: Bool = false) -> SmartEntry {
        SmartEntry(id: historyID, kind: .history, title: "History", isPersistent: pinned)
    }

    /// Dynamic by default, opened on demand for GitHub PRs, issues, and review comments.
    static func github(pinned: Bool = false, detail: String? = nil, unresolvedCount: Int = 0) -> SmartEntry {
        SmartEntry(id: githubID, kind: .github, title: "GitHub", detail: detail,
                   badge: unresolvedCount > 0 ? .count(unresolvedCount) : nil, isPersistent: pinned)
    }

    static func problems(pinned: Bool = false, count: Int = 0) -> SmartEntry {
        SmartEntry(id: problemsID, kind: .problems, title: "Problems",
                   badge: count > 0 ? .count(count) : nil, isPersistent: pinned)
    }

    static func mainFolder(_ url: URL, name: String? = nil) -> SmartEntry {
        SmartEntry(id: folderID(url), kind: .mainFolder, title: name ?? url.lastPathComponent,
                   isPersistent: true, url: FileNode.canonical(url))
    }

    static func referenceFolder(_ url: URL) -> SmartEntry {
        SmartEntry(id: folderID(url), kind: .referenceFolder, title: url.lastPathComponent,
                   isPersistent: true, url: FileNode.canonical(url))
    }

    /// Keyed by path, so a folder keeps its entry when it changes role.
    static func folderID(_ url: URL) -> ID { "folder:" + FileNode.canonical(url).path }

    /// A folder opened from an explorer or the unified input box: a dynamic entry that shows
    /// its explorer, like a reference folder. Shares `folderID` with main and reference folders,
    /// so a folder that is one of those opens that entry instead. `folder` makes the detail a relative path.
    static func folder(_ url: URL, relativeTo folder: URL?) -> SmartEntry {
        let canonical = FileNode.canonical(url)
        var detail: String?
        if let folder {
            let prefix = FileNode.canonical(folder).path + "/"
            let parent = canonical.deletingLastPathComponent().path
            if canonical.path.hasPrefix(prefix), parent.count + 1 > prefix.count {
                detail = String(parent.dropFirst(prefix.count))
            }
        }
        return SmartEntry(id: folderID(canonical), kind: .folder, title: canonical.lastPathComponent,
                          detail: detail, url: canonical)
    }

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

    /// Where a file or folder outside `folders` lives, as its parent folder with `~` for the home
    /// folder (`~/Downloads`); nil when it is inside one of `folders`.
    static func outsideLocation(of url: URL, folders: [URL],
                                home: URL = URL.homeDirectory) -> String? {
        let file = FileNode.canonical(url)
        if folders.contains(where: { DiskChanges.url(file, isAtOrUnder: FileNode.canonical($0)) }) { return nil }
        let parent = file.deletingLastPathComponent().path
        let homePath = FileNode.canonical(home).path
        if parent == homePath { return "~" }
        if parent.hasPrefix(homePath + "/") { return "~" + parent.dropFirst(homePath.count) }
        return parent
    }

    public static func changes(count: Int) -> SmartEntry {
        SmartEntry(id: "persistent.changes", kind: .changes, title: "Changes",
                   badge: count > 0 ? .count(count) : nil, isPersistent: true)
    }

    /// Persistent automatically once the repository has linked worktrees (`count > 1`).
    /// For single-checkout repos it stays out of the sidebar by default (reachable from the
    /// title bar, Workspace menu, and unified input, and pinnable once opened).
    public static func worktrees(count: Int) -> SmartEntry {
        SmartEntry(id: worktreesID, kind: .worktrees, title: "Worktrees",
                   badge: count > 1 ? .count(count) : nil, isPersistent: count > 1)
    }
}

public extension SmartEntry {
    /// Only kinds whose title is ambiguous without it show detail inline; the rest show it on hover.
    /// `outsideLocation` is where a file or folder outside the main folder lives.
    func inlineDetail(outsideLocation: String?) -> String? {
        switch kind {
        case .terminal: detail.map { "· \($0)" }
        case .file, .referenceFolder, .folder: outsideLocation.map { "· \($0)" }
        default: nil
        }
    }
}

/// Where choosing an entry opens it, shared by every client so an entry has one placement.
public enum EntryPlacement {
    /// True when choosing `entry` by name opens it as a popup: it isn't already in a pane, and
    /// either it is a utility with Open Utilities as Popups on, or the layout has 2+ slots and
    /// every slot already holds a permanent pane (no blank or provisional slot).
    public static func opensAsPopup(_ entry: SmartEntry, in layout: MainAreaLayout, settings: ResolvedSettings) -> Bool {
        guard layout.pane(containing: entry.id) == nil else { return false }
        if entry.kind.isUtility && settings.bool(for: .utilitiesOpenAsPopups) { return true }
        return layout.slots.count > 1 && layout.availableSlot() == nil
    }

    /// The blank or provisional slot (other than `sourcePane`) that a link inside a view should
    /// fill in a multi-pane layout, or `nil` when the link should open as a popup instead.
    public static func linkPaneTarget(_ entry: SmartEntry, in layout: MainAreaLayout,
                                      sourcePane: MainAreaLayout.PaneID?,
                                      settings: ResolvedSettings) -> MainAreaLayout.PaneID? {
        guard layout.pane(containing: entry.id) == nil else { return nil }
        if entry.kind.isUtility && settings.bool(for: .utilitiesOpenAsPopups) { return nil }
        guard layout.slots.count > 1 else { return nil }
        return layout.availableSlot(excluding: sourcePane)
    }
}
