#if os(iOS)
import EditorCore
import PreHostUI
import PreWorkspaceUI
import SwiftUI

// MARK: - Changes & Commit History

struct IPadChangesView: View {
    @EnvironmentObject private var model: IPadModel
    @State private var historyQuery = ""

    var body: some View {
        if let error = model.gitRepositoryError {
            ContentUnavailableView {
                Label("Repository Not Supported", systemImage: "exclamationmark.triangle")
            } description: {
                Text(error)
            } actions: {
                Button("Retry") { model.refreshGit() }
            }
        } else if let repo = model.git {
            GitChangesLayout(model: model, repo: repo) {
                EmptyView()
            } workingChanges: {
                workingChanges(repo)
            } branchChanges: {
                branchChanges(repo)
            } history: {
                commitHistory(repo)
            }
        } else {
            ContentUnavailableView {
                Label("Not a Git Repository", systemImage: "arrow.triangle.branch")
            } description: {
                Text("Initialize a local Git repository in this project folder to track changes, stage hunks, commit and switch branches offline.")
            } actions: {
                Button("Initialize Git Repository") { model.initializeRepository() }
                    .buttonStyle(.borderedProminent)
            }
        }
    }

    private func workingChanges(_ repo: GitWorkspace) -> some View {
        IPadHostChanges(repo: repo) { showsLocalHeader, hostChanges in
            GitWorkingChangesList(model: model, repo: repo, showsLocalHeader: showsLocalHeader, commitHost: model.commitHost(repo)) {
                if !model.gitStaleLocks.isEmpty {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Label("Stale Git lock found: \(model.gitStaleLocks.joined(separator: ", "))",
                              systemImage: "lock.trianglebadge.exclamationmark")
                            .foregroundStyle(.orange)
                        Spacer()
                        Button("Remove Lock…") { model.requestRemoveStaleLocks() }
                            .buttonStyle(.borderless)
                    }
                }
                ForEach(model.gitLimitations, id: \.self) { limitation in
                    Label(limitation, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange)
                }
            } remoteSection: {
                hostChanges
            } compactRowMenu: { diff, change, group in
                ContextMenuItem.button("Open", systemImage: "plusminus") {
                    model.openLink(diff)
                }
                ContextMenuItem.button("Open in Pane", systemImage: "rectangle.inset.filled") {
                    model.openLink(diff, placement: .pane)
                }
                ContextMenuItem.button(EditorCommand.openRight.descriptor.title, systemImage: "rectangle.righthalf.inset.filled") {
                    model.open(diff, splitting: .right)
                }
                if let change {
                    ContextMenuItem.divider
                    ContextMenuItem.gitFileCommands(group: group, canTrashUntracked: repo.canTrashUntracked) { command in
                        switch command {
                        case .stage, .markResolved: model.stage([change])
                        case .unstage: model.unstage([change])
                        case .discard: model.discard([change])
                        }
                    }
                    ContextMenuItem.divider
                    let url = repo.root.appending(path: change.path)
                    if FileManager.default.fileExists(atPath: url.path) {
                        let fileEntry = model.entry(for: url, isDirectory: false)
                        ContextMenuItem.button("Open File", systemImage: "doc.text") {
                            model.openLink(fileEntry)
                        }
                        ContextMenuItem.button("Open File in Background", systemImage: "sidebar.leading") {
                            model.openInBackground([fileEntry])
                        }
                    }
                    ContextMenuItem.button(
                        EditorCommand.openContainingFolder.descriptor.title,
                        systemImage: "folder",
                        disabled: !model.canOpenContainingFolder(url)
                    ) {
                        model.openContainingFolder(url)
                    }
                }
            }
            .refreshable { model.refreshGit() }
        }
    }

    private func branchChanges(_ repo: GitWorkspace) -> some View {
        BranchChangesList(state: model.branchChanges, repo: repo, context: model.branchChangesContext) { entry in
            model.openLink(entry)
        } compactRowMenu: { entry, file in
            ContextMenuItem.button("Open", systemImage: "plusminus") {
                model.openLink(entry)
            }
            ContextMenuItem.button("Open in Pane", systemImage: "rectangle.inset.filled") {
                model.openLink(entry, placement: .pane)
            }
            ContextMenuItem.button(EditorCommand.openRight.descriptor.title, systemImage: "rectangle.righthalf.inset.filled") {
                model.open(entry, splitting: .right)
            }
            if file.status != "D" {
                ContextMenuItem.divider
                let url = repo.root.appending(path: file.path)
                ContextMenuItem.button(
                    EditorCommand.openContainingFolder.descriptor.title,
                    systemImage: "folder",
                    disabled: !model.canOpenContainingFolder(url)
                ) {
                    model.openContainingFolder(url)
                }
            }
        }
        .refreshable { model.refreshGit() }
    }

    private func commitHistory(_ repo: GitWorkspace) -> some View {
        CommitHistoryView(state: model.commitHistory, git: repo, service: model.gitService,
                          query: $historyQuery) { entry in
            model.openLink(entry)
        } compactRowMenu: { commit in
            ContextMenuItem.button("Open", systemImage: SmartEntry.Kind.commit.symbolName) {
                model.openLink(commit.entry)
            }
            ContextMenuItem.button("Open in Pane", systemImage: "rectangle.inset.filled") {
                model.openLink(commit.entry, placement: .pane)
            }
            ContextMenuItem.button(EditorCommand.openRight.descriptor.title, systemImage: "rectangle.righthalf.inset.filled") {
                model.open(commit.entry, splitting: .right)
            }
            ContextMenuItem.divider
            ContextMenuItem.button("Copy Commit Hash", systemImage: "doc.on.doc") {
                model.copyToPasteboard(commit.hash)
            }
            ContextMenuItem.divider
            if commit.hash == repo.status.oid {
                ContextMenuItem.button("Undo Commit", systemImage: "arrow.uturn.backward",
                                       disabled: repo.operation != nil) {
                    model.undoHeadCommit(commit.hash)
                }
                ContextMenuItem.button("Amend…", systemImage: "pencil",
                                       disabled: repo.operation != nil) {
                    model.amendLastCommit()
                }
            }
            ContextMenuItem.button("Revert to This Commit", systemImage: "clock.arrow.circlepath",
                                   disabled: commit.hash == repo.status.oid || repo.operation != nil) {
                model.revertToCommit(commit.hash, subject: commit.entry.title)
            }
            ContextMenuItem.button("New Branch from Commit…", systemImage: "arrow.triangle.branch",
                                   disabled: repo.operation != nil) {
                model.newBranchFromCommit(commit.hash)
            }
        }
    }
}

