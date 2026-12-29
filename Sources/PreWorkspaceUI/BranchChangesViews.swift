import EditorCore
import SwiftUI

/// The branch of a host's worktree, as far as its commits are here, to compare instead of the current one.
public struct BranchChangesTarget: Equatable, Sendable {
    public let worktree: String
    public let branch: String
    public let host: String
    public let commit: String
    let baseBranch: String
    let baseCommit: String

    public init(worktree: String, branch: String, host: String, commit: String, baseBranch: String, baseCommit: String) {
        self.worktree = worktree
        self.branch = branch
        self.host = host
        self.commit = commit
        self.baseBranch = baseBranch
        self.baseCommit = baseCommit
    }

    /// The branch it started from, or its first commit once that branch is gone here.
    public func base(in refs: [String]) -> String {
        let ref = "refs/heads/" + baseBranch
        return refs.contains(ref) ? ref : baseCommit
    }
}

/// What Branch Changes reads from its window. `revision` changes with every Git refresh.
public struct BranchChangesContext {
    let git: GitWorkspace?
    let service: (any GitService)?
    let revision: Int
    /// The current branch's pull request base, where the app knows it.
    let pullRequestBase: String?
    /// `workspace.defaultBranch`, when set.
    let defaultBranch: String?
    /// Looks up a host worktree's branch.
    let targets: (String) -> BranchChangesTarget?
    /// The worktree compared, or nil for the current branch.
    private(set) var worktree: String?
    public private(set) var target: BranchChangesTarget?

    public init(git: GitWorkspace?, service: (any GitService)?, revision: Int,
                pullRequestBase: String? = nil, defaultBranch: String?, targets: @escaping (String) -> BranchChangesTarget? = { _ in nil }) {
        self.git = git
        self.service = service
        self.revision = revision
        self.pullRequestBase = pullRequestBase
        self.defaultBranch = defaultBranch
        self.targets = targets
    }

    /// The same window, for the branch of a host's worktree.
    public func showing(_ worktree: String?) -> BranchChangesContext {
        var context = self
        (context.worktree, context.target) = (worktree, worktree.flatMap(targets))
        return context
    }

    /// The branch whose commits are compared.
    public var branch: String { target?.branch ?? git?.status.branch ?? "" }
    /// What Git calls it: a returned commit, or HEAD.
    public var tip: String { target?.commit ?? "HEAD" }

    var key: String { [String(revision), pullRequestBase ?? "", defaultBranch ?? "", target?.commit ?? ""].joined(separator: "\n") }
}

/// Branch Changes in the Changes pane: the current branch's committed work against a base.
@MainActor
public final class BranchChangesState: ObservableObject {
    public struct Snapshot: Equatable {
        public let key: String
        public let base: String
        public let files: [GitBranchDiff.File]
        public let stats: [String: GitLineStat]
        public let commitCount: Int
    }

    /// Bases the person picked, by branch; a branch without one uses `automaticBase`.
    @Published public var chosenBases: [String: String] = [:]
    @Published public private(set) var refs: [String] = []
    @Published public private(set) var automaticBase: String?
    @Published public private(set) var automaticSource: GitBranchDiff.Source?
    @Published public private(set) var snapshot: Snapshot?
    @Published public private(set) var error: String?
    @Published public private(set) var isLoading = false

    /// The host worktree Branch Changes shows, or nil for the current branch.
    @Published public var worktree: String?
    private var others: [String: BranchChangesState] = [:]

    public init() {}

    /// A worktree's branch has a comparison of its own, as its files can be open beside the current branch's.
    public func state(for worktree: String?) -> BranchChangesState {
        guard let worktree else { return self }
        if let state = others[worktree] { return state }
        let state = BranchChangesState()
        others[worktree] = state
        return state
    }

    /// Forgets the chosen bases and the last comparison, for another project in the same window.
    public func reset() {
        chosenBases = [:]
        refs = []
        automaticBase = nil
        automaticSource = nil
        snapshot = nil
        error = nil
        worktree = nil
        others = [:]
    }

