import EditorCore
import SwiftUI

/// What the shared Changes views read and do. The Mac window model adopts it with host Git;
/// the iPad adopts it with embedded Git (plan step 12). Every write goes through the window's
/// `GitService`, so the views never build Git commands themselves.
@MainActor
public protocol GitChangesModel: ObservableObject {
    var area: MainAreaState { get }
    var commitMessage: String { get set }
    var commitOptions: CommitOptions { get set }
    var gitActionError: String? { get set }
    /// The remote command running now ("Fetching…"); one runs at a time.
    var remoteAction: String? { get }
    /// The branch being checked out, until the window has read it.
    var switchingBranch: String? { get set }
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
    /// The `workspace.defaultBranch` setting, or nil to detect it.
    var configuredDefaultBranch: String? { get }
    /// The selected host’s last branch comparison and uncommitted changes.
    var mergeHostStatus: GitMergeHostStatus? { get }
    /// Switches to `target` and merges the current branch into it. Returns once the window has read the result, or nil when it
    /// stopped and the person knows why.
    func performMerge(into target: String) async throws -> BranchMerge?
    /// Merges `base` into the current branch, then moves `base` forward to the result. The current branch stays checked out.
    func performSyncAndMerge(_ base: String) async throws -> BranchMerge?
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
    var pendingBaseUpdate: String? {
        guard let git, git.operation == nil, let relation = git.baseRelation, !relation.hasBase,
              relation.base == git.baseBranch(configuredDefault: configuredDefaultBranch) else { return nil }
        return relation.base
    }

    var pendingBaseUpdateTitle: String? { pendingBaseUpdate.map { "Update from “\($0)”" } }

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

    func mergeCurrentBranch(into target: String) {
        guard let git, canMergeCurrentBranch, let source = git.checkedOutBranch, source != target, !git.isCheckedOutElsewhere(target) else { return }
        let merge = BranchMerge(source: source, target: target)
        branchMerge = merge
        switchingBranch = target
        gitActionError = nil
        Task {
            defer { switchingBranch = nil }
            do {
                let result = try await performMerge(into: target)
                if branchMerge == merge { branchMerge = result }
            } catch {
                if branchMerge == merge { branchMerge = nil }
                gitActionError = "Couldn’t merge into “\(target)”. \(error.localizedDescription)"
            }
        }
    }

    func syncAndMerge(_ base: String) {
        guard let git, canMergeCurrentBranch, let source = git.checkedOutBranch, source != base else { return }
        let merge = BranchMerge(source: source, target: base, staysOnSource: true)
        branchMerge = merge
        gitActionError = nil
        Task {
            do {
                let result = try await performSyncAndMerge(base)
                if branchMerge == merge { branchMerge = result }
            } catch {
                if branchMerge == merge { branchMerge = nil }
                gitActionError = "Couldn’t merge into “\(base)”. \(error.localizedDescription)"
            }
        }
    }

    var canMergeCurrentBranch: Bool {
        git?.operation == nil && branchMerge?.phase != .running && !isCommitting && remoteAction == nil && switchingBranch == nil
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

/// Bringing the base branch in and merging the current branch into others, for a branch menu.
struct BranchMergeItems: View {
    let repo: GitWorkspace
    let configuredDefaultBranch: String?
    let mergeHostStatus: GitMergeHostStatus?
    let update: (_ base: String) -> Void
    let sync: (_ base: String) -> Void
    let merge: (_ target: String) -> Void

    var body: some View {
        if let source = repo.checkedOutBranch, repo.operation == nil {
            let base = repo.baseBranch(configuredDefault: configuredDefaultBranch)
            if let base {
                let relation = mergeHostStatus?.mayHaveNewCommits == true ? nil : repo.baseRelation.flatMap { $0.base == base ? $0 : nil }
                item("Update from “\(base)”", disabledReason: relation?.hasBase == true ? "Up to date" : nil) { update(base) }
                    .help("Merge the latest commits of “\(base)” on this device into “\(source)”")
                item("Sync “\(base)” and Merge", disabledReason: syncDisabledReason(relation)) { sync(base) }
                    .help("Merge the latest commits of “\(base)” on this device into “\(source)”, then merge “\(source)” into “\(base)”. You stay on “\(source)”")
            }
            let first = base ?? repo.defaultBranch(configured: configuredDefaultBranch), others = repo.branches.filter { $0 != source }
            if !others.isEmpty {
                Menu("Merge into") {
                    ForEach(others.filter { $0 == first } + others.filter { $0 != first }, id: \.self) { name in
                        let isElsewhere = repo.isCheckedOutElsewhere(name)
                        Button(isElsewhere ? "\(name) (open in another worktree)" : name) { merge(name) }
                            .disabled(isElsewhere)
                    }
                }
                .help("Switch to another branch and merge “\(source)” into it")
            }
        }
    }

    private func syncDisabledReason(_ relation: GitBaseRelation?) -> String? {
        if !repo.status.changes.isEmpty { return "Uncommitted changes on this device" }
        if mergeHostStatus?.hasUncommittedChanges == true { return "Uncommitted changes on the host" }
        return relation?.isInBase == true ? "Up to date" : nil
    }

    /// A menu shows the second text as a subtitle.
    private func item(_ title: String, disabledReason: String?, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
            if let disabledReason { Text(disabledReason) }
        }
        .disabled(disabledReason != nil)
    }
}

/// The repository controls stay above both the working tree and the branch comparison.
struct GitRepositoryBar<Model: GitChangesModel>: View {
    @ObservedObject var model: Model
    let repo: GitWorkspace

