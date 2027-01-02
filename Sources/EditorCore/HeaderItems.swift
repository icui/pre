import Foundation

/// A control or tile that a Customize sheet can show, hide and move.
public protocol HeaderItem: RawRepresentable<String>, CaseIterable, Hashable, Sendable {
    var title: String { get }
    /// When a turned-on item appears, if not always.
    var condition: String? { get }
    static var defaultOrder: [Self] { get }
    static var defaultHidden: [Self] { get }
    static var orderKey: SettingKey<[String]> { get }
    static var hiddenKey: SettingKey<[String]> { get }
}

/// Which side of the unified input box a title bar item sits on.
public enum TitlebarSide: Sendable {
    case leading
    case trailing
}

/// A button or status control in the window's title bar. Customize Toolbar (right-click the title
/// bar, or the iPad's ⋯ menu) shows, hides and moves it.
public enum TitlebarItem: String, HeaderItem {
    case sidebarToggle
    case branch
    case updateFromBase
    case changes
    case host
    case pullRequest
    case inputBox
    case activity
    case problems
    case runTask
    case newChat
    case newTerminal
    case layoutMenu
    case splitRight
    case splitBelow
    case newPopup

    public var title: String {
        switch self {
        case .sidebarToggle: "Sidebar Toggle"
        case .branch: "Branch & Worktree"
        case .updateFromBase: "Update from Base"
        case .changes: "Changes"
        case .host: "Execution Host"
        case .pullRequest: "Pull Request & Checks"
        case .inputBox: "Input Box"
        case .activity: "Live Activity"
        case .problems: "Problems"
        case .runTask: "Run Task"
        case .newChat: "New Chat"
        case .newTerminal: "New Terminal"
        case .layoutMenu: "Layout Menu"
        case .splitRight: "Split Right"
        case .splitBelow: "Split Below"
        case .newPopup: "New Popup"
        }
    }

    /// When a turned-on item appears, if not always.
    public var condition: String? {
        switch self {
        case .branch, .changes: "In Git projects"
        case .updateFromBase: "When behind the base branch"
        case .pullRequest: "With an open pull request"
        case .activity: "While chats or tasks run"
        case .problems: "When there are problems"
        default: nil
        }
    }

    public static let orderKey = SettingKey<[String]>.titlebarOrder
    public static let hiddenKey = SettingKey<[String]>.titlebarHiddenItems

    /// Items hidden by default so the title bar stays focused on window identity,
    /// unified input, and on-demand status.
    public static let defaultHidden: [TitlebarItem] = [
        .updateFromBase, .runTask, .newChat, .newTerminal, .layoutMenu, .splitRight, .splitBelow, .newPopup
    ]

    /// The iPad has the host beside the ⋯ menu.
    #if os(iOS)
    public static let defaultOrder: [TitlebarItem] = allCases.filter { $0 != .host } + [.host]
    #else
    public static let defaultOrder: [TitlebarItem] = allCases
    #endif

    /// Items unavailable on this platform. The Mac's sidebar toggle stays at the leading edge.
    /// The iPad's system sidebar button always shows, and it has no GitHub features.
    #if os(iOS)
    private static let unavailable: Set<TitlebarItem> = [.sidebarToggle, .pullRequest]
    #else
    private static let unavailable: Set<TitlebarItem> = []
    #endif

    /// Controls that Customize Toolbar can hide.
    public static let hideable: [TitlebarItem] = allCases.filter { $0 != .inputBox }

    /// Movable items on this platform together with `inputBox`, which separates leading from trailing.
    public static let customizable: Set<TitlebarItem> = Set(allCases)
        .subtracting(unavailable)
        .subtracting([.sidebarToggle])
}

/// A control in a pane or popup header. Customize Header, in the header's context menu, shows,
/// hides and moves it. Close is always shown.
public enum PaneHeaderItem: String, HeaderItem {
    case backForward
    case fileModes
    case reviewComments
    case diffOutline
    case explorerView
    case newFile
    case newFolder
    case chatLocation
    case chatBackgroundTasks
    case chatUsage
    case chatOutline
    case changedFiles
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
        case .diffOutline: "Outline"
        case .explorerView: "Explorer View"
        case .newFile: "New File"
        case .newFolder: "New Folder"
        case .chatLocation: "Chat Location"
        case .chatBackgroundTasks: "Background Tasks"
        case .chatUsage: "Usage"
        case .chatOutline: "Outline"
        case .changedFiles: "Changed Files"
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