    /// The base in use for `branch`: the chosen one while it still exists, else the automatic one.
    public func base(for branch: String) -> String? {
        if let chosen = chosenBases[branch], refs.contains(chosen) { return chosen }
        return automaticBase
    }

    /// Re-reads the refs, the base and the branch's files. Skips the diff when HEAD and the base
    /// haven't moved since the last read.
    public func refresh(_ context: BranchChangesContext) async {
        guard let git = context.git else { return }
        let root = git.root, status = git.status, target = context.target
        if context.worktree != nil, target == nil {
            snapshot = nil
            error = Self.unavailable
            return
        }
        guard target != nil || status.oid != "(initial)", !status.oid.isEmpty else {
            snapshot = nil
            error = nil
            refs = []
            automaticBase = nil
            return
        }
        guard let service = context.service else { return }
        isLoading = true
        defer { isLoading = false }
        let oid = target?.commit ?? status.oid
        let current = context.branch == "(detached)" ? nil : "refs/heads/" + context.branch
        let branchRefs = ((try? await service.branchRefs()) ?? []).filter { $0.name != current }
        let refs = branchRefs.map(\.name)
        let remote = GitHubRepository.selectedRemote(upstream: status.upstream, remotes: git.remotes)
        var remoteHead: String?
        if let remote, target == nil { remoteHead = try? await service.remoteHead(remote) }
        let automatic = target.map { (ref: $0.base(in: refs), source: GitBranchDiff.Source.startingBranch) } ?? GitBranchDiff.automaticBase(pullRequestBase: context.pullRequestBase,
                                                    configuredDefaultBranch: context.defaultBranch,
                                                    remote: remote, remoteHead: remoteHead, refs: refs)
        guard !Task.isCancelled else { return }
        self.refs = refs
        automaticBase = automatic?.ref
        automaticSource = automatic?.source
        guard let base = base(for: context.branch) else {
            snapshot = nil
            error = nil
            return
        }
        // Committed changes can't differ while HEAD and the base stay put.
        let baseCommit = branchRefs.first { $0.name == base }?.commit ?? ""
        guard [root.path, oid, base, baseCommit].joined(separator: "\n") != snapshot?.key else { return }
        do {
            let comparison = try await service.compareBranch(base: base, branch: context.tip)
            guard !Task.isCancelled else { return }
            error = nil
            let next = Snapshot(key: [root.path, oid, base, comparison.baseCommit].joined(separator: "\n"),
                                base: base, files: comparison.files, stats: comparison.stats,
                                commitCount: comparison.commitCount)
            snapshot = next
        } catch {
            guard !Task.isCancelled else { return }
            snapshot = nil
            self.error = error.localizedDescription
        }
    }

    /// What one file's Branch Changes pane shows: its combined patch, or a sentence saying why
    /// there is none. Resolves the base again first, so it's right after a branch switch or a new
    /// pull request even while Changes is closed. Nil when cancelled.
    public func patchText(for path: String, _ context: BranchChangesContext) async -> String? {
        await refresh(context)
        guard !Task.isCancelled else { return nil }
        if context.worktree != nil, context.target == nil { return Self.unavailable }
        guard let service = context.service, let base = base(for: context.branch) else {
            return "Choose a base branch in Changes › Branch Changes."
        }
        let file = snapshot?.files.first { $0.path == path } ?? GitBranchDiff.File(path: path, status: "M")
        let text: String
        do {
            let data = try await service.displayPatch(.branch(file.path, original: file.original, base: base, branch: context.tip))
            text = if data.isEmpty {
                "No committed changes to this file since \(GitBranchDiff.displayName(base))."
            } else if data.count > 512_000 {
                String(decoding: data.prefix(512_000), as: UTF8.self) + "\n… Preview limited to 512 KB."
            } else {
                String(decoding: data, as: UTF8.self)
            }
        } catch { text = error.localizedDescription }
        return Task.isCancelled ? nil : text
    }

    /// What a file's patch depends on; it reloads when any of these change.
    public func patchKey(_ context: BranchChangesContext) -> String {
        [context.key, base(for: context.branch) ?? "", snapshot?.key ?? ""].joined(separator: "\n")
    }
}