    var body: some View {
        ViewThatFits(in: .horizontal) {
            controls.labelStyle(.titleAndIcon)
            controls.labelStyle(.iconOnly)
        }
        .disabled(model.branchMerge?.phase == .running)
    }

    private var controls: some View {
        HStack(spacing: 12) {
            branchMenu.labelStyle(.titleAndIcon)
            Spacer(minLength: 0)
            GitRemoteButtons(model: model, repo: repo)
                .fixedSize()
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
            BranchMergeItems(repo: repo, configuredDefaultBranch: model.configuredDefaultBranch, mergeHostStatus: model.mergeHostStatus,
                             update: { model.mergeBranch($0) }, sync: { model.syncAndMerge($0) },
                             merge: { model.mergeCurrentBranch(into: $0) })
                .disabled(!model.canMergeCurrentBranch)
            if repo.operation == nil, !otherBranches.isEmpty { mergeMenu }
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
        .fontWeight(.semibold)
        .help("Switch, create, merge, cherry-pick or delete a branch")
    }

    private var otherBranches: [String] { repo.branches.filter { $0 != repo.status.branch } }

    private var mergeMenu: some View {
        Menu {
            Section("Merge into “\(repo.status.branch)”") {
                ForEach(otherBranches, id: \.self) { name in
                    Button(name) { model.mergeBranch(name) }
                }
            }
        } label: { Text("Merge from") }
        .disabled(model.isCommitting || model.remoteAction != nil || model.switchingBranch != nil)
    }
}

public enum HostChangesPlacement { case inline, list, footer }

public extension EnvironmentValues {
    @Entry var hostChangesPlacement: HostChangesPlacement = .inline
}

/// Working Changes keeps the commit destination visible as the files scroll.
public struct GitWorkingChangesList<Model: GitChangesModel, Banner: View, RemoteSection: View, RowMenu: View>: View {
    @ObservedObject var model: Model
    let repo: GitWorkspace
    /// Names the files here, once a host's sections can follow them.
    let showsLocalHeader: Bool
    /// Nil when commits are made here, also while a merge, rebase or cherry-pick here has to be finished.
    let commitHost: GitCommitHost?
    let banner: Banner
    let remoteSection: RemoteSection
    let rowMenu: (SmartEntry, GitChange?, String) -> RowMenu
    let compactRowMenu: (@MainActor (SmartEntry, GitChange?, String) -> [ContextMenuItem])?

    public init(model: Model, repo: GitWorkspace, showsLocalHeader: Bool = false, commitHost: GitCommitHost? = nil,
                @ViewBuilder banner: () -> Banner,
                @ViewBuilder remoteSection: () -> RemoteSection,
                @ViewBuilder rowMenu: @escaping (SmartEntry, GitChange?, String) -> RowMenu) {
        self.model = model
        self.repo = repo
        self.showsLocalHeader = showsLocalHeader
        self.commitHost = repo.operation == nil ? commitHost : nil
        self.banner = banner()
        self.remoteSection = remoteSection()
        self.rowMenu = rowMenu
        self.compactRowMenu = nil
    }

    public init(model: Model, repo: GitWorkspace, showsLocalHeader: Bool = false, commitHost: GitCommitHost? = nil,
                @ViewBuilder banner: () -> Banner,
                @ViewBuilder remoteSection: () -> RemoteSection,
                @ContextMenuItemsBuilder compactRowMenu: @escaping @MainActor (SmartEntry, GitChange?, String) -> [ContextMenuItem])
    where RowMenu == EmptyView {
        self.model = model
        self.repo = repo
        self.showsLocalHeader = showsLocalHeader
        self.commitHost = repo.operation == nil ? commitHost : nil
        self.banner = banner()
        self.remoteSection = remoteSection()
        self.rowMenu = { _, _, _ in EmptyView() }
        self.compactRowMenu = compactRowMenu
    }