// MARK: - Git Diff & Commit View

struct IPadGitDiffView: View {
    @EnvironmentObject private var model: IPadModel
    let entry: SmartEntry
    @State private var document: SplitDiffDocument?
    @State private var hunkPatch: GitHunkPatch?
    @State private var loadedRevision = -1

    private var prefersSplit: Bool {
        model.settings.string(for: .editorDiffLayout) != "unified"
    }

    var body: some View {
        if entry.detail == "Conflicts",
           let repo = model.git,
           let change = repo.status.changes.first(where: { $0.path == entry.title && $0.conflicted }) {
            IPadConflictView(change: change, fileURL: repo.root.appending(path: change.path))
                .id(entry.id)
        } else {
            VStack(spacing: 0) {
                if let error = model.gitActionError {
                    HStack {
                        Label(error, systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.red)
                        Spacer()
                        Button("Dismiss") { model.gitActionError = nil }
                            .buttonStyle(.borderless)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(PaneColors.inputBackground)
                    Divider()
                }
                if let document {
                    if document.files.contains(where: { !$0.hunks.isEmpty || $0.displayPath != nil }) || !document.preamble.isEmpty {
                        DiffDocumentView(document: document, prefersSplit: prefersSplit, hunkActions: actions)
                    } else {
                        ContentUnavailableView("No Changes to Show", systemImage: "plusminus",
                                               description: Text("This item has no diff hunks."))
                    }
                } else {
                    ProgressView()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .task(id: "\(entry.id)-\(model.gitRevision)") {
                let (text, hunks) = await model.loadPatch(for: entry)
                guard !Task.isCancelled else { return }
                hunkPatch = hunks
                document = await Task.detached { [text] in
                    let headed = text.split(separator: "\n", omittingEmptySubsequences: false).contains { $0.hasPrefix("diff ") }
                    return SplitDiffDocument.parse(text, insideFile: !headed && !text.hasPrefix("commit "))
                }.value
                loadedRevision = model.gitRevision
            }
        }
    }

    private var actions: DiffHunkActions? {
        guard let hunks = hunkPatch, entry.kind == .diff else { return nil }
        if entry.detail == "Staged" {
            return DiffHunkActions(primaryTitle: "Unstage Hunk", primarySystemImage: "minus.circle", onPrimary: { index in
                guard index < hunks.hunks.count else { return }
                model.applyHunk(hunks.patch(for: index), reverse: true)
            }, onDiscard: nil)
        }
        if entry.detail == "Unstaged" {
            return DiffHunkActions(primaryTitle: "Stage Hunk", primarySystemImage: "plus.circle", onPrimary: { index in
                guard index < hunks.hunks.count else { return }
                model.applyHunk(hunks.patch(for: index), reverse: false)
            }, onDiscard: { index in
                guard index < hunks.hunks.count else { return }
                model.requestDiscardHunk(path: entry.title, patch: hunks.patch(for: index))
            })
        }
        return nil
    }
}

/// What hosts have for the branch checked out here, for the Changes list.
private struct IPadHostChanges<Content: View>: View {
    @EnvironmentObject private var model: IPadModel
    let repo: GitWorkspace
    @ViewBuilder let content: (Bool, HostBranchChangesView?) -> Content

    var body: some View {
        if let sync = model.hostBranches, let context = model.hostBranchContext(repo.root) {
            HostWorkingChanges(sync: sync, state: model.hostChanges, context: context, branch: repo.checkedOutBranch, commit: repo.status.oid,
                               shortcutEnabled: model.commitHost(repo) != nil || !repo.offersCommit(model.commitOptions), openDiff: {
                // A chat link may have left the same entry showing the file's text.
                model.hostModes[$0.id] = nil
                model.openLink($0, placement: $1)
            }, switchBranch: { model.switchBranch($0) }, chooseHost: { model.chooseRunHost($0) }) { content($0, $1) }
        } else {
            content(false, nil)
        }
    }
}

/// One file's combined diff over the branch's commits, read-only.
struct IPadBranchDiffView: View {
    @EnvironmentObject private var model: IPadModel
    let entry: SmartEntry
    @ObservedObject var state: BranchChangesState
    @State private var document: SplitDiffDocument?
    @State private var loadedKey: String?

    var body: some View {
        let context = model.branchChangesContext
        VStack(spacing: 0) {
            BranchDiffCaption(base: state.base(for: context.branch))
            Divider()
            if let document {
                DiffDocumentView(document: document, prefersSplit: model.settings.string(for: .editorDiffLayout) != "unified")
            } else {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task(id: state.patchKey(context)) {
            // A restored pane shows before the project's first Git refresh.
            guard model.git != nil || model.gitRepositoryError != nil,
                  loadedKey != state.patchKey(context),
                  let patch = await state.patchText(for: entry.title, context) else { return }
            let parsed = await Task.detached { SplitDiffDocument.parse(patch) }.value
            guard !Task.isCancelled else { return }
            loadedKey = state.patchKey(context)
            document = parsed
        }
    }
}

// MARK: - Conflict Resolver

struct IPadConflictView: View {
    @EnvironmentObject private var model: IPadModel
    let change: GitChange
    let fileURL: URL

    private var text: String { model.buffers[fileURL]?.text ?? "" }
    private var regions: [GitConflictRegion] { GitConflictMarkers(text).regions }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Menu("Take Entire File") {
                    wholeSideButton("Ours", choice: .ours, deleted: change.index == "D")
                    wholeSideButton("Theirs", choice: .theirs, deleted: change.worktree == "D")
                }
                if !regions.isEmpty {
                    Text("\(regions.count) \(regions.count == 1 ? "conflict" : "conflicts") remaining")
                        .font(.caption)
                        .foregroundStyle(.paneSecondary)
                }
                Spacer()
                Button("Mark Resolved") {
                    model.stage([change])
                }
                .buttonStyle(.borderedProminent)
            }
            .padding(.horizontal, 12)
            .padding(.top, 8)

            if let error = model.gitActionError {
                Label(error, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.red)
                    .padding(.horizontal, 12)
            }

            if !regions.isEmpty {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 8) {
                        ForEach(Array(regions.enumerated()), id: \.offset) { index, region in
                            VStack(alignment: .leading, spacing: 6) {
                                Text("Conflict \(index + 1)")
                                    .font(.headline)
                                side("Ours", region.oursLabel, region.ours)
                                if let base = region.base { side("Base", region.baseLabel, base) }
                                side("Theirs", region.theirsLabel, region.theirs)
                                HStack(spacing: 8) {
                                    takeButton("Take Ours", value: region.ours, region: region)
                                    takeButton("Take Theirs", value: region.theirs, region: region)
                                    takeButton("Take Both", value: region.ours + region.theirs, region: region)
                                }
                                .buttonStyle(.bordered)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(12)
                            .background(PaneColors.inputBackground, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        }
                    }
                    .padding(.horizontal, 12)
                }
                .frame(maxHeight: 280)
            }

            Divider()

            if model.buffers[fileURL] != nil {
                TextEditor(text: model.binding(for: fileURL))
                    .scrollContentBackground(.hidden)
                    .font(.system(.body, design: .monospaced))
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .padding(.horizontal, 8)
            } else {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task(id: fileURL) { model.ensureLoaded(fileURL) }
    }

    private func side(_ label: String, _ markerLabel: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(markerLabel.isEmpty ? label : "\(label) (\(markerLabel))")
                .font(.caption)
                .foregroundStyle(.paneSecondary)
            Text(verbatim: value)
                .font(.system(.callout, design: .monospaced))
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(6)
                .background(PaneColors.cardBackground, in: RoundedRectangle(cornerRadius: 6))
        }
    }

    private func takeButton(_ title: String, value: String, region: GitConflictRegion) -> some View {
        Button(title) {
            guard let buffer = model.buffers[fileURL] else { return }
            let current = buffer.text as NSString
            guard NSMaxRange(region.range) <= current.length else { return }
            let updated = current.replacingCharacters(in: region.range, with: value)
            model.binding(for: fileURL).wrappedValue = updated
            model.save(fileURL)
        }
    }

    private func wholeSideButton(_ name: String, choice: GitConflictChoice, deleted: Bool) -> some View {
        Button("Take " + name + (deleted ? " (Delete File)…" : "…")) {
            model.requestTakeConflictSide(change, choice)
        }
    }
}
#endif