    public static let orderKey = SettingKey<[String]>.paneHeaderOrder
    public static let hiddenKey = SettingKey<[String]>.paneHeaderHiddenItems
    public static let defaultOrder: [PaneHeaderItem] = allCases

    /// Items hidden by default so pane headers stay uncluttered when splits hold permanent panes.
    /// The iPad's Back and Forward swipe needs a trackpad, so it keeps the buttons for touch.
    #if os(iOS)
    public static let defaultHidden: [PaneHeaderItem] = []
    #else
    public static let defaultHidden: [PaneHeaderItem] = [.backForward]
    #endif

    /// Controls for features the iPad doesn't have.
    #if os(iOS)
    private static let unavailable: Set<PaneHeaderItem> = [
        .reviewComments, .diffOutline, .chatBackgroundTasks, .chatOutline, .changedFiles,
        .terminalRerun, .settingsControls, .findControls, .tasksEditorControls
    ]
    #else
    private static let unavailable: Set<PaneHeaderItem> = []
    #endif

    /// The controls a header for `kind` can show between its title and the card controls, in the
    /// default order. Back and Forward stay before the title, and Minimize or Expand beside Close.
    public static func controls(for kind: SmartEntry.Kind?) -> [PaneHeaderItem] {
        let items: [PaneHeaderItem] = switch kind {
        case .file: [.reviewComments, .diffOutline, .fileModes]
        case .diff: [.diffOutline, .fileModes]
        case .commit: [.diffOutline]
        case .settings: [.settingsControls]
        case .tasksEditor: [.tasksEditorControls]
        case .find: [.findControls]
        case .chat: [.chatLocation, .chatBackgroundTasks, .chatUsage, .chatOutline]
        case .terminal: [.changedFiles, .terminalRerun]
        case .build: [.changedFiles, .taskRun, .taskProblems, .taskEdit]
        case let kind? where kind.showsExplorer: [.explorerView, .newFile, .newFolder]
        default: []
        }
        return items.filter { !unavailable.contains($0) }
    }
}

public extension HeaderItem {
    var condition: String? { nil }
}

/// The saved order and visibility of header items. Items missing from the saved order take their
/// default place, and items missing from the hidden list show, so items added later appear.
public enum HeaderItems {
    public static func order<Item: HeaderItem>(_ names: [String]) -> [Item] {
        var seen: Set<Item> = []
        var order = names.compactMap(Item.init(rawValue:)).filter { seen.insert($0).inserted }
        for (index, item) in Item.defaultOrder.enumerated() where !seen.contains(item) {
            let previous = index > 0 ? order.firstIndex(of: Item.defaultOrder[index - 1]) : nil
            order.insert(item, at: previous.map { $0 + 1 } ?? 0)
        }
        return order
    }

    /// `order` with `items` rearranged among the places they already take, leaving the others alone.
    public static func arranging<Item: HeaderItem>(_ items: [Item], in order: [Item]) -> [Item] {
        let moved = Set(items)
        var next = items.makeIterator()
        return order.map { moved.contains($0) ? next.next() ?? $0 : $0 }
    }
}

public extension ResolvedSettings {
    func shows<Item: HeaderItem>(_ item: Item) -> Bool {
        !stringArray(for: Item.hiddenKey).contains(item.rawValue)
    }

    /// Every item, shown or not, in the chosen order.
    func headerOrder<Item: HeaderItem>(_: Item.Type = Item.self) -> [Item] {
        HeaderItems.order(stringArray(for: Item.orderKey))
    }

    /// The movable title bar items on one side of the input box, in the chosen order.
    func titlebarItems(on side: TitlebarSide) -> [TitlebarItem] {
        let order = headerOrder(TitlebarItem.self).filter(TitlebarItem.customizable.contains)
        guard let split = order.firstIndex(of: .inputBox) else { return side == .leading ? order : [] }
        return side == .leading ? Array(order[..<split]) : Array(order[(split + 1)...])
    }

    /// The shown controls between a header's title and its card controls, in the chosen order.
    func paneHeaderControls(for kind: SmartEntry.Kind?) -> [PaneHeaderItem] {
        let controls = PaneHeaderItem.controls(for: kind)
        return headerOrder(PaneHeaderItem.self).filter { controls.contains($0) && shows($0) }
    }
}
