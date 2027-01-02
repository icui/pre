#if os(iOS)
import EditorCore
import PreHostUI
import PreWorkspaceUI
import SwiftUI
import UIKit

/// Which of the chosen title bar controls fit beside the command bar. iPadOS would otherwise drop the
/// command bar first and fold the ⋯ menu into an overflow menu of its own. Names give way first, then the
/// least urgent controls, whose actions stay in the ⋯ menu.
@MainActor
struct WorkspaceToolbarFit {
    private(set) var items: Set<TitlebarItem> = []
    /// Shown items with room for their name too.
    private(set) var named: Set<TitlebarItem> = []

    /// Widths measured on iPadOS 27.3: an icon with the bar's spacing, and the gaps around the command bar.
    private static let iconWidth: CGFloat = 54
    private static let gaps: CGFloat = 32
    /// Buttons that share a background.
    static let gitItems: Set<TitlebarItem> = [.branch, .updateFromBase, .changes]
    static let newItems: Set<TitlebarItem> = [.newChat, .newTerminal]
    static let layoutItems: Set<TitlebarItem> = [.layoutMenu, .splitRight, .splitBelow, .newPopup]

    static func group(of item: TitlebarItem) -> Set<TitlebarItem>? {
        [gitItems, newItems, layoutItems].first { $0.contains(item) }
    }

    /// Fills the middle of the bar, up to 360 points.
    private(set) var commandBarWidth: CGFloat = 0
    /// Empty space after the command bar that keeps it centered once it is at its widest.
    private(set) var centeringWidth: CGFloat = 0

    init(_ model: IPadModel) {
        let width = model.canvasFrame.width
        let minimum: CGFloat = width >= 600 ? 160 : 100
        var room = width - minimum - Self.iconWidth - Self.gaps
        var trailing = Self.iconWidth
        defer {
            let bar = min(360, minimum + max(0, room))
            // The button's own padding is around this.
            commandBarWidth = bar - 24
            let spare = max(0, minimum + room - bar)
            centeringWidth = min(spare, max(0, (width - bar) / 2 - trailing))
        }
        // With the sidebar hidden, its button and the window controls share this bar.
        let isSidebarShown = model.canvasFrame.minX >= 100
        if !isSidebarShown { room -= 130 }
        guard model.workspace != nil else { return }

        let activity = model.toolbarActivity
        let priority: [TitlebarItem] = [.host, .branch, .changes, .updateFromBase, .activity, .problems, .runTask, .newChat, .newTerminal,
                                        .layoutMenu, .splitRight, .splitBelow, .newPopup]
        let leadingItems = model.settings.titlebarItems(on: .leading)
        let trailingItems = model.settings.titlebarItems(on: .trailing)
        let leadingSet = Set(leadingItems)
        let trailingSet = Set(trailingItems)
        let leadingShown = leadingItems.filter(model.showsToolbarItem)
        let trailingShown = trailingItems.filter(model.showsToolbarItem)
        for item in priority where model.showsToolbarItem(item) {
            var needed = Self.iconWidth
            switch item {
            // The sidebar's bar has the branch while it shows.
            case .host where model.hostBranches == nil, .branch where model.git == nil || isSidebarShown,
                 .updateFromBase where model.pendingBaseUpdate == nil,
                 .changes where model.git == nil && model.gitRepositoryError == nil,
                 .activity where activity.isEmpty, .problems where model.problems.totalCount == 0:
                continue
            case .changes where model.changedFileCount > 0:
                needed += Self.textWidth("\(model.changedFileCount)", limit: 40)
            case .problems:
                needed += model.problems.errorCount > 0 && model.problems.warningCount > 0 ? 45 : 10
            case .runTask:
                needed += 40 + Self.textWidth(model.toolbarTask?.label ?? "Configure Task", limit: 110)
            default: break
            }
            let isTrailing = trailingSet.contains(item)
            let sideShown = isTrailing ? trailingShown : leadingShown
            let sideSet = isTrailing ? trailingSet : leadingSet
            // The space before another background; status has none.
            if let group = Self.group(of: item) {
                // Buttons of a group share one only while on the same side with nothing between them.
                let places = sideShown.indices.filter { group.contains(sideShown[$0]) }
                let isTogether = places.count == (places.last ?? 0) - (places.first ?? 0) + 1
                if !isTogether || items.intersection(sideSet).isDisjoint(with: group) { needed += 12 }
            } else if item != .activity, item != .problems {
                needed += 6
            }
            // Whatever comes later matters less, so it doesn't jump ahead of one that didn't fit.
            guard needed <= room else { break }
            room -= needed
            if isTrailing { trailing += needed }
            items.insert(item)
        }
        let names: [(TitlebarItem, String, CGFloat)] = [
            (.activity, TitlebarActivityControl.title(activity), 140),
            (.updateFromBase, model.pendingBaseUpdateTitle ?? "", 180), (.host, "Choose Host", 120),
            (.branch, model.switchingBranch ?? model.git.map(TitlebarBranchControl.name) ?? "", 140)
        ]
        // A chosen host's name is in its menu.
        for (item, name, limit) in names where items.contains(item) && (item != .host || model.runHost == nil) {
            let needed = Self.textWidth(name, limit: limit)
            guard needed <= room else { continue }
            room -= needed
            if trailingSet.contains(item) { trailing += needed }
            named.insert(item)
        }
    }

