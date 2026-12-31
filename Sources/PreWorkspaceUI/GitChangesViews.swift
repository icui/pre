import EditorCore
import SwiftUI

/// What the shared Changes views read and do. The Mac window model adopts it with host Git;
/// the iPad adopts it with embedded Git (plan step 12). Every write goes through the window's
/// `GitService`, so the views never build Git commands themselves.
@MainActor
public protocol GitChangesModel: ObservableObject {
    var commitMessage: String { get set }
    var commitOptions: CommitOptions { get set }
    var gitActionError: String? { get set }
    /// The remote command running now ("Fetching…"); one runs at a time.
    var remoteAction: String? { get }
    /// The branch being checked out, until the window has read it.
    var switchingBranch: String? { get }
    var isCommitting: Bool { get }
    var commitShortcutEnabled: Bool { get }
    var lastCommit: MadeCommit? { get }

    /// False where no on-device model can draft a message; the sparkles button is hidden.
    var canGenerateCommitMessages: Bool { get }
    var isGeneratingCommitMessage: Bool { get }
    var isAutoGeneratingCommitMessage: Bool { get }
    var activeSuggestedCommitMessage: String? { get }
    var effectiveCommitMessage: String { get }
    var autoGenerateCommitMessageEnabled: Bool { get }
    func commitSuggestionContextKey(for git: GitWorkspace, options: CommitOptions) -> CommitSuggestionContextKey
    func scheduleAutoCommitMessageIfNeeded()
    func generateCommitMessage()

    func commit(thenPush: Bool)
    func setAmend(_ on: Bool)
    func undoLastCommit()

    func switchBranch(_ name: String)
    func newBranch()
    var git: GitWorkspace? { get }
    var branchMerge: BranchMerge? { get set }
    func performMerge(_ name: String) async throws -> BranchMerge.Phase?
    #if os(macOS)
    func resolveMergeWithChat(_ paths: [String])
    #endif
    func cherryPick(_ ref: String)
    func promptCherryPick()
    func deleteBranch(_ name: String)

    func fetch()
    func pull()
    func push()
    func continueOperation()
    func abortOperation()

    func stage(_ changes: [GitChange])
    func unstage(_ changes: [GitChange])
    /// Asks for confirmation first (Cancel is the default).
    func discard(_ changes: [GitChange])
    /// Opens a file's diff the way a click on its row does.
    func showChanges(_ diff: SmartEntry, of change: GitChange?, group: String)
}

public extension GitChangesModel {
    func mergeBranch(_ name: String) {
        guard let git, name != git.status.branch, git.operation == nil, branchMerge?.phase != .running else { return }
        let merge = BranchMerge(source: name, target: git.status.branch)
        branchMerge = merge
        gitActionError = nil
        Task {
            do {
                let phase = try await performMerge(name)
                guard branchMerge == merge else { return }
                if let phase { branchMerge?.phase = phase } else { branchMerge = nil }
            } catch {
                guard branchMerge == merge else { return }
                branchMerge = nil
                gitActionError = "Couldn’t merge “\(name)”. \(error.localizedDescription)"
            }
        }
    }

    func reconcileMerge(previous: GitWorkspace?) {
        let updated = branchMerge?.refreshed(from: previous, to: git)
        if updated != branchMerge { branchMerge = updated }
    }

    /// Amend… on the latest commit: shows the commit box with its message, also with nothing to commit.
    func amendLastCommit() {
        UserDefaults.standard.set(ChangesListKind.working.rawValue, forKey: ChangesLayoutKeys.list)
        setAmend(true)
    }
}

/// The host where the workspace's commits are made. Files here can only be moved there or discarded.
public struct GitCommitHost {
    public let name: String
    let isBusy: Bool
    let move: @MainActor ([GitChange]) -> Void

    public static func explanation(_ host: String) -> String {
        "With \(host) chosen under Run On, commits are made there, in Changes."
    }

    public init(name: String, isBusy: Bool, move: @escaping @MainActor ([GitChange]) -> Void) {
        self.name = name
        self.isBusy = isBusy
        self.move = move
    }
}

