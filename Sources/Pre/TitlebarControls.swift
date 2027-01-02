import AppKit
import EditorCore
import PreHostUI
import PreWorkspaceUI
import SwiftUI

/// Measured widths of the leading and trailing title bar control clusters so `UnifiedInputBox`
/// stays centered when room permits and clamps cleanly without overlapping in narrow windows.
final class TitlebarMetrics: ObservableObject {
    @Published var leadingWidth: CGFloat = 0
    @Published var trailingWidth: CGFloat = 0
}

// MARK: - Leading and trailing title bar controls

struct TitlebarSideControls: View {
    @ObservedObject var model: WorkspaceWindowModel
    @ObservedObject private var destinations = RunDestinations.shared
    let side: TitlebarSide

    private static let layoutActions: Set<TitlebarItem> = [.layoutMenu, .splitRight, .splitBelow, .newPopup]
    private static let quickActions: Set<TitlebarItem> = [.runTask, .newChat, .newTerminal]

    init(model: WorkspaceWindowModel, side: TitlebarSide) {
        self.model = model
        self.side = side
    }

    /// The widest set that fits. Optional actions drop first; a host's name outlasts the branch,
    /// as it changes where commands run, while This Mac's goes first.
    var body: some View {
        let runsHere = model.runDestinationPreference.host == .thisMac
        let actions = Self.layoutActions.union(Self.quickActions)
        ViewThatFits(in: .horizontal) {
            controls()
            controls(without: Self.layoutActions)
            controls(without: actions)
            controls(without: actions, updateTitle: false)
            controls(without: actions.union([.pullRequest]), updateTitle: false)
            controls(without: actions.union(runsHere ? [.pullRequest] : [.pullRequest, .branch]), hostName: !runsHere, updateTitle: false)
            controls(without: actions.union([.pullRequest, .branch]), hostName: false, updateTitle: false)
            controls(without: actions.union([.pullRequest, .branch, .updateFromBase, .changes]), hostName: false)
        }
    }

    private func controls(without dropped: Set<TitlebarItem> = [], hostName: Bool = true, updateTitle: Bool = true) -> some View {
        let items = model.settings.titlebarItems(on: side).filter {
            !dropped.contains($0) && model.showsTitlebarItem($0)
        }
        return HStack(spacing: side == .leading ? 4 : 2) {
            ForEach(items, id: \.self) { control($0, hostName: hostName, updateTitle: updateTitle) }
        }
        .contextMenu { TitlebarItemsMenu(window: model) }
    }

