import AppKit
import EditorCore
import PreHostUI
import SwiftUI

/// View-local popover state for title bar controls (SwiftUI `@State` is unavailable with CLT).
final class TitlebarPopoverState: ObservableObject {
    @Published var isOpen = false
}

/// Measured widths of the leading and trailing title bar control clusters so `UnifiedInputBox`
/// stays centered when room permits and clamps cleanly without overlapping in narrow windows.
final class TitlebarMetrics: ObservableObject {
    @Published var leadingWidth: CGFloat = 0
    @Published var trailingWidth: CGFloat = 0
}

// MARK: - Leading controls (Branch & Worktree, Execution Host, PR & Checks)

struct TitlebarLeadingControls: View {
    @ObservedObject var model: WorkspaceWindowModel
    @ObservedObject private var destinations = RunDestinations.shared

    /// The widest set that fits. The host goes last, as it changes where commands run.
    var body: some View {
        ViewThatFits(in: .horizontal) {
            controls()
            controls(pullRequest: false)
            controls(branch: false, pullRequest: false)
            controls(branch: false, pullRequest: false, hostName: false)
        }
    }

    private func controls(branch: Bool = true, pullRequest: Bool = true, hostName: Bool = true) -> some View {
        HStack(spacing: 4) {
            if branch, model.showsTitlebarItem(.branch), let repo = model.git {
                TitlebarBranchControl(model: model, repo: repo)
            }
            if model.showsTitlebarItem(.host), let name = model.remoteHostName {
                TitlebarHostControl(model: model, name: name, showsName: hostName, sync: model.hostSync)
            }
            if pullRequest, model.showsTitlebarItem(.pullRequest), model.git != nil,
               let pr = model.gitHub.pullRequest, pr.state == .open {
                TitlebarPullRequestControl(model: model, pr: pr)
            }
        }
        .contextMenu { TitlebarItemsMenu(window: model) }
    }
}

private struct TitlebarBranchControl: View {
    @ObservedObject var model: WorkspaceWindowModel
    let repo: GitWorkspace
    @Environment(\.openWindow) private var openWindow

    private var labelText: String {
        if repo.status.branch == "(detached)" {
            let short = String(repo.status.oid.prefix(7))
            return short.isEmpty ? "detached" : "detached · \(short)"
        }
        return repo.status.branch
    }

    private var isLinkedWorktree: Bool { repo.mainCheckout != nil }

    var body: some View {
        Menu {
            if let mainCheckout = repo.mainCheckout {
                let name = mainCheckout.branch ?? URL(fileURLWithPath: mainCheckout.path).lastPathComponent
                Button("Open Main Checkout (\(name))") {
                    model.openWorktree(mainCheckout, openWindow: openWindow)
                }
                Divider()
            }
            if !repo.branches.isEmpty {
                Section("Branches") {
                    ForEach(repo.branches, id: \.self) { name in
                        Toggle(name, isOn: Binding(
                            get: { name == repo.status.branch },
                            set: { _ in model.switchBranch(name) }
                        ))
                    }
                }
            }
            Button("New Branch…") { model.newBranch() }
            Divider()
            Button("Open Changes") { model.open(repo.changes) }
            if repo.userWorktrees.count > 1 {
                Menu("Worktrees") {
                    ForEach(repo.userWorktrees) { worktree in
                        let folder = URL(fileURLWithPath: worktree.path).lastPathComponent
                        let title = worktree.branch.map { "\($0) · \(folder)" } ?? folder
                        Toggle(title, isOn: Binding(
                            get: { worktree.id == repo.currentWorktree?.id },
                            set: { _ in model.openWorktree(worktree, openWindow: openWindow) }
                        ))
                    }
                    Divider()
                    Button("Manage Worktrees…") { model.open(repo.worktreesEntry) }
                }
            } else {
                Button("Worktrees…") { model.open(repo.worktreesEntry) }
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: isLinkedWorktree ? "square.stack.3d.up" : "arrow.triangle.branch")
                    .font(.system(size: 11, weight: .medium))
                Text(labelText)
                    .font(.system(size: 12, weight: .medium))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: 140, alignment: .leading)
            }
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .buttonStyle(FlatToolbarButtonStyle(flexibleWidth: true, elevatesWhenPressed: true))
        .fixedSize()
        .help(isLinkedWorktree ? "Worktree branch: \(labelText). Click to switch branch or worktree." : "Current branch: \(labelText). Click to switch branch or worktree.")
        .accessibilityLabel("Branch \(labelText)")
        .accessibilityIdentifier("PreTitlebarBranchButton")
    }
}