    @Environment(\.openGitEntries) private var openEntries
    @Environment(\.collapsedGitGroups) private var collapsed
    @State private var footerHeight: CGFloat = 0

    public var body: some View {
        GeometryReader { geometry in
            VStack(spacing: 0) {
                files
                // Keep the list usable even above the keyboard or in a short history split.
                ScrollView {
                    VStack(spacing: 0) {
                        if commitHost != nil {
                            remoteSection.environment(\.hostChangesPlacement, .footer)
                        } else if repo.offersCommit(model.commitOptions) {
                            GitCommitBox(model: model, repo: repo).commitFooter()
                        }
                    }
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { footerHeight = $0 }
                }
                .scrollBounceBehavior(.basedOnSize)
                .frame(height: min(footerHeight, geometry.size.height * 0.55))
            }
        }
    }

    private var files: some View {
        List {
            if let merge = model.branchMerge, repo.operation == nil {
                mergeFeedback(merge).listRowBackground(Color.clear)
            }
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
            if commitHost != nil { remoteSection.environment(\.hostChangesPlacement, .list) }
            if let commitHost {
                if !repo.status.changes.isEmpty { deviceHeader(commitHost) }
            } else {
                if showsLocalHeader { Text("Local").font(.headline).listRowBackground(Color.clear) }
                localStatus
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

    @ViewBuilder private var localStatus: some View {
        if !repo.offersCommit(model.commitOptions), model.lastCommit?.hash == repo.status.oid, repo.operation == nil {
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

    @ViewBuilder private func mergeFeedback(_ merge: BranchMerge) -> some View {
        switch merge.phase {
        case .needsCommit:
            VStack(alignment: .leading, spacing: 6) {
                Text("Waiting for the merge commit…")
                if let note = merge.note { Text(note).foregroundStyle(.paneSecondary) }
            }
        case .running:
            HStack {
                ProgressView().controlSize(.small)
                Text("Merging “\(merge.source)” into “\(merge.target)”…")
            }
        case .finished(_, let alreadyUpToDate):
            VStack(alignment: .leading, spacing: 6) {
                Label((!alreadyUpToDate ? "Merged “\(merge.source)” into “\(merge.target)”"
                       : "“\(merge.target)” already includes “\(merge.source)”") + ".",
                      systemImage: "checkmark.circle")
                if let note = merge.note { Text(note).foregroundStyle(.paneSecondary) }
                HStack {
                    // Its base was brought in to update the branch, not to finish with it.
                    if !merge.staysOnSource, merge.source != repo.baseBranch(configuredDefault: model.configuredDefaultBranch),
                       merge.source != repo.defaultBranch(configured: model.configuredDefaultBranch) { Button("Delete Branch…") { model.deleteBranch(merge.source) } }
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
        let isCollapsed = collapsed.wrappedValue.contains(group)
        return Section {
            if !isCollapsed {
                ForEach(entries) { diff in
                    fileRow(diff, group: group, action: action)
                }
            }
        } header: {
            HStack(spacing: 6) {
                Button {
                    if isCollapsed { collapsed.wrappedValue.remove(group) }
                    else { collapsed.wrappedValue.insert(group) }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: isCollapsed ? "chevron.forward" : "chevron.down")
                            .font(.caption2.bold()).frame(width: 11)
                        Text(group).fontWeight(.semibold)
                        Text(entries.count, format: .number)
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.paneSecondary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityValue(isCollapsed ? "Collapsed" : "Expanded")
                Spacer(minLength: 0)
                if let total = repo.totalLineStat(for: group) {
                    GitLineStatLabel(stat: total)
                }
                if commitHost == nil || action == .unstage {
                    Button(action.allTitle) { action.run(on: repo.changes(in: group), model: model) }
                        .buttonStyle(.borderless)
                        .font(.caption)
                }
                if GitFileCommand.available(in: group, canTrashUntracked: repo.canTrashUntracked).contains(.discard) {
                    Menu {
                        Button("Discard All…", role: .destructive) { model.discard(repo.changes(in: group)) }
                    } label: { Image(systemName: "ellipsis.circle") }
                    .borderlessMenu().menuIndicator(.hidden).fixedSize()
                    .accessibilityLabel("More actions for \(group)")
                }
            }
            .textCase(nil)
            .padding(.vertical, 3)
        }
    }

    private func fileRow(_ diff: SmartEntry, group: String, action: GitIndexAction) -> some View {
        let change = repo.status.changes.first { $0.path == diff.title }
        return HStack(spacing: 8) {
            Button { model.showChanges(diff, of: change, group: group) } label: {
                HStack(spacing: 6) {
                    GitStatusLabel(code: repo.code(for: diff), compact: true)
                    GitFileName(diff.title)
                    Spacer(minLength: 0)
                    if let stat = repo.lineStat(for: diff), stat.isNonZero {
                        GitLineStatLabel(stat: stat, aligned: true)
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 24, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(diff.title)
            if let change {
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
        .listRowSeparator(.hidden)
        .listRowBackground(openEntries.contains(diff.id) ? Color.accentColor.opacity(0.12) : Color.clear)
    }
}

/// Favor the filename when a long directory competes for space.
public struct GitFileName: View {
    let path: String

    public init(_ path: String) { self.path = path }

    public var body: some View {
        HStack(spacing: 6) {
            if let slash = path.lastIndex(of: "/") {
                Text(verbatim: String(path[path.index(after: slash)...])).layoutPriority(1)
                Text(verbatim: String(path[..<slash]))
                    .font(.caption).foregroundStyle(.paneSecondary)
            } else {
                Text(verbatim: path)
            }
        }
        .lineLimit(1).truncationMode(.middle)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(path)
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
                Label("Fetch", systemImage: "arrow.triangle.2.circlepath")
            }
            .disabled(busy || repo.remotes.isEmpty)
            .help(repo.remotes.isEmpty ? "No remotes to fetch from" : "Fetch from all remotes")
            .accessibilityLabel("Fetch")
            Button { model.pull() } label: {
                count("Pull", repo.status.behind, systemImage: "arrow.down")
            }
            .disabled(busy || upstream.isEmpty)
            .help(upstream.isEmpty ? "This branch has no upstream to pull from"
                  : "Pull from \(upstream)" + (repo.status.behind > 0 ? " (\(repo.status.behind) behind)" : ""))
            .accessibilityLabel("Pull")
            .accessibilityValue("\(repo.status.behind) behind")
            Button { model.push() } label: {
                count("Push", repo.status.ahead, systemImage: "arrow.up")
            }
            .disabled(busy || repo.pushArguments == nil)
            .help(repo.pushTarget.map { upstream.isEmpty ? "Publish this branch to \($0)" : "Push to \($0)"
                    + (repo.status.ahead > 0 ? " (\(repo.status.ahead) ahead)" : "") }
                  ?? (repo.remotes.isEmpty ? "No remote to push to" : "Choose a remote: none is named origin"))
            .accessibilityLabel("Push")
            .accessibilityValue("\(repo.status.ahead) ahead")
        }
        .buttonStyle(.borderless)
    }

    private func count(_ title: String, _ n: Int, systemImage: String) -> some View {
        HStack(spacing: 2) {
            Label(title, systemImage: systemImage)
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
                Text(options.scope == .automatic ? "Automatic · \(plan.scope == .staged ? "Staged" : "Tracked")" : options.scope.title)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .borderlessMenu()
            .help(options.scope.help)
            .accessibilityLabel("What to commit")
        } options: {
            Toggle("Amend Last Commit", isOn: Binding(get: { options.amend }, set: { model.setAmend($0) }))
                .disabled(repo.head == nil)
                .help("Replace the last commit with this message and anything staged")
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

    let aligned: Bool

    public init(stat: GitLineStat, aligned: Bool = false) {
        self.stat = stat
        self.aligned = aligned
    }

    public var body: some View {
        HStack(spacing: 4) {
            if aligned || stat.added > 0 {
                Text(stat.added > 0 ? "+\(stat.added)" : "").foregroundStyle(GitToneColors.added)
                    .frame(minWidth: aligned ? 34 : nil, alignment: .trailing)
            }
            if aligned || stat.removed > 0 {
                Text(stat.removed > 0 ? "−\(stat.removed)" : "").foregroundStyle(GitToneColors.removed)
                    .frame(minWidth: aligned ? 34 : nil, alignment: .trailing)
            }
        }
        .font(.caption.monospacedDigit())
        .fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(stat.added) added, \(stat.removed) removed")
    }
}

/// Mac control styles the Changes views use, with the platform default on iPad.
extension View {
    public func commitFooter() -> some View {
        padding(.horizontal, 12).padding(.vertical, 5)
            .overlay(alignment: .top) { Divider() }
    }

    @ViewBuilder func borderlessMenu() -> some View {
        #if os(macOS)
        menuStyle(.borderlessButton)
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