    @ViewBuilder private func control(_ item: TitlebarItem, hostName: Bool, updateTitle: Bool) -> some View {
        switch item {
        case .branch:
            if let repo = model.git { MacBranchControl(model: model, repo: repo) }
        case .updateFromBase:
            TitlebarBaseUpdateControl(model: model, showsTitle: updateTitle)
        case .changes:
            if let repo = model.git {
                let count = repo.status.changes.count + model.remoteChangeCount
                TitlebarChangesControl(count: count) { model.open(repo.changes(remoteCount: model.remoteChangeCount)) }
            }
        case .host:
            if model.mainFolder != nil {
                MacRunLocationControl(model: model, showsName: hostName)
            }
        case .pullRequest:
            if model.git != nil, let pr = model.gitHub.pullRequest, pr.state == .open {
                TitlebarPullRequestControl(model: model, pr: pr)
            }
        case .activity:
            TitlebarActivityControl(items: WindowActivityItem.items(
                chats: model.chats.sessions, runningTasks: model.runningTaskRuns,
                backgroundTasks: { model.backgroundTasks($0).count }
            ), activeEntry: model.area.activeEntry) { model.open($0.entry, unhide: $0.kind != .runningTask) }
        case .problems:
            TitlebarProblemsControl(errors: model.problems.errorCount + model.configurationProblems.count,
                                    warnings: model.problems.warningCount, total: model.problemCount) { model.showProblems() }
        case .runTask:
            let tasks = model.tasksCatalog.workspaceAndDetected
            TitlebarRunTaskControl(
                tasks: tasks, selected: tasks.first { $0.label == model.selectedTitlebarTaskLabel } ?? tasks.first,
                running: model.runningTaskRuns,
                runTitle: { model.runDestinationPreference.title("Run \($0.label)") },
                run: {
                    model.selectedTitlebarTaskLabel = $0.label
                    model.runTask($0, preserveHidden: true)
                },
                stop: { model.stopTaskRun($0.id) },
                select: { model.selectedTitlebarTaskLabel = $0.label },
                configure: { model.showTasksEditor() })
        case .newChat: TitlebarActionButton(.newChat) { model.newChat() }
        case .newTerminal: TitlebarActionButton(.newTerminal) { model.newTerminal() }
        case .layoutMenu:
            TitlebarLayoutMenuControl(layout: model.area.layout, actions: .init(
                splitRight: { model.splitBlank(.right) }, splitBelow: { model.splitBlank(.bottom) },
                resetSizes: { model.resetSplitSizes() }, closeSplit: { model.requestCloseSplit() },
                closeOthers: { model.requestCloseOtherPanes() }))
        case .splitRight: TitlebarActionButton(.splitRight) { model.splitBlank(.right) }
        case .splitBelow: TitlebarActionButton(.splitBelow) { model.splitBlank(.bottom) }
        case .newPopup: TitlebarActionButton(.newPopup) { model.newPopup() }
        case .sidebarToggle, .inputBox: EmptyView()
        }
    }
}

private struct MacBranchControl: View {
    @ObservedObject var model: WorkspaceWindowModel
    let repo: GitWorkspace
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        TitlebarBranchControl(repo: repo, switchingTo: model.switchingBranch, merge: model.branchMerge,
                              worktrees: .init(open: { model.openWorktree($0, openWindow: openWindow) },
                                               manage: { model.open(repo.worktreesEntry) }),
                              switchBranch: { model.switchBranch($0) },
                              newBranch: { model.newBranch() },
                              newWorkspace: { model.workspaces?.newWorkspace() },
                              canMerge: model.canMergeCurrentBranch, configuredDefaultBranch: model.configuredDefaultBranch, mergeHostStatus: model.mergeHostStatus,
                              updateFrom: { model.mergeBranch($0) }, syncAndMerge: { model.syncAndMerge($0) },
                              mergeInto: { model.mergeCurrentBranch(into: $0) },
                              openChanges: { model.open(repo.changes) })
    }
}

private struct MacRunLocationControl: View {
    @ObservedObject var model: WorkspaceWindowModel
    let showsName: Bool
    /// Observed for removed hosts and their current names.
    @ObservedObject private var hosts = ExecutionHostsModel.shared

    init(model: WorkspaceWindowModel, showsName: Bool) {
        self.model = model
        self.showsName = showsName
    }

    var body: some View {
        let host = model.runDestinationPreference.host
        HostBranchLocationButton(sync: model.hostBranches, host: hosts.list.hosts.first { $0.id == host.hostID },
                                 problem: model.runHostProblem(host), showsName: showsName) {
            MacRunLocationMenu(window: model)
        }
    }
}

private struct TitlebarPullRequestControl: View {
    @ObservedObject var model: WorkspaceWindowModel
    let pr: GitHubPullRequest
    @StateObject private var popover = TitlebarPopoverState()