    private static func textWidth(_ text: String, limit: CGFloat) -> CGFloat {
        let size = UIFont.preferredFont(forTextStyle: .subheadline).pointSize
        return min(limit, ceil((text as NSString).size(withAttributes: [.font: UIFont.systemFont(ofSize: size, weight: .medium)]).width)) + 5
    }
}

extension IPadModel {
    var toolbarActivity: [WindowActivityItem] {
        WindowActivityItem.items(chats: chats.sessions, runningTasks: taskRuns.running)
    }
}

/// The command bar, and the title bar controls the person chose on either side of it.
/// By default Git is leading and status, actions, and host are trailing beside the ⋯ menu.
struct WorkspaceToolbar: ToolbarContent {
    @ObservedObject var model: IPadModel

    var body: some ToolbarContent {
        let fit = WorkspaceToolbarFit(model)
        let leadingBlocks = blocks(on: .leading, fit: fit)
        ForEach(leadingBlocks) { block in
            content(block, fit, side: .leading)
        }
        ToolbarItem(placement: .primaryAction) { WorkspaceCommandBar(palette: model.commandPalette) }
        centering(fit)
        let trailingBlocks = blocks(on: .trailing, fit: fit)
        ForEach(trailingBlocks) { block in
            content(block, fit, side: .trailing)
        }
    }

    /// Neighbors that share a background. All of it is the identity because iPadOS ignores an item or
    /// a `ToolbarSpacer` added later inside an existing `ForEach` element.
    private struct Block: Identifiable {
        var items: [TitlebarItem]
        var separated: Bool
        var head: TitlebarItem { items[0] }
        var id: String { items.map(\.rawValue).joined(separator: "+") + "-\(separated)" }
    }

    private func blocks(on side: TitlebarSide, fit: WorkspaceToolbarFit) -> [Block] {
        let grouped = model.settings.titlebarItems(on: side).filter(fit.items.contains).reduce(into: [[TitlebarItem]]()) { groups, item in
            if let last = groups.last?.last, WorkspaceToolbarFit.group(of: last)?.contains(item) == true {
                groups[groups.count - 1].append(item)
            } else {
                groups.append([item])
            }
        }
        return grouped.enumerated().map { index, items in
            let isLast = index == grouped.count - 1
            let separated = side == .leading || !isLast || items[0] != .host || fit.named.contains(.host)
            return Block(items: items, separated: separated)
        }
    }

    /// The navigation bar pushes these items to its trailing edge and ignores a flexible spacer between them.
    @ToolbarContentBuilder private func centering(_ fit: WorkspaceToolbarFit) -> some ToolbarContent {
        ToolbarSpacer(.fixed, placement: .primaryAction)
        // An item is at least this wide with its padding.
        if fit.centeringWidth > 40 {
            ToolbarItem(placement: .primaryAction) {
                Color.clear
                    .frame(width: fit.centeringWidth - 32, height: 1)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            .sharedBackgroundVisibility(.hidden)
        }
    }

    /// Status is flat, as on the Mac, so what is going on doesn't look like part of an action. Each kind
    /// of action has one background; the host at the trailing end shares the ⋯ menu's, except while it shows a name.
    @ToolbarContentBuilder private func content(_ block: Block, _ fit: WorkspaceToolbarFit,
                                                side: TitlebarSide) -> some ToolbarContent {
        let placement: ToolbarItemPlacement = side == .leading ? .topBarLeading : .primaryAction
        if block.head == .activity || block.head == .problems {
            ToolbarItem(placement: placement) { control(block.head, fit) }
                .sharedBackgroundVisibility(.hidden)
        } else {
            ToolbarItemGroup(placement: placement) {
                ForEach(block.items, id: \.self) { control($0, fit) }
            }
            if block.separated {
                ToolbarSpacer(.fixed, placement: placement)
            }
        }
    }

    private func control(_ item: TitlebarItem, _ fit: WorkspaceToolbarFit) -> some View {
        WorkspaceToolbarControl(model: model, item: item, showsName: fit.named.contains(item))
    }
}

/// The branch beside the sidebar's button, without a background. With the sidebar hidden,
/// it is in the main area's toolbar.
struct SidebarBranchItem: ToolbarContent {
    @ObservedObject var model: IPadModel

