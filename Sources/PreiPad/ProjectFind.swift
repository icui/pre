#if os(iOS)
import EditorCore
import PreWorkspaceUI
import SwiftUI

extension IPadModel: FindInFilesHost {
    var searchRoots: [SearchRoot] {
        workspace.map { [SearchRoot(url: $0.root, isMainFolder: true)] } ?? []
    }

    var dirtyBufferTexts: [URL: String] { buffers.filter { $0.value.isEdited }.mapValues(\.text) }
    var isFindInFilesShown: Bool { area.shownEntries.contains(SmartEntry.findID) }
    var canFilterChangedFiles: Bool { git != nil }

    /// iPadOS can't run `git`, so changed files come from the embedded Git status, once any refresh
    /// of it has finished.
    func findInFilesTools(changedFilesOnly: Bool) async -> FindInFilesTools {
        guard changedFilesOnly else { return FindInFilesTools() }
        while let refresh = gitRefresh {
            await refresh.value
            if gitRefresh == refresh { break }
        }
        return FindInFilesTools(changedPaths: Set(git?.status.changes.map(\.path) ?? []))
    }

    /// A short single-line selection in the active file, or in the focused pane's file, which ⇧⌘F
    /// searches for, as on the Mac. Nil when Find is already active.
    var selectionForFindInFiles: String? {
        guard area.activeEntry != SmartEntry.findID else { return nil }
        for case let id? in [area.activeEntry, area.layout.focusedEntry] where entry(id: id)?.kind == .file {
            guard let selected = (findControllers[id] as? TextFindController)?.selectedSingleLineText,
                  selected.utf16.count <= 200 else { return nil }
            return selected
        }
        return nil
    }

    func openSearchMatch(_ file: SearchFileResult, match: SearchMatch, placement: LinkPlacement = .automatic) {
        let url = file.fileURL
        findInFiles.selectedMatchID = findInFiles.matchRowID(file: file, match: match)
        previews.remove(url)
        searchTarget = (url, match, false)
        openLink(entry(for: url, isDirectory: false), placement: placement, from: SmartEntry.findID)
    }

    /// Opens the match after or before the selected one.
    func stepSearchMatch(backwards: Bool) {
        if backwards { findInFiles.selectPreviousMatch() } else { findInFiles.selectNextMatch() }
        guard let target = findInFiles.selectedTarget() else { return }
        openSearchMatch(target.file, match: target.match)
    }
}

/// Previous, Next and Refresh in the Find header.
struct ProjectFindHeaderControls: View {
    @EnvironmentObject private var model: IPadModel
    @ObservedObject var state: FindInFilesState

    var body: some View {
        Group {
            PaneHeaderButton("Previous Match", systemImage: "chevron.up") { model.stepSearchMatch(backwards: true) }
            PaneHeaderButton("Next Match", systemImage: "chevron.down") { model.stepSearchMatch(backwards: false) }
        }
        .disabled(state.results.isEmpty)
        FindRefreshButton(state: state, host: model)
    }
}

/// Find in Files on iPad: the shared view with touch-and-hold menus.
struct ProjectFind: View {
    @EnvironmentObject private var model: IPadModel
    @ObservedObject var state: FindInFilesState

    var body: some View {
        FindInFilesContent(
            state: state,
            host: model,
            projectName: model.workspace == nil ? nil : model.projectTitle,
            open: { model.openSearchMatch($0, match: $1, placement: $2) },
            escape: { if model.area.popup?.entry == SmartEntry.findID { model.closePopup() } }
        ) { file, header in
            header.compactContextMenu(highlight: .rounded) {
                if let first = file.matches.first {
                    ContextMenuItem.button("Open First Match", systemImage: "arrow.up.forward.square") {
                        model.openSearchMatch(file, match: first)
                    }
                    ContextMenuItem.button("Open in Pane", systemImage: "rectangle.inset.filled") {
                        model.openSearchMatch(file, match: first, placement: .pane)
                    }
                    ContextMenuItem.button("Open in Background", systemImage: "sidebar.leading") {
                        model.openInBackground([model.entry(for: file.fileURL, isDirectory: false)])
                    }
                    ContextMenuItem.divider
                    ContextMenuItem.openInSplit(edges: [.right, .bottom]) { edge in
                        model.openSearchMatch(file, match: first, placement: .split(edge))
                    }
                    ContextMenuItem.divider
                }
                openFolderItem(file)
            }
        } matchRow: { file, match, row in
            row.compactContextMenu(highlight: .rounded) {
                ContextMenuItem.button("Open", systemImage: "arrow.up.forward.square") {
                    model.openSearchMatch(file, match: match)
                }
                ContextMenuItem.button("Open in Pane", systemImage: "rectangle.inset.filled") {
                    model.openSearchMatch(file, match: match, placement: .pane)
                }
                ContextMenuItem.divider
                ContextMenuItem.openInSplit { edge in model.openSearchMatch(file, match: match, placement: .split(edge)) }
                ContextMenuItem.divider
                openFolderItem(file)
            }
        }
    }

    private func openFolderItem(_ file: SearchFileResult) -> ContextMenuItem {
        .button(
            EditorCommand.openContainingFolder.descriptor.title,
            systemImage: "folder",
            disabled: !model.canOpenContainingFolder(file.fileURL)
        ) {
            model.openContainingFolder(file.fileURL)
        }
    }
}
#endif