/// Working Changes: the branch menu and remote buttons, an operation in progress, the last
/// error, the commit box while there's something to commit here, the Conflicts, Staged, Unstaged
/// and Untracked groups with their stage, unstage and discard buttons, and the sections of
/// execution hosts below, each with its own commit box under its header.
/// Platform extras come in as views: `branchAccessory` under the branch row (the Mac's pull
/// request row), `banner` as its own row (the Mac's worktree link) and `rowMenu` as each file
/// row's context menu.
public struct GitWorkingChangesList<Model: GitChangesModel, BranchAccessory: View, Banner: View, RemoteSection: View, RowMenu: View>: View {
    @ObservedObject var model: Model
    let repo: GitWorkspace
    /// Names the files here, once a host's sections can follow them.
    let showsLocalHeader: Bool
    /// Nil when commits are made here, also while a merge, rebase or cherry-pick here has to be finished.
    let commitHost: GitCommitHost?
    let branchAccessory: BranchAccessory
    let banner: Banner
    let remoteSection: RemoteSection
    let rowMenu: (SmartEntry, GitChange?, String) -> RowMenu
    let compactRowMenu: (@MainActor (SmartEntry, GitChange?, String) -> [ContextMenuItem])?

    public init(model: Model, repo: GitWorkspace, showsLocalHeader: Bool = false, commitHost: GitCommitHost? = nil,
                @ViewBuilder branchAccessory: () -> BranchAccessory,
                @ViewBuilder banner: () -> Banner,
                @ViewBuilder remoteSection: () -> RemoteSection,
                @ViewBuilder rowMenu: @escaping (SmartEntry, GitChange?, String) -> RowMenu) {
        self.model = model
        self.repo = repo
        self.showsLocalHeader = showsLocalHeader
        self.commitHost = repo.operation == nil ? commitHost : nil
        self.branchAccessory = branchAccessory()
        self.banner = banner()
        self.remoteSection = remoteSection()
        self.rowMenu = rowMenu
        self.compactRowMenu = nil
    }

    public init(model: Model, repo: GitWorkspace, showsLocalHeader: Bool = false, commitHost: GitCommitHost? = nil,
                @ViewBuilder branchAccessory: () -> BranchAccessory,
                @ViewBuilder banner: () -> Banner,
                @ViewBuilder remoteSection: () -> RemoteSection,
                @ContextMenuItemsBuilder compactRowMenu: @escaping @MainActor (SmartEntry, GitChange?, String) -> [ContextMenuItem])
    where RowMenu == EmptyView {
        self.model = model
        self.repo = repo
        self.showsLocalHeader = showsLocalHeader
        self.commitHost = repo.operation == nil ? commitHost : nil
        self.branchAccessory = branchAccessory()
        self.banner = banner()
        self.remoteSection = remoteSection()
        self.rowMenu = { _, _, _ in EmptyView() }
        self.compactRowMenu = compactRowMenu
    }