extension BranchChangesState {
    static let unavailable = "This worktree was deleted, or its commits aren’t on this device yet."
}

/// The Branch Changes list beside Working Changes: the current branch, or the host worktree's branch
/// opened from its section.
/// Opening a row and its context menu are the platform's (`open`, `rowMenu`).
public struct BranchChangesList<RowMenu: View>: View {
    @ObservedObject var state: BranchChangesState
    let repo: GitWorkspace
    let context: BranchChangesContext
    let open: (SmartEntry) -> Void
    let rowMenu: (SmartEntry, GitBranchDiff.File) -> RowMenu
    let compactRowMenu: (@MainActor (SmartEntry, GitBranchDiff.File) -> [ContextMenuItem])?

    public init(state: BranchChangesState, repo: GitWorkspace, context: BranchChangesContext,
                open: @escaping (SmartEntry) -> Void,
                @ViewBuilder rowMenu: @escaping (SmartEntry, GitBranchDiff.File) -> RowMenu) {
        self.state = state
        self.repo = repo
        self.context = context
        self.open = open
        self.rowMenu = rowMenu
        self.compactRowMenu = nil
    }

    public init(state: BranchChangesState, repo: GitWorkspace, context: BranchChangesContext,
                open: @escaping (SmartEntry) -> Void,
                @ContextMenuItemsBuilder compactRowMenu: @escaping @MainActor (SmartEntry, GitBranchDiff.File) -> [ContextMenuItem])
    where RowMenu == EmptyView {
        self.state = state
        self.repo = repo
        self.context = context
        self.open = open
        self.rowMenu = { _, _ in EmptyView() }
        self.compactRowMenu = compactRowMenu
    }

    public var body: some View {
        // One that was deleted gives way to the current branch.
        let shown = state.worktree.flatMap { context.targets($0)?.worktree }
        BranchComparisonList(state: state.state(for: shown), repo: repo, context: context.showing(shown), open: open, rowMenu: rowMenu,
                             compactRowMenu: compactRowMenu, showCurrent: { state.worktree = nil })
            .id(shown)
    }
}

private struct BranchComparisonList<RowMenu: View>: View {
    @ObservedObject var state: BranchChangesState
    let repo: GitWorkspace
    let context: BranchChangesContext
    let open: (SmartEntry) -> Void
    let rowMenu: (SmartEntry, GitBranchDiff.File) -> RowMenu
    let compactRowMenu: (@MainActor (SmartEntry, GitBranchDiff.File) -> [ContextMenuItem])?
    let showCurrent: () -> Void

    var body: some View {
        let branch = context.branch
        let base = state.base(for: branch)
        List {
            Group {
                if let target = context.target {
                    HStack(spacing: 6) {
                        Label("\(target.branch) · \(target.host)", systemImage: "arrow.triangle.branch").lineLimit(1).truncationMode(.middle)
                        Spacer(minLength: 8)
                        Button("Show Current Branch", action: showCurrent).buttonStyle(.borderless)
                    }
                }
                HStack(spacing: 6) {
                    Text("Compared with").foregroundStyle(.paneSecondary)
                    basePicker(branch: branch, base: base)
                    Spacer(minLength: 8)
                    if state.isLoading { ProgressView().controlSize(.small) }
                }
                if let error = state.error {
                    Label(error, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.red)
                        .popupSafeTextSelection()
                } else if context.target == nil, repo.status.oid == "(initial)" {
                    Text("No commits yet.").foregroundStyle(.paneSecondary)
                } else if base == nil {
                    Text("Choose a branch to compare with.").foregroundStyle(.paneSecondary)
                } else if let snapshot = state.snapshot, snapshot.base == base {
                    if snapshot.files.isEmpty {
                        Text("No committed changes since \(GitBranchDiff.displayName(snapshot.base)).")
                            .foregroundStyle(.paneSecondary)
                    } else {
                        Section {
                            ForEach(snapshot.files) { file in row(file, stat: snapshot.stats[file.path]) }
                        } header: {
                            HStack(spacing: 6) {
                                Text(snapshot.commitCount == 1 ? "1 commit" : "\(snapshot.commitCount) commits")
                                Text(snapshot.files.count == 1 ? "1 file" : "\(snapshot.files.count) files")
                                    .foregroundStyle(.paneSecondary)
                                let total = GitLineStat.total(of: snapshot.stats.values)
                                if total.isNonZero { GitLineStatLabel(stat: total) }
                            }
                        }
                    }
                }
            }
            .listRowBackground(Color.clear)
        }
        #if os(iOS)
        .listStyle(.plain)
        #endif
        .scrollContentBackground(.hidden)
        .task(id: refreshKey) { await state.refresh(context) }
    }