    var body: some ToolbarContent {
        if model.git != nil, model.showsToolbarItem(.branch) {
            ToolbarItem(placement: .topBarLeading) {
                WorkspaceToolbarControl(model: model, item: .branch, showsName: true)
                    // The navigation bar can keep an item from the previous workspace.
                    .id(ObjectIdentifier(model))
            }
            .sharedBackgroundVisibility(.hidden)
        }
    }
}

/// Follows the model itself: the navigation bar doesn't build an item again while the list of items stays the same.
private struct WorkspaceToolbarControl: View {
    @ObservedObject var model: IPadModel
    let item: TitlebarItem
    let showsName: Bool

    var body: some View {
        switch item {
        case .branch:
            if let repo = model.git {
                TitlebarBranchControl(repo: repo, switchingTo: model.switchingBranch, merge: model.branchMerge, showsName: showsName, switchBranch: { model.switchBranch($0) }, newBranch: { model.newBranch() },
                                      newWorkspace: { model.workspaces?.newWorkspace() },
                                      canMerge: model.canMergeCurrentBranch, configuredDefaultBranch: model.configuredDefaultBranch, mergeHostStatus: model.mergeHostStatus,
                                      updateFrom: { model.mergeBranch($0) }, syncAndMerge: { model.syncAndMerge($0) },
                                      mergeInto: { model.mergeCurrentBranch(into: $0) },
                                      openChanges: { model.open(repo.changes) })
            }
        case .updateFromBase:
            TitlebarBaseUpdateControl(model: model, showsTitle: showsName)
        case .changes:
            if let repo = model.git {
                TitlebarChangesControl(count: model.changedFileCount) {
                    model.open(repo.changes(remoteCount: model.remoteChangeCount))
                }
            } else if model.gitRepositoryError != nil {
                TitlebarChangesControl(count: 0) {
                    model.open(.changes(count: 0))
                }
            }
        case .activity:
            TitlebarActivityControl(items: model.toolbarActivity, activeEntry: model.area.activeEntry,
                                    showsTitle: showsName) {
                model.open($0.entry, unhide: $0.kind != .runningTask)
            }
        case .problems:
            TitlebarProblemsControl(errors: model.problems.errorCount, warnings: model.problems.warningCount,
                                    total: model.problems.totalCount) { model.showProblems() }
        case .runTask:
            TitlebarRunTaskControl(tasks: model.tasksCatalog.workspaceAndDetected, selected: model.toolbarTask,
                                   running: model.taskRuns.running,
                                   runTitle: { model.taskPlace?.title("Run \($0.label)") ?? "Run \($0.label)" },
                                   run: { model.runTask($0) }, stop: { model.stopTask($0.id) },
                                   select: { model.selectedTaskLabel = $0.label }, configure: { model.editWorkspaceTasks() })
        case .newChat: TitlebarActionButton(.newChat) { model.newChat() }
        case .newTerminal: TitlebarActionButton(.newTerminal) { model.open(.terminalLauncher) }
        case .layoutMenu: TitlebarLayoutMenuControl(layout: model.area.layout, actions: model.layoutActions)
        case .splitRight: TitlebarActionButton(.splitRight) { model.perform(.splitRight) }
        case .splitBelow: TitlebarActionButton(.splitBelow) { model.perform(.splitBelow) }
        case .newPopup: TitlebarActionButton(.newPopup) { model.newPopup() }
        case .host: RunLocationButton(showsName: showsName)
        case .sidebarToggle, .pullRequest, .inputBox: EmptyView()
        }
    }
}

/// Chosen layout controls that don't fit the toolbar, at the top of the ⋯ menu. The menu always has the others.
struct WorkspaceToolbarOverflow: View {
    @EnvironmentObject private var model: IPadModel

    var body: some View {
        let fit = WorkspaceToolbarFit(model)
        let hidden = [TitlebarItem.layoutMenu, .splitRight, .splitBelow, .newPopup].filter {
            model.workspace != nil && model.showsToolbarItem($0) && !fit.items.contains($0)
        }
        if !hidden.isEmpty {
            Section {
                if hidden.contains(.layoutMenu) {
                    Menu("Layout", systemImage: "rectangle.split.2x2") {
                        TitlebarLayoutMenuItems(layout: model.area.layout, actions: model.layoutActions)
                    }
                }
                if hidden.contains(.splitRight) {
                    Button("Split Right", systemImage: "rectangle.split.2x1") { model.perform(.splitRight) }
                }
                if hidden.contains(.splitBelow) {
                    Button("Split Below", systemImage: "rectangle.split.1x2") { model.perform(.splitBelow) }
                }
                if hidden.contains(.newPopup) {
                    Button(TitlebarItem.newPopup.title, systemImage: SmartEntry.Kind.popupLauncher.symbolName) { model.newPopup() }
                }
            }
        }
    }
}

private extension IPadModel {
    var layoutActions: TitlebarLayoutMenuItems.Actions {
        .init(splitRight: { self.perform(.splitRight) }, splitBelow: { self.perform(.splitBelow) },
              resetSizes: { self.perform(.resetSplitSizes) }, closeSplit: { self.perform(.closeSplit) },
              closeOthers: { self.perform(.closeOtherPanes) })
    }
}
#endif