    public var body: some View {
        List {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    branchMenu
                    if repo.operation == nil, !otherBranches.isEmpty {
                        mergeMenu
                    }
                    Spacer()
                    GitRemoteButtons(model: model, repo: repo)
                }
                .disabled(model.branchMerge?.phase == .running)
                if let merge = model.branchMerge, repo.operation == nil {
                    mergeFeedback(merge)
                }
                branchAccessory
            }
            .listRowBackground(Color.clear)
            banner
                .listRowBackground(Color.clear)
            if let operation = repo.operation {
                operationRow(operation)
                    .listRowBackground(Color.clear)
            }
            if let error = model.gitActionError {
                HStack(alignment: .firstTextBaseline) {
                    Label(error, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.red)
                        .popupSafeTextSelection()
                    Spacer()
                    Button("Dismiss") { model.gitActionError = nil }
                        .buttonStyle(.borderless)
                }
                .listRowBackground(Color.clear)
            }
            if commitHost != nil { remoteSection }
            if let commitHost {
                if !repo.status.changes.isEmpty { deviceHeader(commitHost) }
            } else if showsLocalHeader {
                Section { localCommit } header: { Text("Local") }
            } else {
                localCommit
            }
            ForEach(GitWorkspace.groups, id: \.self) { group in
                let entries = repo.diffs(group)
                if !entries.isEmpty {
                    section(group, entries: entries)
                }
            }
            if commitHost == nil { remoteSection }
        }
        #if os(iOS)
        .listStyle(.plain)
        #endif
        .scrollContentBackground(.hidden)
    }

    private func deviceHeader(_ host: GitCommitHost) -> some View {
        Section {
            Text("These files aren’t on \(host.name), so work there doesn’t see them. Move them there to commit them.")
                .font(.caption)
                .foregroundStyle(.paneSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .listRowBackground(Color.clear)
        } header: {
            HStack(spacing: 6) {
                Text("On This Device")
                Spacer()
                Button("Move All to \(host.name)") { host.move(repo.status.changes) }
                    .buttonStyle(.borderless)
                    .font(.caption)
                    .disabled(host.isBusy)
                    .accessibilityIdentifier("PreMoveAllToHost")
            }
        }
    }

    /// The commit box, or what a clean folder says instead.
    @ViewBuilder private var localCommit: some View {
        if repo.offersCommit(model.commitOptions) {
            GitCommitBox(model: model, repo: repo)
                .listRowSeparator(showsLocalHeader ? .automatic : .hidden, edges: .top)
                .listRowBackground(Color.clear)
        } else if model.lastCommit?.hash == repo.status.oid, repo.operation == nil {
            LastCommitLine(model: model)
                .font(.caption)
                .foregroundStyle(.paneSecondary)
                .listRowBackground(Color.clear)
        }
        if repo.status.changes.isEmpty {
            Text(showsLocalHeader ? "No local changes" : "Working tree clean")
                .foregroundStyle(.paneSecondary)
                .listRowBackground(Color.clear)
        }
    }

    private var branchMenu: some View {
        Menu {
            ForEach(repo.branches, id: \.self) { name in
                Toggle(name, isOn: Binding(get: { name == model.switchingBranch ?? repo.status.branch },
                                           set: { _ in model.switchBranch(name) }))
            }
            if !repo.branches.isEmpty { Divider() }
            Button("New Branch…") { model.newBranch() }
            let others = otherBranches
            if !others.isEmpty {
                Menu("Cherry-Pick Branch Tip") {
                    ForEach(others, id: \.self) { name in
                        Button(name) { model.cherryPick(name) }
                            .disabled(repo.operation != nil)
                    }
                }
            }
            Button("Cherry-Pick Commit…") { model.promptCherryPick() }
                .disabled(repo.operation != nil)
            if !others.isEmpty {
                Divider()
                Menu("Delete Branch") {
                    ForEach(others, id: \.self) { name in
                        Button(name + "…") { model.deleteBranch(name) }
                    }
                }
            }
        } label: {
            let name = model.switchingBranch ?? [repo.status.branch, repo.status.branch == "(detached)" ? String(repo.status.oid.prefix(8)) : ""]
                .filter { !$0.isEmpty }.joined(separator: " ")
            #if os(iOS)
            // In a List, a menu's Label loses its title on iPad and stretches the row.
            HStack(spacing: 6) {
                Image(systemName: "arrow.triangle.branch")
                Text(name).lineLimit(1)
            }
            #else
            Label(name, systemImage: "arrow.triangle.branch")
            #endif
        }
        .borderlessMenu()
        .lineLimit(1)
        .disabled(model.switchingBranch != nil)
        .help("Switch, create, cherry-pick or delete a branch")
    }

    private var otherBranches: [String] { repo.branches.filter { $0 != repo.status.branch } }

    private var mergeMenu: some View {
        Menu {
            Section("Merge into “\(repo.status.branch)”") {
                ForEach(otherBranches, id: \.self) { name in
                    Button(name) { model.mergeBranch(name) }
                }
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "arrow.triangle.merge")
                Text("Merge")
            }
        }
        .borderlessMenu()
        .fixedSize()
        .disabled(model.isCommitting || model.remoteAction != nil || model.switchingBranch != nil)
        .help("Merge another branch into “\(repo.status.branch)”")
    }

    @ViewBuilder private func mergeFeedback(_ merge: BranchMerge) -> some View {
        switch merge.phase {
        case .needsCommit:
            Text("Waiting for the merge commit…")
        case .running:
            HStack {
                ProgressView().controlSize(.small)
                Text("Merging “\(merge.source)” into “\(merge.target)”…")
            }
        case .finished(_, let alreadyUpToDate):
            VStack(alignment: .leading, spacing: 6) {
                Label(!alreadyUpToDate ? "Merged “\(merge.source)” into “\(merge.target)”."
                      : "“\(merge.target)” already includes “\(merge.source)”.", systemImage: "checkmark.circle")
                HStack {
                    Button("Delete Branch…") { model.deleteBranch(merge.source) }
                    Button("Dismiss") { model.branchMerge = nil }
                }
                .buttonStyle(.borderless)
            }
        }
    }

    @ViewBuilder private func operationRow(_ operation: GitOperation) -> some View {
        let conflicts = repo.status.changes.filter(\.conflicted)
        if operation == .merge, let first = conflicts.first {
            VStack(alignment: .leading, spacing: 8) {
                Label("Resolve conflicts in \(conflicts.count) file\(conflicts.count == 1 ? "" : "s"), then commit the merge.",
                      systemImage: "exclamationmark.triangle")
                HStack {
                    Button("Resolve Conflict") {
                        model.showChanges(.gitDiff(group: "Conflicts", path: first.path), of: first, group: "Conflicts")
                    }
                    .help("Open \(first.path)")
                    #if os(macOS)
                    Button("Resolve with Chat") { model.resolveMergeWithChat(conflicts.map(\.path)) }
                    #endif
                    Spacer()
                    Button("Abort…") { model.abortOperation() }
                }
                .buttonStyle(.borderless)
            }
        } else {
            operationControls(operation)
        }
    }

    private func operationControls(_ operation: GitOperation) -> some View {
        HStack {
            let labelTitle = switch operation {
            case .merge: "Merging"
            case .rebase: "Rebasing"
            case .cherryPick: "Cherry-picking"
            }
            let nextStep = switch operation {
            case .merge: "Commit to finish the merge."
            case .rebase: "Continue to the next commit."
            case .cherryPick: "Continue to finish the cherry-pick."
            }
            Label(labelTitle, systemImage: "arrow.triangle.merge")
            Text(repo.status.changes.contains(where: \.conflicted)
                 ? "Resolve conflicts, then \(operation == .merge ? "commit" : "continue")."
                 : nextStep)
                .foregroundStyle(.paneSecondary)
            Spacer()
            if operation.continueArguments != nil {
                Button("Continue") { model.continueOperation() }
                    .disabled(repo.status.changes.contains(where: \.conflicted))
                    .help(operation == .cherryPick ? "Commit the resolved cherry-pick" : "Commit the resolved changes and go on with the rebase")
            }
            Button("Abort…") { model.abortOperation() }
                .help("Go back to before the \(operation == .merge ? "merge" : operation == .rebase ? "rebase" : "cherry-pick")")
        }
    }

    private func section(_ group: String, entries: [SmartEntry]) -> some View {
        let action = GitIndexAction(group: group)
        return Section {
            ForEach(entries) { diff in
                let change = repo.status.changes.first { $0.path == diff.title }
                HStack {
                    Button { model.showChanges(diff, of: change, group: group) } label: {
                        HStack(spacing: 6) {
                            GitStatusLabel(code: repo.code(for: diff), compact: true)
                            Text(diff.title)
                        }
                    }
                    Spacer(minLength: 8)
                    if let stat = repo.lineStat(for: diff), stat.isNonZero {
                        GitLineStatLabel(stat: stat)
                    }
                    if let change {
                        // The same order as the section header.
                        if GitFileCommand.available(in: group, canTrashUntracked: repo.canTrashUntracked).contains(.discard) {
                            Button { model.discard([change]) } label: {
                                Image(systemName: "arrow.uturn.backward.circle")
                            }
                            .buttonStyle(.borderless)
                            .help("Discard Changes…")
                            .accessibilityLabel("Discard Changes to \(diff.title)")
                        }
                        if let commitHost {
                            Button { commitHost.move([change]) } label: { Image(systemName: "arrow.up.circle") }
                                .buttonStyle(.borderless)
                                .disabled(commitHost.isBusy)
                                .help("Move to \(commitHost.name)")
                                .accessibilityLabel("Move \(diff.title) to \(commitHost.name)")
                        }
                        // Staged files have to be unstaged before they can be discarded.
                        if commitHost == nil || action == .unstage {
                            Button { action.run(on: [change], model: model) } label: {
                                Image(systemName: action.symbol)
                            }
                            .buttonStyle(.borderless)
                            .help(action.title)
                            .accessibilityLabel("\(action.title) \(diff.title)")
                        }
                    }
                }
                .modifier(PlatformRowMenu(swiftUIMenu: { rowMenu(diff, change, group) },
                                          compactMenu: compactRowMenu.map { builder in { builder(diff, change, group) } }))
                .listRowBackground(Color.clear)
            }
        } header: {
            HStack(spacing: 6) {
                Text(group)
                Text("\(entries.count)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.paneSecondary)
                if let total = repo.totalLineStat(for: group) {
                    GitLineStatLabel(stat: total)
                }
                Spacer()
                if GitFileCommand.available(in: group, canTrashUntracked: repo.canTrashUntracked).contains(.discard) {
                    Button("Discard All") { model.discard(repo.changes(in: group)) }
                        .buttonStyle(.borderless)
                        .font(.caption)
                }
                if commitHost == nil || action == .unstage {
                    Button(action.allTitle) { action.run(on: repo.changes(in: group), model: model) }
                        .buttonStyle(.borderless)
                        .font(.caption)
                }
            }
        }
    }
}

