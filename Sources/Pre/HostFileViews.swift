import AppKit
import EditorCore
import PreHostUI
import PreWorkspaceUI
import SwiftUI

extension WorkspaceWindowModel {
    /// Bring Commits Here in the location button's menu.
    func bringCommits(from host: ExecutionHostProfile) {
        guard let git else { return }
        Task { await remoteChangesState.bringCommits(remoteChangesContext(git), sync: hostSync, host: host) }
    }

    func remoteChangesContext(_ repo: GitWorkspace) -> RemoteChangesContext {
        RemoteChangesContext(
            root: repo.root, chosenHost: runDestinationPreference.host.hostID, localRevision: gitRevision,
            state: remoteChangesState, service: gitService,
            prefetchPolicy: settings.remotePrefetchPolicy,
            isHostBusy: { [weak self] in self?.isHostBusy($0) ?? false },
            onPrefetchReady: { [weak self] in self?.draftHostCommitMessage() },
            drafts: { [weak self] in self?.unsavedDrafts(in: repo.root) ?? [:] },
            onApply: { [weak self] in self?.refreshGit(immediate: true) },
            openDiff: { [weak self] in
                // A chat link may have left the same entry showing the file's text.
                self?.fileModes[$0.id] = nil
                self?.openLink($0, placement: $1)
            },
            showBranch: { [weak self] in
                self?.branchChangesState.worktree = $0
                UserDefaults.standard.set(ChangesListKind.branch.rawValue, forKey: ChangesLayoutKeys.list)
            },
            onMoveError: { [weak self] in self?.gitActionError = $0 },
            changeCheckout: { [weak self] write in
                guard let self else { throw CancellationError() }
                guard !isCommittingRemoteChanges else { throw GitServiceError.committingRemoteChanges }
                defer { refreshGit(immediate: true) }
                try await write(hostGit(at: repo.root))
            },
            commit: HostCommitContext(self, repo: repo, provider: intelligenceProvider, maxDraftBytes: settings.remotePrefetchPolicy.maxBytes),
            push: { [weak self] in if self?.git?.root == repo.root { await self?.pushNow() } }
        )
    }

    /// Drafts a message for the synced copy's changes once their diffs are here.
    func draftHostCommitMessage() {
        guard let git else { return }
        remoteChangesState.draftMessage(remoteChangesContext(git), asked: false)
    }

    /// `entry`'s path in the project, as a host's synced copy names it.
    func syncedPath(of entry: SmartEntry) -> String? {
        guard entry.kind == .file, let url = entry.url, let root = git?.root else { return nil }
        let base = FileNode.canonical(root).path + "/", path = FileNode.canonical(url).path
        return path.hasPrefix(base) ? String(path.dropFirst(base.count)) : nil
    }

    /// The host version a file or remote diff entry shows, or nil while it shows the one here.
    func hostFile(shownBy entry: SmartEntry) -> (ref: SmartEntry.RemoteDiff, mode: FileViewMode)? {
        if let ref = SmartEntry.RemoteDiff(entry.id) { return (ref, fileModes[entry.id] ?? ref.defaultMode) }
        guard let mode = fileModes[entry.id], mode.isHostView, let path = syncedPath(of: entry),
              let shown = remoteChangesState.shownFiles[path] else { return nil }
        return (SmartEntry.RemoteDiff(host: shown.host, path: path), mode)
    }
}

/// A host's version of a file, in a pane or popup.
struct HostFileView: View {
    let entry: SmartEntry
    let ref: SmartEntry.RemoteDiff
    let mode: FileViewMode
    let repo: GitWorkspace
    @ObservedObject var window: WorkspaceWindowModel

    var body: some View {
        let url = ref.url(in: repo.root)
        HostFilePane(ref, entryID: entry.id, mode: mode, state: window.remoteChangesState, sync: window.hostSync,
                     context: window.remoteChangesContext(repo), whenSame: entry.kind == .file ? { showLocal(url) } : nil,
                     openLocal: !ref.isApart && FileManager.default.fileExists(atPath: url.path) ? { window.openFileLink(ChatFileLink(fileURL: url, line: nil)) } : nil) { text, shown in
            HostTextPane(text: text, url: url, shown: shown, entryID: entry.id, window: window)
        } preview: { text in
            FilePreviewRegistry.shared.renderer(for: url, presentation: .pane).makeView(
                source: FilePreviewSource(url: url, contentType: FilePreviewCatalog.contentType(for: url), liveText: text, revision: text.hashValue,
                                          isRemote: true, baseURL: ref.isApart ? nil : url.deletingLastPathComponent()),
                context: FilePreviewContext(presentation: .pane, window: window, deferNativeView: false, entryID: entry.id)
            )
        } binaryPreview: { copy in
            FilePreviewRegistry.shared.renderer(for: copy, presentation: .pane).makeView(
                source: FilePreviewSource(url: copy, contentType: FilePreviewCatalog.contentType(for: copy), liveText: nil, revision: 0, isRemote: true),
                context: FilePreviewContext(presentation: .pane, window: window, deferNativeView: false, entryID: entry.id)
            )
        } diff: {
            DiffPatchView(document: $0, unifiedText: AttributedString(), entryID: entry.id, window: window)
        }
    }