    var body: some View {
        let unresolved = model.gitHub.unresolvedReviewCount
        Button {
            if !popover.isOpen { model.shownCheckID = nil }
            popover.isOpen.toggle()
        } label: {
            HStack(spacing: 4) {
                Text("#\(String(pr.number))")
                    .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                if pr.checks.total > 0 {
                    CheckResultIcon(state: pr.checks.state)
                        .font(.system(size: 11))
                    if pr.checks.failed > 0 {
                        Text("\(pr.checks.failed)")
                            .font(.system(size: 11, weight: .medium).monospacedDigit())
                            .foregroundStyle(.red)
                    }
                }
                if unresolved > 0 {
                    HStack(spacing: 2) {
                        Image(systemName: "text.bubble")
                            .font(.system(size: 10.5))
                        Text("\(unresolved)")
                            .font(.system(size: 11, weight: .medium).monospacedDigit())
                    }
                    .foregroundStyle(Color.accentColor)
                }
            }
        }
        .buttonStyle(FlatToolbarButtonStyle(isSelected: popover.isOpen, flexibleWidth: true, elevatesWhenPressed: true))
        .fixedSize()
        .help("Pull Request #\(pr.number): \(pr.title)")
        .accessibilityLabel("Pull Request #\(pr.number)")
        .accessibilityIdentifier("PreTitlebarPRButton")
        .popover(isPresented: $popover.isOpen, arrowEdge: .bottom) {
            TitlebarPullRequestPopover(model: model, pr: pr) {
                popover.isOpen = false
            }
        }
    }
}

private struct TitlebarPullRequestPopover: View {
    @ObservedObject var model: WorkspaceWindowModel
    let pr: GitHubPullRequest
    let dismiss: () -> Void

    private var headerSubtitle: String? {
        let count = model.gitHub.unresolvedReviewCount
        if count > 0 {
            return "\(count) unresolved review \(count == 1 ? "comment" : "comments")"
        }
        if !pr.baseRefName.isEmpty {
            return "\(pr.headRefName) → \(pr.baseRefName)"
        }
        return nil
    }

    var body: some View {
        let checks = model.gitHub.pullRequest?.checks ?? pr.checks
        if let id = model.shownCheckID, let check = checks.items.first(where: { $0.id == id }) {
            CheckLogView(model: model, check: check)
        } else if checks.total > 0 {
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(alignment: .firstTextBaseline) {
                        Text("Checks")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.paneSecondary)
                        Spacer()
                        Text(checks.summary)
                            .font(.caption)
                            .foregroundStyle(.paneSecondary)
                    }
                    .padding(.horizontal, 8)
                    .padding(.top, 2)
                    .padding(.bottom, 3)

                    ForEach(checks.items) { check in
                        CheckRow(model: model, check: check)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 8)
                .padding(.bottom, 6)
            }
            .contentMargins(.top, 6, for: .scrollContent)
            .scrollEdgeEffectStyle(.soft, for: .vertical)
            .safeAreaBar(edge: .top, spacing: 0) {
                header
            }
            .safeAreaBar(edge: .bottom, spacing: 0) {
                footer
            }
            .frame(width: 380)
            .frame(maxHeight: 440)
        } else {
            VStack(alignment: .leading, spacing: 0) {
                header
                Divider()
                footer
            }
            .frame(width: 380)
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text("#\(String(pr.number)) \(pr.title)")
                    .font(.headline)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                if pr.isDraft {
                    PullRequestStateBadge(pr: pr)
                }
            }
            if let subtitle = headerSubtitle {
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.paneSecondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 14)
        .padding(.top, 10)
        .padding(.bottom, 8)
    }

    private var footer: some View {
        HStack(spacing: 4) {
            ChatOutlineFooterButton(
                title: "Comments",
                symbol: "text.bubble",
                helpText: "Open the GitHub pane for this pull request"
            ) {
                dismiss()
                model.showGitHub(.currentPR)
            }
            if let repo = model.git {
                ChatOutlineFooterButton(
                    title: "Changes",
                    symbol: "plusminus.circle",
                    helpText: "Open Changes"
                ) {
                    dismiss()
                    model.open(repo.changes)
                }
            }
            Spacer()
            ChatOutlineFooterButton(
                title: "GitHub",
                symbol: "arrow.up.forward.square",
                helpText: "Open pull request #\(String(pr.number)) on GitHub"
            ) {
                dismiss()
                model.openOnGitHub(pr.url)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
    }
}