/// The remote host this workspace's tasks and terminals run on, shown only while Run on names
/// one. It says where work runs, not whether the host is reachable: no connection is held per
/// workspace.
private struct TitlebarHostControl: View {
    @ObservedObject var model: WorkspaceWindowModel
    let name: String
    let showsName: Bool
    @ObservedObject var sync: HostSync
    @ObservedObject private var hosts = ExecutionHostsModel.shared

    var body: some View {
        let host = model.runDestinationPreference.host
        let problem = model.runHostProblem(host)
        let hostID: UUID? = if case .remote(let id, _) = host { id } else { nil }
        Menu {
            Section(problem ?? "Tasks and terminals run on \(name)") {
                if let folder = model.linkedRemoteFolder, folder.hostID == hostID {
                    if folder.isChosen {
                        Text("Host folder" + (sync.branch(of: folder).map { ": on \($0)" } ?? ""))
                    }
                    Text(folder.path)
                    Button("Copy Remote Folder Path") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(folder.path, forType: .string)
                    }
                }
            }
            if problem == nil, model.chosenHostFolder == nil, let root = model.git?.root ?? model.mainFolder, let profile = hosts.list.hosts.first(where: { $0.id == hostID }) {
                HostSyncMenu(sync: sync, root: root, host: profile, syncNow: { model.syncNow(on: profile) },
                             showChanges: { model.syncNow(on: profile, showingChanges: true) },
                             reviewFiles: { model.reviewFilesNotSent(to: profile) })
            }
            Divider()
            Button("New Terminal on \(name)") { model.newTerminal() }
                .disabled(problem != nil)
            if model.git != nil {
                Button("New Terminal in New Worktree") { model.newTerminalInNewWorktree() }
                    .disabled(problem != nil)
            }
            Button("New Terminal with Options…") { model.showTerminalOptions() }
            if model.git != nil {
                Button("Worktrees on \(name)") {
                    model.executionWorktrees.isExpanded = true
                    model.showWorktrees()
                }
                .disabled(problem != nil)
            }
            Divider()
            RunOnMenu(window: model)
            Button("Host Settings…") { model.showHostSettings() }
        } label: {
            HStack(spacing: 4) {
                if let hostID, sync.activity[hostID] != nil {
                    ProgressView().controlSize(.mini)
                } else {
                    Image(systemName: problem == nil ? "server.rack" : "exclamationmark.triangle")
                        .font(.system(size: 11, weight: .medium))
                }
                if showsName {
                    Text(name)
                        .font(.system(size: 12, weight: .medium))
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .frame(maxWidth: 120, alignment: .leading)
                }
            }
            .foregroundStyle(problem == nil ? Color.accentColor : Color.orange)
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .buttonStyle(FlatToolbarButtonStyle(flexibleWidth: true, elevatesWhenPressed: true))
        .fixedSize()
        .help(problem ?? "Tasks and terminals run on \(name). Click for terminals, worktrees and other hosts.")
        .accessibilityLabel("Execution host \(name)")
        .accessibilityIdentifier("PreTitlebarHostButton")
        .task(id: model.chosenHostFolder) { model.refreshHostBranch() }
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

// MARK: - Trailing controls (On-demand Activity & Problems, Opt-in Actions & Layout)

struct TitlebarTrailingControls: View {
    @ObservedObject var model: WorkspaceWindowModel

    var body: some View {
        HStack(spacing: 2) {
            if model.showsTitlebarItem(.activity) {
                TitlebarActivityControl(model: model)
            }
            if model.showsTitlebarItem(.problems), model.problemCount > 0 {
                TitlebarProblemsControl(model: model)
            }
            if model.showsTitlebarItem(.runTask) {
                TitlebarRunTaskControl(model: model)
            }
            if model.showsTitlebarItem(.newChat) {
                Button {
                    model.newChat()
                } label: {
                    Image(systemName: "bubble.left.and.text.bubble.right")
                        .font(.system(size: 13.5, weight: .regular))
                }
                .buttonStyle(FlatToolbarButtonStyle())
                .help("New Chat")
                .accessibilityLabel("New Chat")
                .accessibilityIdentifier("PreTitlebarNewChatButton")
            }
            if model.showsTitlebarItem(.newTerminal) {
                Button {
                    model.newTerminal()
                } label: {
                    Image(systemName: "terminal")
                        .font(.system(size: 13.5, weight: .regular))
                }
                .buttonStyle(FlatToolbarButtonStyle())
                .help("New Terminal")
                .accessibilityLabel("New Terminal")
                .accessibilityIdentifier("PreTitlebarNewTerminalButton")
            }
            if model.showsTitlebarItem(.layoutMenu) {
                TitlebarLayoutMenuControl(model: model)
            }
            if model.showsTitlebarItem(.splitRight) {
                Button {
                    model.splitBlank(.right)
                } label: {
                    Image(systemName: "rectangle.split.2x1")
                        .font(.system(size: 15, weight: .regular))
                }
                .buttonStyle(FlatToolbarButtonStyle())
                .help("Split Right (⌘D)")
                .accessibilityLabel("Split Right")
            }
            if model.showsTitlebarItem(.splitBelow) {
                Button {
                    model.splitBlank(.bottom)
                } label: {
                    Image(systemName: "rectangle.split.1x2")
                        .font(.system(size: 15, weight: .regular))
                }
                .buttonStyle(FlatToolbarButtonStyle())
                .help("Split Below (⇧⌘D)")
                .accessibilityLabel("Split Below")
            }
        }
        .contextMenu { TitlebarItemsMenu(window: model) }
    }
}

private struct TitlebarActivityItem: Identifiable {
    enum Kind { case needsYou, runningChat, runningTask, background, review }
    let id: SmartEntry.ID
    let kind: Kind
    let title: String
    let subtitle: String
    let entry: SmartEntry
}

private struct TitlebarActivityControl: View {
    @ObservedObject var model: WorkspaceWindowModel
    @StateObject private var popover = TitlebarPopoverState()

    private var items: [TitlebarActivityItem] {
        var needsYou: [TitlebarActivityItem] = []
        var running: [TitlebarActivityItem] = []
        var background: [TitlebarActivityItem] = []
        var review: [TitlebarActivityItem] = []

        for chat in model.chats.sessions where !chat.isFinished {
            switch chat.run.badge {
            case .needsYou:
                needsYou.append(TitlebarActivityItem(
                    id: chat.id, kind: .needsYou, title: chat.title,
                    subtitle: "Needs you · \(chat.provider.shortName)", entry: chat.entry))
            case .running:
                running.append(TitlebarActivityItem(
                    id: chat.id, kind: .runningChat, title: chat.title,
                    subtitle: "Running · \(chat.provider.shortName)", entry: chat.entry))
            case .review:
                review.append(TitlebarActivityItem(
                    id: chat.id, kind: .review, title: chat.title,
                    subtitle: "Ready for review · \(chat.provider.shortName)", entry: chat.entry))
            case .failed, .idle, .done:
                if chat.isRunning {
                    running.append(TitlebarActivityItem(
                        id: chat.id, kind: .runningChat, title: chat.title,
                        subtitle: "Running · \(chat.provider.shortName)", entry: chat.entry))
                } else if !model.backgroundTasks(chat).isEmpty {
                    let count = model.backgroundTasks(chat).count
                    background.append(TitlebarActivityItem(
                        id: chat.id, kind: .background, title: chat.title,
                        subtitle: count == 1 ? "1 background task" : "\(count) background tasks", entry: chat.entry))
                }
            }
        }

        for run in model.runningTaskRuns {
            running.append(TitlebarActivityItem(
                id: run.id, kind: .runningTask, title: run.task.label,
                subtitle: "Running task", entry: run.entry))
        }

        return needsYou + running + background + review
    }

    var body: some View {
        let active = items
        if !active.isEmpty {
            let primary = active[0]
            Button {
                if active.count == 1 {
                    model.open(primary.entry, unhide: primary.kind != .runningTask)
                } else {
                    popover.isOpen.toggle()
                }
            } label: {
                HStack(spacing: 5) {
                    statusGlyph(for: primary.kind)
                    Text(pillTitle(primary: primary.kind, total: active.count))
                        .font(.system(size: 11.5, weight: .medium))
                        .monospacedDigit()
                        .lineLimit(1)
                }
            }
            .buttonStyle(FlatToolbarButtonStyle(flexibleWidth: true, elevatesWhenPressed: true))
            .fixedSize()
            .help(active.count == 1 ? "\(primary.title) — \(primary.subtitle)" : "\(active.count) active items")
            .accessibilityLabel("Live Activity: \(pillTitle(primary: primary.kind, total: active.count))")
            .accessibilityIdentifier("PreTitlebarActivityButton")
            .popover(isPresented: $popover.isOpen, arrowEdge: .bottom) {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(active) { item in
                        Button {
                            popover.isOpen = false
                            model.open(item.entry, unhide: item.kind != .runningTask)
                        } label: {
                            HStack(spacing: 8) {
                                statusGlyph(for: item.kind)
                                    .frame(width: 14)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(item.title)
                                        .font(.callout.weight(.medium))
                                        .lineLimit(1)
                                    Text(item.subtitle)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                                Spacer(minLength: 8)
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 6)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(6)
                .frame(minWidth: 220, maxWidth: 300)
            }
        }
    }

    @ViewBuilder
    private func statusGlyph(for kind: TitlebarActivityItem.Kind) -> some View {
        switch kind {
        case .needsYou:
            Image(systemName: "exclamationmark.circle.fill")
                .font(.system(size: 11.5))
                .foregroundStyle(.orange)
        case .runningChat, .runningTask:
            ProgressView()
                .controlSize(.mini)
        case .background:
            Image(systemName: "clock")
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
        case .review:
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 11.5))
                .foregroundStyle(Color.accentColor)
        }
    }

    private func pillTitle(primary: TitlebarActivityItem.Kind, total: Int) -> String {
        switch primary {
        case .needsYou: total > 1 ? "Needs You · \(total)" : "Needs You"
        case .runningChat, .runningTask: total > 1 ? "\(total) Running" : "Running"
        case .background: total > 1 ? "Background · \(total)" : "Background"
        case .review: total > 1 ? "\(total) to Review" : "Review"
        }
    }
}

private struct TitlebarProblemsControl: View {
    @ObservedObject var model: WorkspaceWindowModel

    var body: some View {
        let errors = model.problems.errorCount + model.configurationProblems.count
        let warnings = model.problems.warningCount
        Button {
            model.showProblems()
        } label: {
            HStack(spacing: 5) {
                if errors > 0 {
                    HStack(spacing: 2) {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(.red)
                        Text("\(errors)")
                            .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                    }
                }
                if warnings > 0 {
                    HStack(spacing: 2) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(.orange)
                        Text("\(warnings)")
                            .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                    }
                }
                if errors == 0 && warnings == 0 {
                    HStack(spacing: 2) {
                        Image(systemName: "exclamationmark.circle")
                            .font(.system(size: 11))
                        Text("\(model.problemCount)")
                            .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                    }
                }
            }
        }
        .buttonStyle(FlatToolbarButtonStyle(flexibleWidth: true))
        .fixedSize()
        .help("Show Problems (\(model.problemCount))")
        .accessibilityLabel("Problems: \(model.problemCount)")
        .accessibilityIdentifier("PreTitlebarProblemsButton")
    }
}

@MainActor
private final class TitlebarSplitButtonState: ObservableObject {
    @Published var isPrimaryHovered = false
    @Published var isMenuHovered = false
    @Published var isPrimaryPressed = false
    @Published var isMenuPressed = false

