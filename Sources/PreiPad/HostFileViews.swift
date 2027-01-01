#if os(iOS)
import EditorCore
import PreHostUI
import PreWorkspaceUI
import SwiftUI

extension IPadModel {
    /// The host file an entry shows and how.
    func hostFile(shownBy entry: SmartEntry) -> (file: SmartEntry.HostFile, mode: FileViewMode)? {
        SmartEntry.HostFile(entry.id).map { ($0, hostModes[entry.id] ?? $0.defaultMode) }
    }

    /// Whether a host's version of the file at `url` can be previewed, which needs no file here.
    func canPreviewText(_ url: URL) -> Bool {
        FilePreviewCatalog.builtIn.canPreviewTextFile(url) || isPatch(url)
    }
}

/// A host's version of a file, in a pane or popup.
struct IPadHostFileView: View {
    @EnvironmentObject private var model: IPadModel
    let file: SmartEntry.HostFile
    let mode: FileViewMode
    let repo: GitWorkspace
    let sync: HostBranchSync

    var body: some View {
        let url = file.url(in: repo.root)
        let isHere = !file.isOutside && file.branch == repo.checkedOutBranch && FileManager.default.fileExists(atPath: url.path)
        let prefersSplit = model.settings.string(for: .editorDiffLayout) != "unified"
        HostFilePane(file, mode: mode, state: model.hostChanges, sync: sync, root: repo.root,
                     openLocal: isHere ? { model.openFileLink(ChatFileLink(fileURL: url, line: nil)) } : nil) { text, shown in
            let range = shown?.line.map { line in
                let text = text as NSString
                return LineIndex(text).contentRange(forLine: line, in: text)
            }
            CodeTextView(text: text, fileName: url.lastPathComponent, settings: model.settings,
                         jump: range.map { CodeJump(id: shown?.request, range: $0) })
                .id(shown?.request)
        } preview: { text in
            TextFilePreview(url: url, text: text, root: isHere ? repo.root : nil, isRemote: true)
        } binaryPreview: { copy in
            BinaryFilePreview(url: copy, modified: nil)
        } diff: {
            DiffDocumentView(document: $0, prefersSplit: prefersSplit)
        }
    }
}
#endif
