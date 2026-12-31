import AppKit
import EditorCore
import PreHostUI
import PreWorkspaceUI
import SwiftUI

extension WorkspaceWindowModel {
    /// The host file an entry shows and how.
    func hostFile(shownBy entry: SmartEntry) -> (file: SmartEntry.HostFile, mode: FileViewMode)? {
        SmartEntry.HostFile(entry.id).map { ($0, fileModes[entry.id] ?? $0.defaultMode) }
    }
}

/// What hosts have for the branch checked out here, for the Changes list.
struct MacHostChanges<Content: View>: View {
    @ObservedObject var window: WorkspaceWindowModel
    let repo: GitWorkspace
    @ViewBuilder let content: (Bool, HostBranchChangesView) -> Content

    var body: some View {
        HostWorkingChanges(sync: window.hostBranches, state: window.hostChanges, context: window.hostBranchContext(repo.root),
                           branch: repo.checkedOutBranch, commit: repo.status.oid, shortcutEnabled: window.commitHost(repo) != nil || !repo.offersCommit(window.commitOptions),
                           openDiff: {
            // A chat link may have left the same entry showing the file's text.
            window.fileModes[$0.id] = nil
            window.openLink($0, placement: $1)
        }, switchBranch: { window.switchBranch($0) }, chooseHost: { id in
            window.chooseRunHost(ExecutionHostsModel.shared.list.hosts.first { $0.id == id })
        }, content: content)
    }
}

/// A host's version of a file, in a pane or popup.
struct HostFileView: View {
    let entry: SmartEntry
    let file: SmartEntry.HostFile
    let mode: FileViewMode
    let repo: GitWorkspace
    @ObservedObject var window: WorkspaceWindowModel

    var body: some View {
        let url = file.url(in: repo.root)
        let isHere = !file.isOutside && file.branch == repo.checkedOutBranch && FileManager.default.fileExists(atPath: url.path)
        HostFilePane(file, mode: mode, state: window.hostChanges, sync: window.hostBranches, root: repo.root,
                     openLocal: isHere ? { window.openFileLink(ChatFileLink(fileURL: url, line: nil)) } : nil) { text, shown in
            HostTextPane(text: text, url: url, shown: shown, entryID: entry.id, window: window)
        } preview: { text in
            FilePreviewRegistry.shared.renderer(for: url, presentation: .pane).makeView(
                source: FilePreviewSource(url: url, contentType: FilePreviewCatalog.contentType(for: url), liveText: text, revision: text.hashValue,
                                          isRemote: true, baseURL: isHere ? url.deletingLastPathComponent() : nil),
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
}

/// A host file's text with line numbers, colors and Find, read only.
private struct HostTextPane: View {
    let text: String
    let url: URL
    let shown: HostBranchChanges.ShownFile?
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
    let shown: HostBranchChanges.ShownFile?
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
    let shown: HostBranchChanges.ShownFile?
    let language: SyntaxLanguage?
    let registry: SyntaxRegistry
    let settings: EditorSettings
    let findController: ReadOnlyTextFindController

    final class Coordinator {
        var text: String?
        var settings: EditorSettings?
        var languageID: String?
        var jumped: HostBranchChanges.ShownFile?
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
