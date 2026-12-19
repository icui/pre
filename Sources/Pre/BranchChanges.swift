import AppKit
import EditorCore
import PreWorkspaceUI
import SwiftUI

extension SmartEntry {
    static let branchDiffPrefix = "git-branch-diff/"
    static let branchDiffDetail = "Branch Changes"

    /// One file's committed changes on the current branch against the Branch Changes base.
    static func branchDiff(path: String) -> SmartEntry {
        SmartEntry(id: branchDiffPrefix + path, kind: .diff, title: path, detail: branchDiffDetail)
    }
}

/// Branch Changes in the Changes pane: the current branch's committed work against a base.
@MainActor
final class BranchChangesState: ObservableObject {
    struct Snapshot: Equatable {
        let key: String
        let base: String
        let files: [GitBranchDiff.File]
        let stats: [String: GitLineStat]
        let commitCount: Int
    }

    /// Bases the person picked, by branch; a branch without one uses `automaticBase`.
    @Published var chosenBases: [String: String] = [:]
    @Published private(set) var refs: [String] = []
    @Published private(set) var automaticBase: String?
    @Published private(set) var automaticSource: GitBranchDiff.Source?
    @Published private(set) var snapshot: Snapshot?
    @Published private(set) var error: String?
    @Published private(set) var isLoading = false

    /// The base in use for `branch`: the chosen one while it still exists, else the automatic one.
    func base(for branch: String) -> String? {
        if let chosen = chosenBases[branch], refs.contains(chosen) { return chosen }
        return automaticBase
    }

    /// Re-reads the refs, the base and the branch's files. Skips the diff when HEAD and the base
    /// haven't moved since the last read.
    func refresh(in window: WorkspaceWindowModel) async {
        guard let git = window.git else { return }
        let root = git.root, status = git.status
        guard status.oid != "(initial)", !status.oid.isEmpty else {
            snapshot = nil
            error = nil
            refs = []
            automaticBase = nil
            return
        }
        isLoading = true
        defer { isLoading = false }
        let refOutput = await window.gitCommand(GitBranchDiff.refArguments, at: root)
        let current = status.branch == "(detached)" ? nil : "refs/heads/" + status.branch
        let refs = GitBranchDiff.refs(refOutput.stdout).filter { $0 != current }
        let remote = GitHubRepository.selectedRemote(upstream: status.upstream, remotes: git.remotes)
        var remoteHead: String?
        if let remote {
            remoteHead = await window.gitCommand(["symbolic-ref", "-q", "refs/remotes/\(remote)/HEAD"], at: root).stdoutText
        }
        let pullRequestBase = window.gitHub.branch == status.branch ? window.gitHub.pullRequest?.baseRefName : nil
        let automatic = GitBranchDiff.automaticBase(pullRequestBase: pullRequestBase,
                                                    configuredDefaultBranch: window.configuredDefaultBranch,
                                                    remote: remote, remoteHead: remoteHead, refs: refs)
        guard !Task.isCancelled else { return }
        self.refs = refs
        automaticBase = automatic?.ref
        automaticSource = automatic?.source
        guard let base = base(for: status.branch) else {
            snapshot = nil
            error = nil
            return
        }
        let baseCommit = await window.gitCommand(["rev-parse", "--verify", "-q", base + "^{commit}"], at: root).stdoutText
        let key = [root.path, status.oid, base, baseCommit].joined(separator: "\n")
        guard key != snapshot?.key else { return }
        let names = await window.gitCommand(GitBranchDiff.nameStatusArguments(base: base), at: root)
        guard !Task.isCancelled else { return }
        guard names.outcome.isSuccess else {
            snapshot = nil
            error = names.stderrText.trimmingCharacters(in: .whitespacesAndNewlines)
            return
        }
        let numstat = await window.gitCommand(GitBranchDiff.numstatArguments(base: base), at: root)
        let count = await window.gitCommand(["rev-list", "--count", base + "..HEAD", "--"], at: root)
        guard !Task.isCancelled else { return }
        error = nil
        snapshot = Snapshot(key: key, base: base, files: GitBranchDiff.parseNameStatus(names.stdout),
                            stats: GitLineStat.parse(numstatZ: numstat.stdout),
                            commitCount: Int(count.stdoutText.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0)
    }
}

/// The Branch Changes list beside Working Changes.
struct BranchChangesList: View {
    @ObservedObject var model: WorkspaceWindowModel
    @ObservedObject var state: BranchChangesState
    let repo: GitWorkspace

