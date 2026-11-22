import AppKit
import EditorCore
import SwiftUI

/// Closing entries from the sidebar (left swipe, or Close/Hide in the context menu) and
/// undoing it with ⌘Z. The state is `SidebarClose`.
extension WorkspaceWindowModel {
    /// The sidebar's rows for `source` (a `SidebarSource` name), after sidebar closes.
    func sidebarList(source: String) -> SidebarList {
        SidebarList(entries: SidebarSource.entries(for: source, folders: folders,
                                                   recentFiles: recentFiles.entries, unsaved: unsavedEntries),
                    close: sidebarClose)
    }

    /// True when closing `entryID` from the sidebar must ask for confirmation first.
    func needsCloseConfirmation(_ entryID: SmartEntry.ID) -> Bool {
        unsavedEntries.contains(entryID)
    }

    /// Closes `entry`, asking first about an unsaved file (used by context-menu Close and
    /// clean left swipes). True when it closed straight away; false when it asked or can't close.
    @discardableResult
    func closeFromSidebar(_ entry: SmartEntry, bySwipe: Bool) -> Bool {
        if entry.kind == .file, unsavedEntries.contains(entry.id), let url = entry.url,
           let buffer = unsavedBuffers.first(where: { $0.url == FileNode.canonical(url) }) {
            ask(about: [buffer], scope: .view) { [weak self] decision in
                guard let self else { return }
                switch decision {
                case .save:
                    if self.save([buffer]) {
                        withAnimation(Motion.layout) { self.close(entry) }
                    }
                case .discard:
                    buffer.revert()
                    withAnimation(Motion.layout) { self.close(entry) }
                case .cancel: break
                }
            }
            return false
        }
        if bySwipe {
            close(entry)
        } else {
            withAnimation(Motion.layout) { close(entry) }
        }
        return true
    }

    /// Saves an edited file and closes its sidebar entry (inline swipe-left "Save" button).
    /// Returns false if saving failed so the entry stays open.
    @discardableResult
    func saveAndCloseFromSidebar(_ entry: SmartEntry) -> Bool {
        if entry.kind == .file, let url = entry.url,
           let buffer = unsavedBuffers.first(where: { $0.url == FileNode.canonical(url) }) {
            guard save([buffer]) else { return false }
        }
        withAnimation(Motion.layout) { close(entry) }
        return true
    }

    /// Reverts an edited file and closes its sidebar entry (inline swipe-left "Discard" button).
    func discardAndCloseFromSidebar(_ entry: SmartEntry) {
        if entry.kind == .file, let url = entry.url,
           let buffer = unsavedBuffers.first(where: { $0.url == FileNode.canonical(url) }) {
            buffer.revert()
        }
        withAnimation(Motion.layout) { close(entry) }
    }

    private func close(_ entry: SmartEntry) {
        let list = sidebarList(source: sourceName)
        let group = entry.isPersistent ? list.visiblePersistent : list.recent
        guard let index = group.firstIndex(where: { $0.id == entry.id }) else { return }
        var area = self.area
        var recents = recentFiles
        var close = sidebarClose
        close.close(entry, index: index, area: &area, recents: &recents)
        removedReference = nil
        // A left swipe on a reference removes it from the window, not from disk.
        if entry.kind == .referenceFolder, let url = entry.url, let position = removeReference(url) {
            removedReference = (FileNode.canonical(url), position)
        }
        sidebarClose = close
        recentFiles = recents
        self.area = area
        syncSelectionAfterClose()
    }

    /// The Undo menu's title while ⌘Z would undo a sidebar close, else nil.
    var sidebarUndoTitle: String? {
        guard let last = sidebarClose.last, undoesSidebarClose else { return nil }
        let verb = last.entry.kind == .referenceFolder ? "Undo Remove " : last.entry.isPersistent ? "Undo Hide " : "Undo Close "
        return verb + last.entry.title
    }

    /// ⌘Z undoes the latest sidebar close whenever no text view has keyboard focus; otherwise
    /// it goes to the focused text.
    var undoesSidebarClose: Bool {
        guard sidebarClose.last != nil else { return false }
        return !(window?.firstResponder is NSTextView)
    }

    func undoSidebarClose() {
        var area = self.area
        var recents = recentFiles
        var close = sidebarClose
        guard let record = close.undo(area: &area, recents: &recents) else { return }
        clearClosingRow(record.entry.id)
        if record.entry.kind == .referenceFolder, let removed = removedReference {
            restoreReference(removed.url, at: removed.index)
        }
        removedReference = nil
        withAnimation(Motion.layout) {
            sidebarClose = close
            recentFiles = recents
            self.area = area
            syncSelectionAfterClose()
        }
        // A popup that was closed comes back up.
        if area.popup?.entry == record.entry.id { presentPopup(record.entry) }
    }

    func resetSidebarCloseForSourceChange() {
        sidebarClose = SidebarClose()
        removedReference = nil
    }

    private func syncSelectionAfterClose() {
        if selection != area.focusedEntry { selection = area.focusedEntry }
    }
}