/// Fetch, Pull and Push beside the branch menu. Pull and Push carry the behind and ahead
/// counts; one remote command runs at a time.
struct GitRemoteButtons<Model: GitChangesModel>: View {
    @ObservedObject var model: Model
    let repo: GitWorkspace

    var body: some View {
        // Until the switch ends, Git may still be on the branch before it.
        let busy = model.remoteAction != nil || model.switchingBranch != nil
        let upstream = repo.status.upstream
        HStack(spacing: 10) {
            if let action = model.remoteAction {
                ProgressView().controlSize(.small)
                Text(action).foregroundStyle(.paneSecondary)
            }
            Button { model.fetch() } label: {
                Image(systemName: "arrow.triangle.2.circlepath")
            }
            .disabled(busy || repo.remotes.isEmpty)
            .help(repo.remotes.isEmpty ? "No remotes to fetch from" : "Fetch from all remotes")
            .accessibilityLabel("Fetch")
            Button { model.pull() } label: {
                count(repo.status.behind, systemImage: "arrow.down")
            }
            .disabled(busy || upstream.isEmpty)
            .help(upstream.isEmpty ? "This branch has no upstream to pull from"
                  : "Pull from \(upstream)" + (repo.status.behind > 0 ? " (\(repo.status.behind) behind)" : ""))
            .accessibilityLabel("Pull")
            Button { model.push() } label: {
                count(repo.status.ahead, systemImage: "arrow.up")
            }
            .disabled(busy || repo.pushArguments == nil)
            .help(repo.pushTarget.map { upstream.isEmpty ? "Publish this branch to \($0)" : "Push to \($0)"
                    + (repo.status.ahead > 0 ? " (\(repo.status.ahead) ahead)" : "") }
                  ?? (repo.remotes.isEmpty ? "No remote to push to" : "Choose a remote: none is named origin"))
            .accessibilityLabel("Push")
        }
        .buttonStyle(.borderless)
    }