    var body: some View {
        let branch = repo.status.branch
        let base = state.base(for: branch)
        List {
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
            } else if repo.status.oid == "(initial)" {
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
        .scrollContentBackground(.hidden)
        .task(id: refreshKey) { await state.refresh(in: model) }
    }

    /// Re-reads after every Git refresh, a new pull request base, a default branch setting change, or another chosen base.
    private var refreshKey: String {
        [String(model.gitRevision), model.gitHub.pullRequest?.baseRefName ?? "",
         model.configuredDefaultBranch ?? "",
         state.chosenBases[repo.status.branch] ?? ""].joined(separator: "\n")
    }

    private func basePicker(branch: String, base: String?) -> some View {
        let local = state.refs.filter { $0.hasPrefix("refs/heads/") }
        let remote = state.refs.filter { $0.hasPrefix("refs/remotes/") }
        let chosen = state.chosenBases[branch].flatMap { state.refs.contains($0) ? $0 : nil }
        return Menu {
            if let automatic = state.automaticBase {
                let reason = state.automaticSource == .pullRequest ? "Pull Request Base" : "Default Branch"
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
        .menuStyle(.borderlessButton)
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
        let entry = SmartEntry.branchDiff(path: file.path)
        return HStack {
            Button { model.openLink(entry, placement: .forClick) } label: {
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
        .contextMenu {
            Button("Open") { model.openLink(entry) }
            Button("Open in Pane") { model.openLink(entry, placement: .pane) }
            Button("Open to the Right") { model.openLink(entry, placement: .split(.right)) }
            Divider()
            AddToChatAction(window: model, title: "Add to Context") { await model.sidebarChatContext(entry) }
            if file.status != "D" {
                Divider()
                let fileURL = repo.root.appending(path: file.path)
                Button(EditorCommand.openContainingFolder.descriptor.title) { model.openContainingFolder(fileURL) }
                    .disabled(!model.canOpenContainingFolder(fileURL))
            }
        }
    }
}

/// One file's combined diff over the branch's commits, read-only.
struct BranchFileDiffView: View {
    let entry: SmartEntry
    @ObservedObject var model: WorkspaceWindowModel
    @ObservedObject var state: BranchChangesState
    @StateObject private var content: PatchContent

    init(entry: SmartEntry, model: WorkspaceWindowModel, state: BranchChangesState) {
        self.entry = entry
        self.model = model
        self.state = state
        _content = StateObject(wrappedValue: model.patchContent(for: "branch:" + entry.id, entryID: entry.id))
    }

    var body: some View {
        let base = model.git.flatMap { state.base(for: $0.status.branch) }
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "arrow.triangle.branch").foregroundStyle(.paneSecondary)
                Text(base.map { "Committed on this branch since \(GitBranchDiff.displayName($0))" } ?? "No base branch")
                    .font(.caption)
                    .foregroundStyle(.paneSecondary)
                    .lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 5)
            Divider()
            DiffPatchView(
                document: content.splitDocument,
                unifiedText: content.text,
                entryID: entry.id,
                title: "Find in Diff",
                window: model
            )
        }
        .task(id: loadKey(base: base)) {
            let key = loadKey(base: base)
            guard content.loadedKey != key else { return }
            // Re-resolves the base after a branch switch or a new pull request even while Changes is closed.
            await state.refresh(in: model)
            guard let repo = model.git, let base = state.base(for: repo.status.branch) else {
                content.text = AttributedString("Choose a base branch in Changes › Branch Changes.")
                content.splitDocument = SplitDiffDocument(preamble: [], files: [], hasSplitContent: false)
                return
            }
            let file = state.snapshot?.files.first { $0.path == entry.title }
                ?? GitBranchDiff.File(path: entry.title, status: "M")
            let output = await model.gitCommand(GitBranchDiff.patchArguments(base: base, file: file), at: repo.root)
            guard !Task.isCancelled else { return }
            let patch: String
            if !output.outcome.isSuccess {
                patch = output.stderrText
            } else if output.stdout.isEmpty {
                patch = "No committed changes to this file since \(GitBranchDiff.displayName(base))."
            } else if output.stdout.count > 512_000 {
                patch = String(decoding: output.stdout.prefix(512_000), as: UTF8.self) + "\n… Preview limited to 512 KB."
            } else {
                patch = output.stdoutText
            }
            content.loadedKey = key
            content.text = GitColors.patch(patch)
            content.splitDocument = SplitDiffDocument.parse(patch)
        }
        .id(entry.id)
    }

    /// What the diff depends on; it reloads when any of these change.
    private func loadKey(base: String?) -> String {
        "\(model.gitRevision)\n\(model.gitHub.pullRequest?.baseRefName ?? "")\n\(model.configuredDefaultBranch ?? "")\n\(base ?? "")\n\(state.snapshot?.key ?? "")"
    }
}