    /// The host has nothing different after all, so show the file here, at the line a link asked for.
    private func showLocal(_ url: URL) {
        guard let mode = window.fileModes[entry.id], mode.isHostView else { return }
        let next = mode.onThisDevice(change: window.change(for: entry))
        window.fileModes[entry.id] = next == .file ? nil : next
        if next == .file, let line = window.remoteChangesState.shownFiles[ref.path]?.line {
            window.buffer(for: entry)?.goToLine(line)
        }
    }
}

/// A host file's text with line numbers, colors and Find, read only.
private struct HostTextPane: View {
    let text: String
    let url: URL
    let shown: RemoteChangesState.ShownFile?
    let entryID: SmartEntry.ID
    @ObservedObject var window: WorkspaceWindowModel
    @StateObject private var findController = ReadOnlyTextFindController()

    var body: some View {
        HostTextContent(text: text, url: url, shown: shown, window: window,
                        findController: findController, findState: findController.findState)
            .registerPaneFind(findController, entryID: entryID, in: window)
    }
}

private struct HostTextContent: View {
    let text: String
    let url: URL
    let shown: RemoteChangesState.ShownFile?
    @ObservedObject var window: WorkspaceWindowModel
    let findController: ReadOnlyTextFindController
    @ObservedObject var findState: EditorFindState

    var body: some View {
        let language = window.registry.forFile(named: url.lastPathComponent, firstLine: String(text.prefix(256).prefix { !$0.isNewline }))
        let settings = window.settings.editorSettings(forLanguage: language?.id)
        VStack(spacing: 0) {
            if findState.isPresented {
                EditorFindBar(buffer: findController, state: findState, title: "Find in Remote File")
                Divider()
            }
            HostTextView(text: text, shown: shown, language: language, registry: window.registry, settings: settings,
                         findController: findController)
        }
    }
}

private struct HostTextView: NSViewRepresentable {
    let text: String
    let shown: RemoteChangesState.ShownFile?
    let language: SyntaxLanguage?
    let registry: SyntaxRegistry
    let settings: EditorSettings
    let findController: ReadOnlyTextFindController

    final class Coordinator {
        var text: String?
        var settings: EditorSettings?
        var languageID: String?
        var jumped: RemoteChangesState.ShownFile?
        var lines = LineIndex()
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> EditorContainer {
        let textView = PatchText.ReadOnlyTextView(usingTextLayoutManager: true)
        textView.isEditable = false
        textView.isSelectable = true
        textView.backgroundColor = .entryCardBackground
        textView.textContainerInset = NSSize(width: 6, height: 6)
        textView.textContainer?.widthTracksTextView = true
        textView.isHorizontallyResizable = false
        textView.isVerticallyResizable = true
        textView.autoresizingMask = []
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        let scroll = NSScrollView()
        scroll.backgroundColor = .entryCardBackground
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        scroll.documentView = textView
        let coordinator = context.coordinator
        findController.attach(textView: textView)
        return EditorContainer(scrollView: scroll, gutter: LineNumberGutter(scrollView: scroll, textView: textView) { coordinator.lines })
    }

    func updateNSView(_ view: EditorContainer, context: Context) {
        guard let textView = view.scrollView.documentView as? PatchText.ReadOnlyTextView, let storage = textView.textStorage else { return }
        let coordinator = context.coordinator
        if findController.textView !== textView { findController.attach(textView: textView) }
        if coordinator.text != text || coordinator.settings != settings || coordinator.languageID != language?.id {
            (coordinator.text, coordinator.settings, coordinator.languageID) = (text, settings, language?.id)
            let font = FileBuffer.resolveFont(family: settings.fontFamily, size: settings.fontSize)
            storage.setAttributedString(colored(font: font))
            textView.font = font
            coordinator.lines = LineIndex(storage.mutableString)
            let columns = coordinator.lines.widestColumns(in: storage.mutableString, tabSize: settings.tabSize)
            view.textWidth = settings.wordWrap ? nil
                : ceil(CGFloat(columns + 2) * ("M" as NSString).size(withAttributes: [.font: font]).width) + 22
            view.showsGutter = settings.lineNumbers
            view.gutter.updateThickness()
            view.needsLayout = true
            findController.textDidChange()
        }
        guard let shown, shown != coordinator.jumped else { return }
        coordinator.jumped = shown
        guard let line = shown.line else { return }
        // Once the view has its size.
        DispatchQueue.main.async { [weak textView] in
            guard let textView, let text = textView.textStorage?.mutableString else { return }
            let range = coordinator.lines.contentRange(forLine: line, in: text)
            textView.setSelectedRange(range)
            textView.scrollRangeToVisible(range)
            textView.showFindIndicator(for: range)
        }
    }

    /// At most 1 MB, the largest file a host sends.
    private func colored(font: NSFont) -> NSAttributedString {
        let paragraph = FileBuffer.makeParagraphStyle(font: font, tabSize: settings.tabSize)
        let result = NSMutableAttributedString(string: text, attributes: FileBuffer.editorAttributes(font: font, paragraphStyle: paragraph))
        guard let language else { return result }
        let palette = SyntaxPreferences.shared.palette(forThemeName: settings.theme)
        let whole = NSRange(location: 0, length: result.length)
        for token in SyntaxHighlighter(language: language, registry: registry).highlight(result.mutableString, range: whole).tokens {
            if let color = palette[token.kind] { result.addAttribute(.foregroundColor, value: color, range: token.range) }
        }
        return result
    }
}