    private func count(_ n: Int, systemImage: String) -> some View {
        HStack(spacing: 2) {
            Image(systemName: systemImage)
            if n > 0 { Text("\(n)").monospacedDigit() }
        }
    }
}

/// "Committed 1a2b3c4. Undo"
private struct LastCommitLine<Model: GitChangesModel>: View {
    @ObservedObject var model: Model

    var body: some View {
        if let made = model.lastCommit {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text((made.amended ? "Amended " : "Committed ") + String(made.hash.prefix(7)) + ".")
                Button("Undo") { model.undoLastCommit() }
                    .linkButton()
                    .foregroundStyle(.tint)
                    .help("Move the branch back and keep the changes staged")
            }
        }
    }
}

/// Commits the files here. The button's title and the line below come from `GitCommit.plan`,
/// so they always say what pressing it will do.
public struct GitCommitBox<Model: GitChangesModel>: View {
    @ObservedObject var model: Model
    let repo: GitWorkspace
    var autoFocus: Bool

    public init(model: Model, repo: GitWorkspace, autoFocus: Bool = false) {
        self.model = model
        self.repo = repo
        self.autoFocus = autoFocus
    }

    private struct AutoGenerateTrigger: Equatable {
        let contextKey: CommitSuggestionContextKey
        let enabled: Bool
        let isBlank: Bool
    }

    private var autoGenerateTrigger: AutoGenerateTrigger {
        AutoGenerateTrigger(
            contextKey: model.commitSuggestionContextKey(for: repo, options: model.commitOptions),
            enabled: model.autoGenerateCommitMessageEnabled,
            isBlank: GitCommit.isBlank(model.commitMessage)
        )
    }