    var isActive: Bool {
        isPrimaryHovered || isMenuHovered || isPrimaryPressed || isMenuPressed
    }
}

/// Segment button style for a unified split control in the title bar: fills its half cleanly
/// inside the parent's clipped rounded rectangle while reporting hover/press to the group.
private struct SplitToolbarSegmentButtonStyle: ButtonStyle {
    var leadingPadding: CGFloat = 0
    var trailingPadding: CGFloat = 0
    var fixedWidth: CGFloat? = nil
    let onHoverChange: (Bool) -> Void
    let onPressChange: (Bool) -> Void

    func makeBody(configuration: Configuration) -> some View {
        SegmentView(
            configuration: configuration,
            leadingPadding: leadingPadding,
            trailingPadding: trailingPadding,
            fixedWidth: fixedWidth,
            onHoverChange: onHoverChange,
            onPressChange: onPressChange
        )
    }

    private struct SegmentView: View {
        let configuration: ButtonStyleConfiguration
        let leadingPadding: CGFloat
        let trailingPadding: CGFloat
        let fixedWidth: CGFloat?
        let onHoverChange: (Bool) -> Void
        let onPressChange: (Bool) -> Void
        @Environment(\.isEnabled) private var isEnabled
        @StateObject private var hover = HoverState()

        var body: some View {
            let isPressed = isEnabled && configuration.isPressed
            let isHovered = isEnabled && hover.isHovering
            configuration.label
                .symbolRenderingMode(.monochrome)
                .foregroundStyle(Color(nsColor: !isEnabled ? .disabledControlTextColor
                                       : (isPressed || isHovered) ? .labelColor : .secondaryLabelColor))
                .padding(.leading, leadingPadding)
                .padding(.trailing, trailingPadding)
                .frame(width: fixedWidth, height: 28)
                .background {
                    if isPressed {
                        Rectangle().fill(.fill)
                    } else if isHovered {
                        Rectangle().fill(.fill.tertiary)
                    }
                }
                .contentShape(.rect)
                .onHover { hovering in
                    hover.isHovering = hovering
                    onHoverChange(hovering)
                }
                .onChange(of: configuration.isPressed) { _, pressed in
                    onPressChange(pressed)
                }
        }
    }
}

private struct TitlebarRunTaskControl: View {
    @ObservedObject var model: WorkspaceWindowModel
    @StateObject private var splitState = TitlebarSplitButtonState()

