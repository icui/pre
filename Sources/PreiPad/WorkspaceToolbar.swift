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
    static let gitItems: Set<TitlebarItem> = [.branch, .changes]
    static let newItems: Set<TitlebarItem> = [.newChat, .newTerminal]
    static let layoutItems: Set<TitlebarItem> = [.layoutMenu, .splitRight, .splitBelow]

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
        if model.canvasFrame.minX < 100 { room -= 130 }
        guard model.workspace != nil else { return }

        let activity = model.toolbarActivity
        let priority: [TitlebarItem] = [.host, .branch, .changes, .activity, .problems, .runTask, .newChat, .newTerminal,
                                        .layoutMenu, .splitRight, .splitBelow]
        for item in priority where model.showsToolbarItem(item) {
            var needed = Self.iconWidth
            switch item {
            case .host where model.hostSync == nil, .branch where model.git == nil,
                 .changes where model.toolbarChangeCount == 0,
                 .activity where activity.isEmpty, .problems where model.problems.totalCount == 0:
                continue
            case .changes:
                needed += Self.textWidth("\(model.toolbarChangeCount)", limit: 40)
            case .problems:
                needed += model.problems.errorCount > 0 && model.problems.warningCount > 0 ? 45 : 10
            case .runTask:
                needed += 40 + Self.textWidth(model.toolbarTask?.label ?? "Configure Task", limit: 110)
            default: break
            }
            // The space before another background; status has none.
            if let group = [Self.gitItems, Self.newItems, Self.layoutItems].first(where: { $0.contains(item) }) {
                if items.isDisjoint(with: group) { needed += 12 }
            } else if item != .activity, item != .problems {
                needed += 6
            }
            // Whatever comes later matters less, so it doesn't jump ahead of one that didn't fit.
            guard needed <= room else { break }
            room -= needed
            if !Self.gitItems.contains(item) { trailing += needed }
            items.insert(item)
        }
        let names: [(TitlebarItem, String, CGFloat)] = [
            (.activity, TitlebarActivityControl.title(activity), 140), (.host, model.runPlace?.title ?? "Choose Host", model.runWorktree == nil ? 120 : 200),
            (.branch, model.git.map(TitlebarBranchControl.name) ?? "", 140)
        ]
        // A chosen host's name is in its menu. A worktree says so, as work there isn't on the files here.
        for (item, name, limit) in names where items.contains(item) && (item != .host || model.runHost == nil || model.runWorktree != nil) {
            let needed = Self.textWidth(name, limit: limit)
            guard needed <= room else { continue }
            room -= needed
            if item != .branch { trailing += needed }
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

    var toolbarChangeCount: Int {
        guard let git else { return 0 }
        return git.status.changes.count + remoteChangeCount
    }
}

/// The command bar, and the title bar controls the person chose: Git on the leading side of the command bar, status and
/// actions on the trailing side. Unlike on the Mac, the host is there too, beside the ⋯ menu.
struct WorkspaceToolbar: ToolbarContent {
    @ObservedObject var model: IPadModel

