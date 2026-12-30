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
    var isCommitting: Bool { get }
    /// A remote commit is being made; what moves the branch is refused until then.
    var isCommittingRemoteChanges: Bool { get }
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
    func mergeBranch(_ name: String)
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

/// What Working Changes and its commit box read from a host's synced copy when one exists.
public struct GitRemoteChangesInfo {
    public let hostName: String
    /// Files changed on the host.
    public let fileCount: Int
    /// True when the host has more changed files than it lists.
    public let isTruncated: Bool
    /// The files a commit there takes in, or the first ones when truncated.
    public let files: [String]
    /// What's being done with remote changes now ("Moving 1 file to nuc…").
    public let activity: String?
    public var isBusy: Bool { activity != nil }
    /// Stops a commit being made on the host, while there is one.
    public let cancel: (() -> Void)?
    /// The host list is still loading or could not be verified.
    public let isUnverified: Bool
    /// Non-nil when remote changes are eligible for an auto-generated commit message.
    public let suggestionKey: RemoteCommitSuggestionKey?
    /// Commit them on the host and bring the commit here, optionally pushing afterward.
    public let commit: (String, Bool) -> Void
    /// Open Retrieve Changes… for manual file selection, secrets, or replacing with local.
    public let openRetrieve: () -> Void
    /// Leave these edits only on the host, taking them out of the files here.
    public let moveToHost: ([GitChange]) -> Void

    public init(hostName: String, fileCount: Int, isTruncated: Bool, files: [String], activity: String?, cancel: (() -> Void)? = nil, isUnverified: Bool,
                suggestionKey: RemoteCommitSuggestionKey? = nil,
                commit: @escaping (String, Bool) -> Void, openRetrieve: @escaping () -> Void,
                moveToHost: @escaping ([GitChange]) -> Void) {
        self.hostName = hostName
        self.fileCount = fileCount
        self.isTruncated = isTruncated
        self.files = files
        self.activity = activity
        self.cancel = cancel
        self.isUnverified = isUnverified
        self.suggestionKey = suggestionKey
        self.commit = commit
        self.openRetrieve = openRetrieve
        self.moveToHost = moveToHost
    }
}

/// Working Changes: the branch menu and remote buttons, an operation in progress, the last
/// error, the commit box, the Conflicts, Staged, Unstaged and Untracked groups with their
/// stage, unstage and discard buttons, and optional remote host changes as a second list below.
/// Platform extras come in as views: `branchAccessory` under the branch row (the Mac's pull
/// request row), `banner` as its own row (the Mac's worktree link) and `rowMenu` as each file
/// row's context menu.
public struct GitWorkingChangesList<Model: GitChangesModel, BranchAccessory: View, Banner: View, RemoteSection: View, RowMenu: View>: View {
    @ObservedObject var model: Model
    let repo: GitWorkspace
    let remoteChanges: GitRemoteChangesInfo?
    let branchAccessory: BranchAccessory
    let banner: Banner
    let remoteSection: RemoteSection
    let rowMenu: (SmartEntry, GitChange?, String) -> RowMenu
    let compactRowMenu: (@MainActor (SmartEntry, GitChange?, String) -> [ContextMenuItem])?

    public init(model: Model, repo: GitWorkspace, remoteChanges: GitRemoteChangesInfo? = nil,
                @ViewBuilder branchAccessory: () -> BranchAccessory,
                @ViewBuilder banner: () -> Banner,
                @ViewBuilder remoteSection: () -> RemoteSection,
                @ViewBuilder rowMenu: @escaping (SmartEntry, GitChange?, String) -> RowMenu) {
        self.model = model
        self.repo = repo
        self.remoteChanges = remoteChanges
        self.branchAccessory = branchAccessory()
        self.banner = banner()
        self.remoteSection = remoteSection()
        self.rowMenu = rowMenu
        self.compactRowMenu = nil
    }