    /// Re-reads after every Git refresh, a new pull request base, a default branch setting change, or another chosen base.
    private var refreshKey: String {
        [context.key, state.chosenBases[context.branch] ?? ""].joined(separator: "\n")
    }

    private func basePicker(branch: String, base: String?) -> some View {
        let local = state.refs.filter { $0.hasPrefix("refs/heads/") }
        let remote = state.refs.filter { $0.hasPrefix("refs/remotes/") }
        let chosen = state.chosenBases[branch].flatMap { state.refs.contains($0) ? $0 : nil }
        return Menu {
            if let automatic = state.automaticBase {
                let reason = switch state.automaticSource {
                case .pullRequest: "Pull Request Base"
                case .startingBranch: "Started From"
                default: "Default Branch"
                }
                Toggle("\(reason) (\(GitBranchDiff.displayName(automatic)))", isOn: Binding(
                    get: { chosen == nil },
                    set: { _ in state.chosenBases[branch] = nil }))
                Divider()
            }
            if !local.isEmpty {
                Section("Local Branches") { refToggles(local, branch: branch, chosen: chosen) }
            }
            if !remote.isEmpty {
                Section("Remote Branches") { refToggles(remote, branch: branch, chosen: chosen) }
            }
        } label: {
            Text(base.map(GitBranchDiff.displayName) ?? "Choose Base")
        }
        .borderlessMenu()
        .fixedSize()
        .help("The branch whose merge base the branch's commits are compared with")
        .accessibilityLabel("Base branch")
    }

    private func refToggles(_ refs: [String], branch: String, chosen: String?) -> some View {
        ForEach(refs, id: \.self) { ref in
            Toggle(GitBranchDiff.displayName(ref), isOn: Binding(
                get: { chosen == ref },
                set: { _ in state.chosenBases[branch] = ref }))
        }
    }

    private func row(_ file: GitBranchDiff.File, stat: GitLineStat?) -> some View {
        let entry = SmartEntry.branchDiff(path: file.path, worktree: context.worktree)
        return HStack {
            Button { open(entry) } label: {
                HStack(spacing: 6) {
                    GitStatusLabel(code: String(file.status), compact: true)
                    Text(file.path).lineLimit(1).truncationMode(.middle)
                    if let original = file.original {
                        Text("from \(original)")
                            .font(.caption)
                            .foregroundStyle(.paneSecondary)
                            .lineLimit(1).truncationMode(.middle)
                    }
                }
            }
            Spacer(minLength: 8)
            if let stat, stat.isNonZero { GitLineStatLabel(stat: stat) }
        }
        .modifier(PlatformRowMenu(swiftUIMenu: { rowMenu(entry, file) },
                                  compactMenu: compactRowMenu.map { builder in { builder(entry, file) } }))
    }
}

/// The line above a file's Branch Changes diff, naming the base it's compared with.
public struct BranchDiffCaption: View {
    let base: String?
    let target: BranchChangesTarget?

    public init(base: String?, context: BranchChangesContext) {
        self.base = base
        target = context.target
    }

    public var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "arrow.triangle.branch").foregroundStyle(.paneSecondary)
            Text(base.map { "Committed on \(target.map { "\($0.branch) · \($0.host)" } ?? "this branch") since \(GitBranchDiff.displayName($0))" } ?? "No base branch")
                .font(.caption)
                .foregroundStyle(.paneSecondary)
                .lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 5)
    }
}