    var body: some ToolbarContent {
        let fit = WorkspaceToolbarFit(model)
        if !fit.items.isDisjoint(with: WorkspaceToolbarFit.gitItems), let repo = model.git {
            ToolbarItemGroup(placement: .topBarLeading) {
                if fit.items.contains(.branch) {
                    TitlebarBranchControl(repo: repo, isLocked: model.isCommittingRemoteChanges, showsName: fit.named.contains(.branch),
                                          switchBranch: { model.switchBranch($0) }, newBranch: { model.newBranch() },
                                          openChanges: { model.open(repo.changes) })
                }
                if fit.items.contains(.changes) {
                    TitlebarChangesControl(count: model.toolbarChangeCount) {
                        model.open(repo.changes(remoteCount: model.remoteChangeCount))
                    }
                }
            }
        }
        ToolbarItem(placement: .primaryAction) { WorkspaceCommandBar(palette: model.commandPalette) }
        centering(fit)
        status(fit)
        actions(fit)
        host(fit)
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

    /// Flat, as on the Mac, so what is going on doesn't look like part of an action.
    @ToolbarContentBuilder private func status(_ fit: WorkspaceToolbarFit) -> some ToolbarContent {
        if fit.items.contains(.activity) {
            ToolbarItem(placement: .primaryAction) {
                TitlebarActivityControl(items: model.toolbarActivity, activeEntry: model.area.activeEntry,
                                        showsTitle: fit.named.contains(.activity)) {
                    model.open($0.entry, unhide: $0.kind != .runningTask)
                }
            }
            .sharedBackgroundVisibility(.hidden)
        }
        if fit.items.contains(.problems) {
            ToolbarItem(placement: .primaryAction) {
                TitlebarProblemsControl(errors: model.problems.errorCount, warnings: model.problems.warningCount,
                                        total: model.problems.totalCount) { model.showProblems() }
            }
            .sharedBackgroundVisibility(.hidden)
        }
    }

    /// One background for each kind of action. The last spacer keeps the host and ⋯ menu apart.
    @ToolbarContentBuilder private func actions(_ fit: WorkspaceToolbarFit) -> some ToolbarContent {
        if fit.items.contains(.runTask) {
            ToolbarItem(placement: .primaryAction) {
                TitlebarRunTaskControl(tasks: model.tasksCatalog.workspaceAndDetected, selected: model.toolbarTask,
                                       running: model.taskRuns.running,
                                       runTitle: { model.taskPlace?.title("Run \($0.label)") ?? "Run \($0.label)" },
                                       run: { model.runTask($0) }, stop: { model.stopTask($0.id) },
                                       select: { model.selectedTaskLabel = $0.label }, configure: { model.editWorkspaceTasks() })
            }
            ToolbarSpacer(.fixed, placement: .primaryAction)
        }
        if !fit.items.isDisjoint(with: WorkspaceToolbarFit.newItems) {
            ToolbarItemGroup(placement: .primaryAction) {
                if fit.items.contains(.newChat) { TitlebarActionButton(.newChat) { model.newChat() } }
                if fit.items.contains(.newTerminal) { TitlebarActionButton(.newTerminal) { model.open(.terminalLauncher) } }
            }
            ToolbarSpacer(.fixed, placement: .primaryAction)
        }
        if !fit.items.isDisjoint(with: WorkspaceToolbarFit.layoutItems) {
            ToolbarItemGroup(placement: .primaryAction) {
                if fit.items.contains(.layoutMenu) { TitlebarLayoutMenuControl(layout: model.area.layout, actions: model.layoutActions) }
                if fit.items.contains(.splitRight) { TitlebarActionButton(.splitRight) { model.perform(.splitRight) } }
                if fit.items.contains(.splitBelow) { TitlebarActionButton(.splitBelow) { model.perform(.splitBelow) } }
            }
            ToolbarSpacer(.fixed, placement: .primaryAction)
        }
    }

    /// Shares the ⋯ menu's background, except while it reads Choose Host.
    @ToolbarContentBuilder private func host(_ fit: WorkspaceToolbarFit) -> some ToolbarContent {
        if fit.items.contains(.host) {
            let showsName = fit.named.contains(.host)
            ToolbarItem(placement: .primaryAction) { RunLocationButton(showsName: showsName) }
            if showsName { ToolbarSpacer(.fixed, placement: .primaryAction) }
        }
    }
}

/// Chosen layout controls that don't fit the toolbar, at the top of the ⋯ menu. The menu always has the others.
struct WorkspaceToolbarOverflow: View {
    @EnvironmentObject private var model: IPadModel

    var body: some View {
        let fit = WorkspaceToolbarFit(model)
        let hidden = [TitlebarItem.layoutMenu, .splitRight, .splitBelow].filter {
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
            }
        }
    }
}

private extension IPadModel {
    var layoutActions: TitlebarLayoutMenuItems.Actions {
        .init(splitRight: { self.perform(.splitRight) }, splitBelow: { self.perform(.splitBelow) },
              resetSizes: { self.perform(.resetSplitSizes) }, closeSplit: { self.perform(.closeSplit) },
              closeOthers: { self.closeOtherPanes() })
    }
}
#endif