    public init(model: Model, repo: GitWorkspace, remoteChanges: GitRemoteChangesInfo? = nil,
                @ViewBuilder branchAccessory: () -> BranchAccessory,
                @ViewBuilder banner: () -> Banner,
                @ViewBuilder remoteSection: () -> RemoteSection,
                @ContextMenuItemsBuilder compactRowMenu: @escaping @MainActor (SmartEntry, GitChange?, String) -> [ContextMenuItem])
    where RowMenu == EmptyView {
        self.model = model
        self.repo = repo
        self.remoteChanges = remoteChanges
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
                        .disabled(model.isCommittingRemoteChanges)
                    Spacer()
                    GitRemoteButtons(model: model, repo: repo)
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
            GitCommitBox(model: model, repo: repo, remoteChanges: remoteChanges)
                .listRowSeparator(.hidden, edges: .top)
                .listRowBackground(Color.clear)
            if repo.status.changes.isEmpty {
                Text((remoteChanges?.fileCount ?? 0) > 0 ? "No local changes" : "Working tree clean")
                    .foregroundStyle(.paneSecondary)
                    .listRowBackground(Color.clear)
            }
            ForEach(GitWorkspace.groups, id: \.self) { group in
                let entries = repo.diffs(group)
                if !entries.isEmpty {
                    section(group, entries: entries)
                }
            }
            remoteSection
        }
        #if os(iOS)
        .listStyle(.plain)
        #endif
        .scrollContentBackground(.hidden)
    }

    private var branchMenu: some View {
        Menu {
            ForEach(repo.branches, id: \.self) { name in
                Toggle(name, isOn: Binding(get: { name == repo.status.branch },
                                           set: { _ in model.switchBranch(name) }))
            }
            if !repo.branches.isEmpty { Divider() }
            Button("New Branch…") { model.newBranch() }
            let others = repo.branches.filter { $0 != repo.status.branch }
            if !others.isEmpty {
                Menu("Merge Branch") {
                    ForEach(others, id: \.self) { name in
                        Button("Merge “\(name)” into “\(repo.status.branch)”") {
                            model.mergeBranch(name)
                        }
                        .disabled(repo.operation != nil)
                    }
                }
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
            let name = [repo.status.branch, repo.status.branch == "(detached)" ? String(repo.status.oid.prefix(8)) : ""]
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
        .fixedSize()
        .help("Switch, create, merge, cherry-pick or delete a branch")
    }

    private func operationRow(_ operation: GitOperation) -> some View {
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
        let remote = group == "Unstaged" || group == "Untracked" ? remoteChanges : nil
        // A remote commit or move is writing these files and the index.
        let isBusy = remoteChanges?.isBusy == true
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
                            .disabled(isBusy)
                            .help("Discard Changes…")
                            .accessibilityLabel("Discard Changes to \(diff.title)")
                        }
                        if let remote {
                            Button { remote.moveToHost([change]) } label: {
                                Image(systemName: "minus.circle")
                            }
                            .buttonStyle(.borderless)
                            .disabled(isBusy)
                            .help("Move to \(remote.hostName)")
                            .accessibilityLabel("Move \(diff.title) to \(remote.hostName)")
                        }
                        Button { action.run(on: [change], model: model) } label: {
                            Image(systemName: action.symbol)
                        }
                        .buttonStyle(.borderless)
                        .disabled(isBusy)
                        .help(action.title)
                        .accessibilityLabel("\(action.title) \(diff.title)")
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
                        .disabled(isBusy)
                }
                if let remote {
                    Button("Move All to \(remote.hostName)") { remote.moveToHost(repo.changes(in: group)) }
                        .buttonStyle(.borderless)
                        .font(.caption)
                        .lineLimit(1)
                        .disabled(isBusy)
                        .help("Leave these changes only on \(remote.hostName)")
                }
                Button(action.allTitle) { action.run(on: repo.changes(in: group), model: model) }
                    .buttonStyle(.borderless)
                    .font(.caption)
                    .disabled(isBusy)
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
        let busy = model.remoteAction != nil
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
            .disabled(busy || model.isCommittingRemoteChanges || upstream.isEmpty)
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

/// The commit message field and the controls around it. The button's title and the line
/// beside it always say what pressing it will do (`GitCommit.plan`). ⌘Return commits.
public struct GitCommitBox<Model: GitChangesModel>: View {
    @ObservedObject var model: Model
    let repo: GitWorkspace
    var autoFocus: Bool
    var remoteChanges: GitRemoteChangesInfo?
    @FocusState private var isCommitFieldFocused: Bool
    @State private var pendingLocalCommitThenPush: Bool?

    public init(model: Model, repo: GitWorkspace, autoFocus: Bool = false, remoteChanges: GitRemoteChangesInfo? = nil) {
        self.model = model
        self.repo = repo
        self.autoFocus = autoFocus
        self.remoteChanges = remoteChanges
    }

    private struct AutoGenerateTrigger: Equatable {
        let contextKey: CommitSuggestionContextKey
        let remoteSuggestionKey: RemoteCommitSuggestionKey?
        let enabled: Bool
        let isBlank: Bool
    }

    /// One of the two commits offered when both sides have changes, with what it takes in.
    private func choice(_ title: String, help: String, isDisabled: Bool, detail: String, action: @escaping () -> Void) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Button(title, action: action)
                // On iPad, plain buttons in one List row all act on a tap anywhere in it.
                .buttonStyle(.bordered)
                .fixedSize()
                .disabled(isDisabled)
                .help(help)
            Text(detail)
                .font(.caption)
                .foregroundStyle(.paneSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var autoGenerateTrigger: AutoGenerateTrigger {
        AutoGenerateTrigger(
            contextKey: model.commitSuggestionContextKey(for: repo, options: model.commitOptions),
            remoteSuggestionKey: remoteChanges?.suggestionKey,
            enabled: model.autoGenerateCommitMessageEnabled,
            isBlank: GitCommit.isBlank(model.commitMessage)
        )
    }

    public var body: some View {
        let options = model.commitOptions
        let hasLocalChanges = !repo.status.changes.isEmpty
        let activeRemote = remoteChanges.flatMap { $0.fileCount > 0 ? $0 : nil }
        let targetsRemote = !hasLocalChanges && activeRemote != nil && repo.operation == nil && !options.amend
        // Each side then has its own button.
        let hostChoice = hasLocalChanges && repo.operation == nil && !options.amend ? activeRemote : nil
        let remoteIsBusy = remoteChanges?.isBusy == true
        let suggested = model.activeSuggestedCommitMessage
        let effectiveMessage = model.effectiveCommitMessage
        let plan = GitCommit.plan(message: effectiveMessage, status: repo.status, options: options,
                                  head: repo.head, operation: repo.operation)
        let effectiveBlocker = targetsRemote ? (GitCommit.isBlank(effectiveMessage) ? "Enter a commit message." : nil) : plan.blocker
        let buttonTitle = targetsRemote ? "Commit" : plan.buttonTitle
        let commitDisabled = effectiveBlocker != nil || model.isCommitting || remoteIsBusy
        let placeholder = suggested ?? (options.amend ? "Message for the amended commit" : "Commit message")
        let hasStaged = repo.status.changes.contains { $0.index != "." && $0.index != "?" }
        // A suggested message describes the local changes.
        let hostBlocker = hasStaged ? "Commit or unstage your staged changes first."
            : GitCommit.isBlank(model.commitMessage) ? "Enter a commit message." : nil
        let triggerCommit: (Bool) -> Void = { thenPush in
            if targetsRemote, let remote = activeRemote {
                remote.commit(effectiveMessage, thenPush)
            } else if hostChoice == nil, activeRemote != nil || remoteChanges?.isUnverified == true {
                pendingLocalCommitThenPush = thenPush
            } else {
                model.commit(thenPush: thenPush)
            }
        }
        VStack(alignment: .leading, spacing: 6) {
            ZStack(alignment: .topLeading) {
                if model.commitMessage.isEmpty {
                    Text(placeholder)
                        .foregroundStyle(PaneColors.placeholder)
                        .lineLimit(8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .allowsHitTesting(false)
                }
                TextField("", text: $model.commitMessage, axis: .vertical)
                    .textFieldStyle(.plain)
                    .lineLimit(1...8)
                    .focused($isCommitFieldFocused)
                    .accessibilityLabel("Commit message")
                    .accessibilityValue(model.commitMessage.isEmpty ? (suggested ?? "") : model.commitMessage)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .paneInputSurface(isFocused: isCommitFieldFocused, cornerRadius: 6)
            .contentShape(Rectangle())
            .onTapGesture { isCommitFieldFocused = true }
            GitCommitControlsLayout {
                Menu {
                    Picker("Include", selection: $model.commitOptions.scope) {
                        ForEach(CommitScope.allCases, id: \.self) { scope in
                            Text(scope.title).tag(scope)
                        }
                    }
                    .pickerStyle(.inline)
                } label: {
                    let scopeLabel = if targetsRemote, let remote = activeRemote {
                        "All from \(remote.hostName)"
                    } else if options.scope == .automatic {
                        "Automatic: \(plan.scope == .staged ? "Staged" : "All")"
                    } else {
                        options.scope.title
                    }
                    Text(scopeLabel)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                .borderlessMenu()
                .disabled(targetsRemote || remoteIsBusy)
                .help(targetsRemote
                      ? "Commits every change on \(activeRemote?.hostName ?? "the host") and brings the commit here"
                      : options.scope.help)
                .accessibilityLabel("What to commit")

                Toggle("Amend", isOn: Binding(get: { options.amend }, set: { model.setAmend($0) }))
                    .checkboxToggle()
                    .fixedSize()
                    .disabled(repo.head == nil || remoteIsBusy)
                    .help("Replace the last commit with this message and anything staged")

                HStack(spacing: 10) {
                    if model.canGenerateCommitMessages {
                        let canGenerateLocal = GitCommit.plan(message: "x", status: repo.status, options: options,
                                                              head: repo.head, operation: repo.operation).blocker == nil
                        let canGenerate = targetsRemote ? activeRemote?.suggestionKey != nil : canGenerateLocal
                        let isBusy = model.isGeneratingCommitMessage || model.isAutoGeneratingCommitMessage
                        Button {
                            model.generateCommitMessage()
                            if suggested != nil {
                                isCommitFieldFocused = true
                            }
                        } label: {
                            if isBusy {
                                ProgressView()
                                    .controlSize(.small)
                                    .scaleEffect(0.7)
                                    .frame(width: 16, height: 16)
                            } else {
                                Image(systemName: "sparkles")
                            }
                        }
                        .buttonStyle(.borderless)
                        .disabled(!canGenerate || model.isGeneratingCommitMessage || model.isCommitting || remoteIsBusy)
                        .help(isBusy ? "Generating commit message…"
                              : !canGenerate ? (targetsRemote && activeRemote?.isTruncated == true ? "Too many remote files to summarize" : "No changes to summarize")
                              : suggested != nil ? "Insert suggested commit message to edit"
                              : "Generate commit message with on-device model")
                        .accessibilityLabel("Generate commit message")
                        .accessibilityIdentifier("PreGenerateCommitMessageButton")
                    }
                    Menu {
                        Toggle("Sign Off", isOn: $model.commitOptions.signOff)
                        Toggle("Skip Hooks", isOn: $model.commitOptions.skipHooks)
                        Divider()
                        Button(hostChoice == nil ? buttonTitle + " & Push" : "Commit Local Changes & Push") { triggerCommit(true) }
                            .disabled(commitDisabled || repo.pushArguments == nil || model.remoteAction != nil)
                        if let hostChoice {
                            Button("Commit Host Changes & Push") { hostChoice.commit(model.commitMessage, true) }
                                .disabled(hostBlocker != nil || model.isCommitting || remoteIsBusy || repo.pushArguments == nil || model.remoteAction != nil)
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .borderlessMenu()
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .disabled(remoteIsBusy)
                    .help("Commit options")
                    .accessibilityLabel("Commit options")
                }
                .fixedSize()

                if hostChoice == nil {
                    Button(buttonTitle) { triggerCommit(false) }
                        .fixedSize()
                        .keyboardShortcut(model.commitShortcutEnabled ? KeyboardShortcut(.return, modifiers: .command) : nil)
                        .disabled(commitDisabled)
                        .help("\(buttonTitle) (⌘Return)")
                } else {
                    // The layout has four places. Both buttons are below, with their files.
                    Color.clear.frame(width: 0, height: 0)
                }
            }
            if let hostChoice {
                choice("Commit Local Changes", help: "Commit these files on this device (⌘Return)", isDisabled: commitDisabled,
                       detail: plan.blocker.flatMap { $0 == "Enter a commit message." ? nil : $0 }
                           ?? "\(plan.summary): \(CommitPlan.names(plan.files))") { triggerCommit(false) }
                    .keyboardShortcut(model.commitShortcutEnabled ? KeyboardShortcut(.return, modifiers: .command) : nil)
                choice("Commit Host Changes", help: "Commit these files on \(hostChoice.hostName), then bring the commit here",
                       isDisabled: hostBlocker != nil || model.isCommitting || remoteIsBusy,
                       detail: hasStaged ? hostBlocker ?? ""
                           : (hostChoice.fileCount == 1 ? "1 file" : "\(hostChoice.fileCount) files") + " on \(hostChoice.hostName): "
                               + CommitPlan.names(hostChoice.files, count: hostChoice.fileCount)
                               + (GitCommit.isBlank(model.commitMessage) && suggested != nil ? ". The suggested message is for local changes, so enter one." : "")) {
                    hostChoice.commit(model.commitMessage, false)
                }
            }
            let optionTags = [options.signOff ? "Signed off" : nil, options.skipHooks ? "Hooks skipped" : nil]
                .compactMap { $0 }
                .joined(separator: " · ")
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                if let activity = remoteChanges?.activity {
                    ProgressView().controlSize(.small)
                    Text(activity)
                    if let cancel = remoteChanges?.cancel {
                        Button("Cancel Commit") { cancel() }
                            .linkButton()
                            .foregroundStyle(.tint)
                            .help("Stop the commit and the hook it’s running")
                    }
                } else if targetsRemote, let remote = activeRemote {
                    let count = remote.fileCount == 1 ? "1 file" : "\(remote.fileCount) files"
                    let summary = "Commits \(count) on \(remote.hostName), then brings the commit here"
                    Text(optionTags.isEmpty ? summary : "\(summary) · \(optionTags)")
                        .fixedSize(horizontal: false, vertical: true)
                } else if let made = model.lastCommit, made.hash == repo.status.oid, !options.amend, repo.operation == nil {
                    Text((made.amended ? "Amended " : "Committed ") + String(made.hash.prefix(7)) + ".")
                    Button("Undo") { model.undoLastCommit() }
                        .linkButton()
                        .foregroundStyle(.tint)
                        .help("Move the branch back and keep the changes staged")
                    if !optionTags.isEmpty {
                        Text("· " + optionTags)
                    }
                } else {
                    let statusText: String? = hostChoice != nil ? nil : plan.blocker == "Enter a commit message." || plan.blocker == nil ? plan.summary : plan.blocker!
                    let remoteNote: String? = if hostChoice == nil, let remote = activeRemote, plan.blocker == nil || plan.blocker == "Enter a commit message." {
                        "\(remote.fileCount) remote \(remote.fileCount == 1 ? "change" : "changes") on \(remote.hostName) not included"
                    } else {
                        nil
                    }
                    let parts = [statusText, remoteNote, optionTags.isEmpty ? nil : optionTags].compactMap { $0 }
                    if !parts.isEmpty {
                        Text(parts.joined(separator: " · "))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .font(.caption)
            .foregroundStyle(.paneSecondary)
        }
        .padding(.vertical, 4)
        .alert(
            pendingLocalCommitThenPush == true
                ? "\(plan.buttonTitle) & Push Local Changes Only?"
                : "\(plan.buttonTitle) Local Changes Only?",
            isPresented: Binding(
                get: { pendingLocalCommitThenPush != nil },
                set: { if !$0 { pendingLocalCommitThenPush = nil } }
            )
        ) {
            if let thenPush = pendingLocalCommitThenPush {
                Button(thenPush ? "\(plan.buttonTitle) & Push Local Only" : "\(plan.buttonTitle) Local Only") {
                    model.commit(thenPush: thenPush)
                }
            }
            if let remote = remoteChanges {
                Button("Retrieve Changes…") {
                    remote.openRetrieve()
                }
            }
            Button("Cancel", role: .cancel) {}
                .keyboardShortcut(.defaultAction)
        } message: {
            if let remote = remoteChanges, remote.isUnverified {
                Text("Pre hasn’t verified changes on \(remote.hostName). This commit will include only local changes.")
            } else if let remote = activeRemote {
                let count = remote.fileCount == 1 ? "1 unretrieved changed file" : "\(remote.fileCount) unretrieved changed files"
                Text("\(remote.hostName) has \(count) that won’t be included.")
            }
        }
        .onAppear {
            model.scheduleAutoCommitMessageIfNeeded()
            if autoFocus {
                isCommitFieldFocused = true
            }
        }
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
private struct GitCommitControlsLayout: Layout {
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
