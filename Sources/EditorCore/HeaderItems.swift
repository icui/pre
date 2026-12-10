import Foundation

/// A button or status control in the window's title bar that can be shown or hidden by
/// right-clicking the title bar (as in VS Code) or under Settings › General › Title Bar.
public enum TitlebarItem: String, CaseIterable, Hashable, Sendable, HeaderItemTitled {
    case sidebarToggle
    case branch
    case pullRequest
    case activity
    case problems
    case runTask
    case newChat
    case newTerminal
    case layoutMenu
    case splitRight
    case splitBelow

    public var title: String {
        switch self {
        case .sidebarToggle: "Sidebar Toggle"
        case .branch: "Branch & Worktree"
        case .pullRequest: "Pull Request & Checks"
        case .activity: "Live Activity"
        case .problems: "Problems"
        case .runTask: "Run Task"
        case .newChat: "New Chat"
        case .newTerminal: "New Terminal"
        case .layoutMenu: "Layout Menu"
        case .splitRight: "Split Right"
        case .splitBelow: "Split Below"
        }
    }

    /// Items hidden by default so the title bar stays focused on window identity,
    /// unified input, and on-demand status.
    public static let defaultHidden: [TitlebarItem] = [
        .runTask, .newChat, .newTerminal, .layoutMenu, .splitRight, .splitBelow
    ]
}

/// A control in a pane or popup header that can be hidden by right-clicking the header, or under
/// Settings › General › Pane Headers. Close is always shown.
public enum PaneHeaderItem: String, CaseIterable, Hashable, Sendable, HeaderItemTitled {
    case backForward
    case fileModes
    case reviewComments
    case explorerView
    case newFile
    case newFolder
    case chatBackgroundTasks
    case chatUsage
    case chatOutline
    case terminalRerun
    case taskRun
    case taskProblems
    case taskEdit
    case settingsControls
    case findControls
    case tasksEditorControls
    case minimize
    case expand

    public var title: String {
        switch self {
        case .backForward: "Back and Forward"
        case .fileModes: "File View Modes"
        case .reviewComments: "PR Review Comments"
        case .explorerView: "Explorer View"
        case .newFile: "New File"
        case .newFolder: "New Folder"
        case .chatBackgroundTasks: "Background Tasks"
        case .chatUsage: "Usage"
        case .chatOutline: "Outline"
        case .terminalRerun: "Rerun"
        case .taskRun: "Run and Stop"
        case .taskProblems: "Problems"
        case .taskEdit: "Edit Task"
        case .settingsControls: "Settings Controls"
        case .findControls: "Find Controls"
        case .tasksEditorControls: "Tasks Editor Controls"
        case .minimize: "Minimize to Sidebar"
        case .expand: "Expand to Pane"
        }
    }

    /// The items a header for `kind` can show, in header order.
    public static func items(for kind: SmartEntry.Kind?, isPopup: Bool) -> [PaneHeaderItem] {
        var items: [PaneHeaderItem] = [.backForward]
        switch kind {
        case .file: items += [.reviewComments, .fileModes]
        case .settings: items.append(.settingsControls)
        case .tasksEditor: items.append(.tasksEditorControls)
        case .find: items.append(.findControls)
        case .chat: items += [.chatBackgroundTasks, .chatUsage, .chatOutline]
        case .terminal: items.append(.terminalRerun)
        case .build: items += [.taskRun, .taskProblems, .taskEdit]
        case let kind? where kind.showsExplorer: items += [.explorerView, .newFile, .newFolder]
        default: break
        }
        items.append(isPopup ? .expand : .minimize)
        return items
    }
}

/// A header item with a display title for menus and Settings.
public protocol HeaderItemTitled {
    var title: String { get }
}

/// Helpers for settings that store hidden items, so items added later show by default.
public enum HiddenHeaderItems {
    /// Known hidden items from the setting.
    public static func resolved<Item: RawRepresentable & CaseIterable & Hashable>(_ names: [String]) -> Set<Item>
        where Item.RawValue == String {
        Set(names.compactMap(Item.init(rawValue:)))
    }

    /// The setting value after showing or hiding `item`, in the canonical order.
    public static func toggled<Item: RawRepresentable & CaseIterable & Hashable>(_ item: Item, in hidden: Set<Item>) -> [String]
        where Item.RawValue == String {
        var hidden = hidden
        if !hidden.insert(item).inserted { hidden.remove(item) }
        return Item.allCases.filter(hidden.contains).map(\.rawValue)
    }
}