    private var draft: CommitMessageDraft? {
        guard model.canGenerateCommitMessages else { return nil }
        let canGenerate = GitCommit.plan(message: "x", status: repo.status, options: model.commitOptions,
                                         head: repo.head, operation: repo.operation).blocker == nil
        return CommitMessageDraft(
            suggested: model.activeSuggestedCommitMessage,
            isBusy: model.isGeneratingCommitMessage || model.isAutoGeneratingCommitMessage,
            unavailable: canGenerate ? nil : "No changes to summarize",
            isDisabled: model.isGeneratingCommitMessage || model.isCommitting
        ) { model.generateCommitMessage() }
    }

    public var body: some View {
        let options = model.commitOptions
        let plan = GitCommit.plan(message: model.effectiveCommitMessage, status: repo.status, options: options,
                                  head: repo.head, operation: repo.operation)
        let commitDisabled = plan.blocker != nil || model.isCommitting || model.switchingBranch != nil
        CommitMessageBox(
            message: $model.commitMessage,
            placeholder: options.amend ? "Message for the amended commit" : "Commit message",
            draft: draft, buttonTitle: plan.buttonTitle, isDisabled: commitDisabled,
            isDefault: true, shortcutEnabled: model.commitShortcutEnabled, autoFocus: autoFocus, identifier: "PreCommit"
        ) {
            model.commit(thenPush: false)
        } leading: {
            Menu {
                Picker("Include", selection: $model.commitOptions.scope) {
                    ForEach(CommitScope.allCases, id: \.self) { scope in
                        Text(scope.title).tag(scope)
                    }
                }
                .pickerStyle(.inline)
            } label: {
                Text(options.scope == .automatic ? "Automatic: \(plan.scope == .staged ? "Staged" : "All")" : options.scope.title)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .borderlessMenu()
            .help(options.scope.help)
            .accessibilityLabel("What to commit")
            Toggle("Amend", isOn: Binding(get: { options.amend }, set: { model.setAmend($0) }))
                .checkboxToggle()
                .fixedSize()
                .disabled(repo.head == nil)
                .help("Replace the last commit with this message and anything staged")
        } options: {
            Toggle("Sign Off", isOn: $model.commitOptions.signOff)
            Toggle("Skip Hooks", isOn: $model.commitOptions.skipHooks)
            Divider()
            Button(plan.buttonTitle + " & Push") { model.commit(thenPush: true) }
                .disabled(commitDisabled || repo.pushArguments == nil || model.remoteAction != nil)
        } caption: {
            let optionTags = [options.signOff ? "Signed off" : nil, options.skipHooks ? "Hooks skipped" : nil].compactMap { $0 }
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                if let made = model.lastCommit, made.hash == repo.status.oid, !options.amend, repo.operation == nil {
                    LastCommitLine(model: model)
                    if !optionTags.isEmpty { Text("· " + optionTags.joined(separator: " · ")) }
                } else {
                    let status = plan.blocker.flatMap { $0 == "Enter a commit message." ? nil : $0 } ?? plan.summary
                    Text(([status] + optionTags).joined(separator: " · "))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .onAppear { model.scheduleAutoCommitMessageIfNeeded() }
        .onChange(of: autoGenerateTrigger) { _, _ in
            model.scheduleAutoCommitMessageIfNeeded()
        }
        // No cancel on disappear: List recycles this row when it scrolls out of view, which
        // used to drop the draft. The task checks the repo state before storing its result.
    }
}

/// Lays out the commit box's 4 controls (scope, Amend, tools, Commit) on one row when wide enough
/// (Changes pane), or splits cleanly into two balanced rows in narrow panes and popovers:
/// Row 1: scope (leading) + Amend (trailing); Row 2: tools (leading) + Commit (trailing).
struct GitCommitControlsLayout: Layout {
    var spacing: CGFloat = 10
    var minGap: CGFloat = 12
    var rowSpacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard subviews.count == 4 else { return .zero }
        let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
        let oneRowWidth = sizes[0].width + spacing + sizes[1].width + minGap + sizes[2].width + spacing + sizes[3].width
        let available = proposal.width ?? oneRowWidth
        if oneRowWidth <= available {
            let height = sizes.map(\.height).max() ?? 0
            return CGSize(width: proposal.width ?? oneRowWidth, height: height)
        }
        let row1Height = max(sizes[0].height, sizes[1].height)
        let row2Height = max(sizes[2].height, sizes[3].height)
        return CGSize(width: available, height: row1Height + rowSpacing + row2Height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 4 else { return }
        let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
        let oneRowWidth = sizes[0].width + spacing + sizes[1].width + minGap + sizes[2].width + spacing + sizes[3].width
        if oneRowWidth <= bounds.width {
            let midY = bounds.midY
            subviews[0].place(at: CGPoint(x: bounds.minX, y: midY), anchor: .leading,
                              proposal: ProposedViewSize(sizes[0]))
            subviews[1].place(at: CGPoint(x: bounds.minX + sizes[0].width + spacing, y: midY), anchor: .leading,
                              proposal: ProposedViewSize(sizes[1]))
            subviews[3].place(at: CGPoint(x: bounds.maxX, y: midY), anchor: .trailing,
                              proposal: ProposedViewSize(sizes[3]))
            subviews[2].place(at: CGPoint(x: bounds.maxX - sizes[3].width - spacing, y: midY), anchor: .trailing,
                              proposal: ProposedViewSize(sizes[2]))
        } else {
            let row1Height = max(sizes[0].height, sizes[1].height)
            let row2Height = max(sizes[2].height, sizes[3].height)
            let row1MidY = bounds.minY + row1Height / 2
            let row2MidY = bounds.minY + row1Height + rowSpacing + row2Height / 2
            let maxScopeWidth = max(0, bounds.width - sizes[1].width - spacing)
            let scopeWidth = min(sizes[0].width, maxScopeWidth)
            subviews[0].place(at: CGPoint(x: bounds.minX, y: row1MidY), anchor: .leading,
                              proposal: ProposedViewSize(width: scopeWidth, height: sizes[0].height))
            subviews[1].place(at: CGPoint(x: bounds.maxX, y: row1MidY), anchor: .trailing,
                              proposal: ProposedViewSize(sizes[1]))
            subviews[2].place(at: CGPoint(x: bounds.minX, y: row2MidY), anchor: .leading,
                              proposal: ProposedViewSize(sizes[2]))
            subviews[3].place(at: CGPoint(x: bounds.maxX, y: row2MidY), anchor: .trailing,
                              proposal: ProposedViewSize(sizes[3]))
        }
    }
}

/// What a Changes group's buttons do: staged files unstage, everything else stages
/// (staging a conflicted file marks it resolved, as `git add` does).
private enum GitIndexAction {
    case stage, unstage, markResolved

    init(group: String) {
        self = switch group {
        case "Staged": .unstage
        case "Conflicts": .markResolved
        default: .stage
        }
    }

    var title: String {
        switch self {
        case .stage: "Stage"
        case .unstage: "Unstage"
        case .markResolved: "Mark Resolved"
        }
    }

    var allTitle: String {
        switch self {
        case .stage: "Stage All"
        case .unstage: "Unstage All"
        case .markResolved: "Mark All Resolved"
        }
    }

    var symbol: String { self == .unstage ? "minus.circle" : "plus.circle" }

    @MainActor func run<Model: GitChangesModel>(on changes: [GitChange], model: Model) {
        if self == .unstage { model.unstage(changes) } else { model.stage(changes) }
    }
}

/// Added and removed line counts (`+N −M`) for a file row or Changes section header.
public struct GitLineStatLabel: View {
    let stat: GitLineStat

    public init(stat: GitLineStat) {
        self.stat = stat
    }

    public var body: some View {
        HStack(spacing: 4) {
            if stat.added > 0 {
                Text("+\(stat.added)").foregroundStyle(GitToneColors.added)
            }
            if stat.removed > 0 {
                Text("−\(stat.removed)").foregroundStyle(GitToneColors.removed)
            }
        }
        .font(.caption.monospacedDigit())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(stat.added) added, \(stat.removed) removed")
    }
}

/// Mac control styles the Changes views use, with the platform default on iPad.
extension View {
    @ViewBuilder func borderlessMenu() -> some View {
        #if os(macOS)
        menuStyle(.borderlessButton)
        #else
        self
        #endif
    }

    @ViewBuilder func checkboxToggle() -> some View {
        #if os(macOS)
        toggleStyle(.checkbox)
        #else
        self
        #endif
    }

    @ViewBuilder func linkButton() -> some View {
        #if os(macOS)
        buttonStyle(.link)
        #else
        buttonStyle(.borderless)
        #endif
    }
}