    private var selectedTask: TaskDefinition? {
        let tasks = model.tasksCatalog.workspaceAndDetected
        guard !tasks.isEmpty else { return nil }
        if let label = model.selectedTitlebarTaskLabel,
           let match = tasks.first(where: { $0.label == label }) {
            return match
        }
        return tasks.first
    }

    var body: some View {
        let tasks = model.tasksCatalog.workspaceAndDetected
        let running = model.runningTaskRuns
        if let task = selectedTask {
            let activeRun = running.first { $0.task.label == task.label } ?? running.first
            let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
            HStack(spacing: 0) {
                Button {
                    if let activeRun {
                        model.stopTaskRun(activeRun.id)
                    } else {
                        model.selectedTitlebarTaskLabel = task.label
                        model.runTask(task, preserveHidden: true)
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: activeRun != nil ? "stop.fill" : "play.fill")
                            .font(.system(size: 10.5, weight: .regular))
                        Text(activeRun?.task.label ?? task.label)
                            .font(.system(size: 12, weight: .medium))
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .frame(maxWidth: 110, alignment: .leading)
                    }
                }
                .buttonStyle(SplitToolbarSegmentButtonStyle(
                    leadingPadding: 8,
                    trailingPadding: 7,
                    onHoverChange: { splitState.isPrimaryHovered = $0 },
                    onPressChange: { splitState.isPrimaryPressed = $0 }
                ))
                .fixedSize()
                .overlay(alignment: .trailing) {
                    Rectangle()
                        .fill(Color(nsColor: .separatorColor).opacity(splitState.isActive ? 0.85 : 0.55))
                        .frame(width: 1, height: 14)
                        .allowsHitTesting(false)
                }
                .help(activeRun != nil ? "Stop \(activeRun!.task.label)" : "Run \(task.label)")
                .accessibilityLabel(activeRun != nil ? "Stop \(activeRun!.task.label)" : "Run \(task.label)")
                .accessibilityIdentifier("PreTitlebarRunTaskButton")

                Menu {
                    let configured = tasks.filter { $0.source != .detected }
                    let detected = tasks.filter { $0.source == .detected }
                    ForEach(configured, id: \.label) { item in
                        Toggle(item.label, isOn: Binding(
                            get: { item.label == task.label },
                            set: { _ in model.selectedTitlebarTaskLabel = item.label }
                        ))
                    }
                    if !detected.isEmpty {
                        Section("Detected") {
                            ForEach(detected, id: \.label) { item in
                                Toggle(item.label, isOn: Binding(
                                    get: { item.label == task.label },
                                    set: { _ in model.selectedTitlebarTaskLabel = item.label }
                                ))
                            }
                        }
                    }
                    Divider()
                    if model.git != nil {
                        Button("Run \(task.label) in New Worktree") { model.runInNewWorktree(task) }
                    }
                    Button("Configure Tasks…") { model.showTasksEditor() }
                } label: {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 8.5, weight: .semibold))
                }
                .menuStyle(.button)
                .menuIndicator(.hidden)
                .buttonStyle(SplitToolbarSegmentButtonStyle(
                    fixedWidth: 20,
                    onHoverChange: { splitState.isMenuHovered = $0 },
                    onPressChange: { splitState.isMenuPressed = $0 }
                ))
                .fixedSize()
                .help("Select Task")
                .accessibilityLabel("Select Task")
                .accessibilityIdentifier("PreTitlebarSelectTaskButton")
            }
            .background {
                if splitState.isActive {
                    shape.fill(.fill.quaternary)
                }
            }
            .clipShape(shape)
        } else {
            Button {
                model.showTasksEditor()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "play.fill")
                        .font(.system(size: 10.5, weight: .regular))
                    Text("Configure Task")
                        .font(.system(size: 12, weight: .medium))
                        .lineLimit(1)
                }
            }
            .buttonStyle(FlatToolbarButtonStyle(flexibleWidth: true))
            .fixedSize()
            .help("Configure Tasks…")
            .accessibilityLabel("Configure Tasks")
            .accessibilityIdentifier("PreTitlebarRunTaskButton")
        }
    }
}

private struct TitlebarLayoutMenuControl: View {
    @ObservedObject var model: WorkspaceWindowModel

    var body: some View {
        Menu {
            Button("Split Right") { model.splitBlank(.right) }
            Button("Split Below") { model.splitBlank(.bottom) }
            Divider()
            Button("Reset Split Sizes") { model.resetSplitSizes() }
            Button("Close Split") { model.requestCloseSplit() }
                .disabled(model.area.layout.focusedPane == nil || model.area.layout.slots.count <= 1)
            Button("Close Other Panes") { model.requestCloseOtherPanes() }
                .disabled(model.area.layout.slots.count <= 1)
        } label: {
            Image(systemName: "rectangle.split.2x2")
                .font(.system(size: 14, weight: .regular))
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .buttonStyle(FlatToolbarButtonStyle(elevatesWhenPressed: true))
        .fixedSize()
        .help("Layout Options")
        .accessibilityLabel("Layout Options")
        .accessibilityIdentifier("PreTitlebarLayoutMenuButton")
    }
}
