#if os(iOS)
import EditorCore
import PreHostUI
import PreWorkspaceUI
import SwiftUI

extension IPadModel {
    /// Bring Commits Here in the location button's menu.
    func bringCommits(from host: ExecutionHostProfile) {
        guard let git, let hostSync else { return }
        Task { await remoteChanges.bringCommits(remoteChangesContext(git), sync: hostSync, host: host) }
    }

    func remoteChangesContext(_ repo: GitWorkspace) -> RemoteChangesContext {
        RemoteChangesContext(
            root: repo.root, chosenHost: runHost?.id, localRevision: gitRevision,
            state: remoteChanges, service: gitService,
            prefetchPolicy: settings.remotePrefetchPolicy,
            isHostBusy: { [weak self] in self?.isHostBusy($0) ?? false },
            onPrefetchReady: { [weak self] in self?.draftHostCommitMessage() },
            drafts: { [weak self] in self?.unsavedDrafts(in: repo.root) ?? [:] },
            onApply: { [weak self] in self?.refreshContents() },
            openDiff: { [weak self] in
                // A chat link may have left the same entry showing the file's text.
                self?.hostModes[$0.id] = nil
                self?.openLink($0, placement: $1)
            },
            showBranch: { [weak self] in
                self?.branchChanges.worktree = $0
                UserDefaults.standard.set(ChangesListKind.branch.rawValue, forKey: ChangesLayoutKeys.list)
            },
            onMoveError: { [weak self] in self?.gitActionError = $0 },
            changeCheckout: { [weak self] write in
                guard let self, git?.root == repo.root, let service = gitService else { throw CancellationError() }
                guard !isCommittingRemoteChanges else { throw GitServiceError.committingRemoteChanges }
                defer { refreshContents() }
                try await write(service)
            },
            commit: HostCommitContext(self, repo: repo, provider: intelligenceProvider, maxDraftBytes: settings.remotePrefetchPolicy.maxBytes),
            push: { [weak self] in if self?.git?.root == repo.root { self?.push() } }
        )
    }

    /// Drafts a message for the synced copy's changes once their diffs are here.
    func draftHostCommitMessage() {
        guard let git else { return }
        remoteChanges.draftMessage(remoteChangesContext(git), asked: false)
    }

    /// `entry`'s path in the project, as a host's synced copy names it.
    func syncedPath(of entry: SmartEntry) -> String? {
        guard entry.kind == .file, let url = entry.url, let root = git?.root else { return nil }
        let base = FileNode.canonical(root).path + "/", path = FileNode.canonical(url).path
        return path.hasPrefix(base) ? String(path.dropFirst(base.count)) : nil
    }

    /// The host version a file or remote diff entry shows, or nil while it shows the one here.
    func hostFile(shownBy entry: SmartEntry) -> (ref: SmartEntry.RemoteDiff, mode: FileViewMode)? {
        if let ref = SmartEntry.RemoteDiff(entry.id) { return (ref, hostModes[entry.id] ?? ref.defaultMode) }
        guard let mode = hostModes[entry.id], let path = syncedPath(of: entry),
              let shown = remoteChanges.shownFiles[path] else { return nil }
        return (SmartEntry.RemoteDiff(host: shown.host, path: path), mode)
    }

    /// Whether a host's version of the file at `url` can be previewed, which needs no file here.
    func canPreviewText(_ url: URL) -> Bool {
        FilePreviewCatalog.builtIn.canPreviewTextFile(url) || isPatch(url)
    }
}

/// A host's version of a file, in a pane or popup.
struct IPadHostFileView: View {
    @EnvironmentObject private var model: IPadModel
    let entry: SmartEntry
    let ref: SmartEntry.RemoteDiff
    let mode: FileViewMode
    let repo: GitWorkspace
    let sync: HostSync

    var body: some View {
        let url = ref.url(in: repo.root)
        let prefersSplit = model.settings.string(for: .editorDiffLayout) != "unified"
        HostFilePane(ref, entryID: entry.id, mode: mode, state: model.remoteChanges, sync: sync,
                     context: model.remoteChangesContext(repo), whenSame: entry.kind == .file ? { showLocal(url) } : nil,
                     openLocal: !ref.isApart && FileManager.default.fileExists(atPath: url.path) ? { model.openFileLink(ChatFileLink(fileURL: url, line: nil)) } : nil) { text, shown in
            let range = shown?.line.map { line in
                let text = text as NSString
                return LineIndex(text).contentRange(forLine: line, in: text)
            }
            ReadOnlyText(text: text, range: range).id(shown?.request)
        } preview: { text in
            TextFilePreview(url: url, text: text, root: ref.isApart ? nil : repo.root, isRemote: true)
        } binaryPreview: { copy in
            BinaryFilePreview(url: copy, modified: nil)
        } diff: {
            DiffDocumentView(document: $0, prefersSplit: prefersSplit)
        }
    }

    /// The host has nothing different after all, so show the file here, at the line a link asked for.
    private func showLocal(_ url: URL) {
        guard let mode = model.hostModes.removeValue(forKey: entry.id), let fileURL = entry.url else { return }
        if mode == .hostPreview { model.previews.insert(fileURL) } else { model.previews.remove(fileURL) }
        if mode == .hostFile, let line = model.remoteChanges.shownFiles[ref.path]?.line {
            model.searchTarget = (fileURL, SearchMatch(line: line, column: 1, utf16Length: 0,
                                                       previewText: "", previewMatchStart: 0, previewMatchLength: 0))
        }
    }
}
#endif
