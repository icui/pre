import AppKit
import EditorCore
import PreHostUI
import PreWorkspaceUI
import SwiftUI

/// Closing entries from the sidebar (left swipe, or Close/Hide in the context menu) and
/// undoing it with ⌘Z. The state is `SidebarClose`.
extension WorkspaceWindowModel {
    /// The sidebar's rows for `source` (a `SidebarSource` name), after pin overrides and sidebar closes.
    /// Unsaved and unread files never count toward the row limits.
    func sidebarList(source: String, limitVisibleRows: Bool = true) -> SidebarList {
        var raw = SidebarSource.entries(for: source, folders: folders,
                                        recentFiles: gitFiles, unsaved: unsavedEntries, git: git,
                                        remoteChangeCount: remoteChangeCount, gitHub: gitHub,
                                        terminals: terminalSidebarEntries,
                                        builds: buildSidebarEntries,
                                        chats: chatSidebarEntries)
        let openIDs: Set<SmartEntry.ID>
        if source == SidebarSource.workspace {
            raw = workspaces?.projectEntries(raw, for: self) ?? raw
            let orderedOpen = orderedOpenSidebarEntryIDs
            openIDs = Set(orderedOpen)
            let existingIDs = Set(raw.map(\.id))
            for id in orderedOpen where !existingIDs.contains(id) {
                if let resolved = rawEntry(id: id) {
                    raw.append(resolved)
                }
            }
        } else {
            openIDs = []
        }
        var list = SidebarList(entries: sidebarPins.apply(to: raw), close: sidebarClose)
        if source == SidebarSource.workspace {
            let mode = DynamicSidebarMode(rawValue: settings.string(for: .sidebarOrder)) ?? .groups
            let curated = intelligence.curatedRanking(for: list.recent, in: self, mode: mode)
            list.setRecent(sidebarActivity.sorted(list.recent, mode: mode,
                custom: settings.stringArray(for: .sidebarGroupOrder), heldOrder: heldSidebarOrder,
                limits: limitVisibleRows ? sidebarRowLimits : [:],
                preferredOrder: curated.orderedIDs,
                openIDs: openIDs,
                unlimitedIDs: unsavedEntries.union(unreadEntries),
                priorityIDs: intelligence.limitPriorityIDs))
        }
        return list
    }

    /// Settings › Sidebar row limits per group (negative means unlimited).
    var sidebarRowLimits: [DynamicSidebarGroup: Int] {
        [.files: settings.int(for: .sidebarFileLimit), .folders: settings.int(for: .sidebarFolderLimit),
         .history: settings.int(for: .sidebarHistoryLimit), .commits: settings.int(for: .sidebarCommitLimit),
         .chats: settings.int(for: .sidebarChatLimit)]
    }

    /// What a left swipe on `entryID` reveals instead of closing it straight away.
    func swipeActions(_ entryID: SmartEntry.ID) -> SidebarSwipeActions? {
        guard let entry = entry(id: entryID) else { return nil }
        let isBusy = terminals.session(entryID)?.state == .busy || taskRuns.run(entryID)?.isRunning == true
            || chats.session(entryID).map { $0.isRunning || !backgroundTasks($0).isEmpty } == true
        return SidebarSwipeActions.for(entry, isUnsaved: unsavedEntries.contains(entryID), isBusy: isBusy,
                                       isKept: keepsInSidebar(entry))
    }

    /// The user pinned `entry`, so it has Unpin instead of Close or Hide.
    func keepsInSidebar(_ entry: SmartEntry) -> Bool {
        let isLive = terminals.session(entry.id) != nil || chats.session(entry.id)?.isFinished == false
        return sidebarPins.keeps(entry, isLive: isLive, hasMainFolder: hasMainFolderInSidebar)
    }

    /// Closes `entry`, asking first about an unsaved file (used by context-menu Close and
    /// clean left swipes). True when it closed straight away; false when it asked or can't close.
    @discardableResult
    func closeFromSidebar(_ entry: SmartEntry, bySwipe: Bool) -> Bool {
        if keepsInSidebar(entry) {
            // The swipe's Unpin button: the row moves below the divider.
            if bySwipe { togglePin(entry) }
            return false
        }
        // A past chat or terminal is only hidden, below; History deletes it.
        if let chat = chats.session(entry.id), !chat.isFinished {
            // Closing an active chat finishes it (it moves to past chats) and closes its pane or
            // popup, like a terminal.
            if !bySwipe, chat.isRunning || !backgroundTasks(chat).isEmpty {
                // A swipe has already confirmed; the context menu asks.
                confirmStopChat(entry.id) { [weak self] in
                    withAnimation(Motion.spring) { self?.finishAndCloseChat(entry.id) }
                }
                return false
            } else if bySwipe {
                finishAndCloseChat(entry.id)
            } else {
                withAnimation(Motion.spring) { finishAndCloseChat(entry.id) }
            }
            return true
        }
        if terminals.session(entry.id) != nil {
            // A swipe has already confirmed (or the terminal is idle); the context menu asks.
            if !bySwipe, terminals.session(entry.id)?.state == .busy {
                confirmTerminate([entry.id], scope: .pane) { [weak self] in
                    withAnimation(Motion.spring) { self?.closeTerminal(entry.id) }
                }
                return false
            }
            if bySwipe { closeTerminal(entry.id) } else { withAnimation(Motion.spring) { closeTerminal(entry.id) } }
            return true
        }
        if entry.kind == .build {
            if !bySwipe, taskRuns.run(entry.id)?.isRunning == true {
                confirmTerminate([entry.id], scope: .pane) { [weak self] in
                    withAnimation(Motion.spring) { self?.closeBuildEntryFromSidebar(entry) }
                }
                return false
            }
            if bySwipe {
                let pending = remoteTasks[entry.id] != nil && taskRuns.run(entry.id)?.isRunning == true
                closeBuildEntryFromSidebar(entry)
                return !pending
            } else {
                withAnimation(Motion.spring) { closeBuildEntryFromSidebar(entry) }
            }
            return true
        }
        if entry.kind == .file, unsavedEntries.contains(entry.id),
           let buffer = unsavedBuffers.first(where: { $0.entryID == entry.id }) {
            ask(about: [buffer], scope: .pane) { [weak self] decision in
                guard let self else { return }
                switch decision {
                case .save:
                    if self.save([buffer]) {
                        let target = self.entry(id: buffer.entryID) ?? entry
                        withAnimation(Motion.spring) { self.close(target) }
                    }
                case .discard:
                    self.discardEdits(buffer)
                    withAnimation(Motion.spring) { self.close(entry) }
                case .cancel: break
                }
            }
            return false
        }
        if bySwipe {
            close(entry)
        } else {
            withAnimation(Motion.spring) { close(entry) }
        }
        return true
    }

    /// Finishes an active chat and takes it out of the main area (sidebar Close or left swipe).
    private func finishAndCloseChat(_ id: SmartEntry.ID) {
        clearClosingRow(id)
        finishChat(id) { [weak self] in
            guard let self else { return }
            area.remove(id)
            syncSelection()
        }
    }

    /// Saves an edited file and closes its sidebar entry (inline swipe-left "Save" button).
    /// Returns false if the entry stays: saving failed, or the user pinned it.
    @discardableResult
    func saveAndCloseFromSidebar(_ entry: SmartEntry) -> Bool {
        var target = entry
        if entry.kind == .file,
           let buffer = unsavedBuffers.first(where: { $0.entryID == entry.id }) {
            guard save([buffer]) else { return false }
            target = self.entry(id: buffer.entryID) ?? entry
        }
        if keepsInSidebar(target) { return false }
        withAnimation(Motion.spring) { close(target) }
        return true
    }

    /// Reverts an edited file and closes its sidebar entry (inline swipe-left "Discard" button).
    /// Returns false if the entry stays because the user pinned it.
    func discardAndCloseFromSidebar(_ entry: SmartEntry) -> Bool {
        if entry.kind == .file,
           let buffer = unsavedBuffers.first(where: { $0.entryID == entry.id }) {
            // Nothing is left of a new or deleted file without its edits.
            let hasFile = !buffer.isUntitled && buffer.diskState != .deleted
            discardEdits(buffer)
            if hasFile, keepsInSidebar(entry) { return false }
        }
        withAnimation(Motion.spring) { close(entry) }
        return true
    }

    private func isVisibleInSidebar(_ id: SmartEntry.ID) -> Bool {
        guard !sidebarClose.hidden.contains(id) else { return false }
        if let fixture { return fixture.entries.contains { $0.id == id } }
        return gitEntry(id) != nil || folders.entries.contains { $0.id == id } || recentFiles.index(of: id) != nil
            || terminalSidebarEntries.contains { $0.id == id }
            || chatSidebarEntries.contains { $0.id == id }
            || buildSidebarEntries.contains { $0.id == id }
            || orderedOpenSidebarEntryIDs.contains(id)
    }

    func close(_ entry: SmartEntry) {
        guard isVisibleInSidebar(entry.id) else { return }
        if SmartEntry.isUntitledID(entry.id) {
            if let pane = area.layout.pane(containing: entry.id) { area.close(pane) }
            if area.popup?.entry == entry.id { _ = dismissPopupForEscape() }
            discardUntitledFile(entry.id)
            syncSelection()
            return
        }
        var area = self.area
        var recents = recentFiles
        var close = sidebarClose
        close.close(entry, area: &area, recents: &recents)
        removedReference = nil
        // A left swipe on a reference removes it from the window, not from disk.
        if entry.kind == .referenceFolder, let url = entry.url, let position = removeReference(url) {
            let wasUnpinned = sidebarPins.unpinned.contains(entry.id)
            let orderIndex = sidebarPins.order.firstIndex(of: entry.id)
            sidebarPins.remove(entry.id)
            removedReference = (FileNode.canonical(url), position, wasUnpinned, orderIndex)
        }
        fileModes.removeValue(forKey: entry.id)
        sidebarClose = close
        noteSidebarCloseUndoSequence()
        recentFiles = recents
        self.area = area
        syncSelection()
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
        guard let record = close.undo(area: &area, recents: &recents, preserving: protectedRecentIDs) else { return }
        clearClosingRow(record.entry.id)
        if record.entry.kind == .referenceFolder, let removed = removedReference {
            restoreReference(removed.url, at: removed.index)
            if removed.wasUnpinned {
                sidebarPins.unpin(record.entry.id, defaultPersistent: true)
            } else if let orderIndex = removed.orderIndex {
                sidebarPins.restoreOrderPosition(record.entry.id, at: orderIndex)
            }
        }
        removedReference = nil
        if area.layout.pane(containing: record.entry.id) != nil || area.popup?.entry == record.entry.id {
            sidebarActivity.record(record.entry.id)
            intelligence.recordEntryOpened(record.entry.id)
        }
        withAnimation(Motion.spring) {
            sidebarClose = close
            recentFiles = recents
            self.area = area
            syncSelection()
        }
        // A popup that was closed comes back up.
        if area.popup?.entry == record.entry.id { presentPopup(record.entry) }
    }

    func resetSidebarCloseForSourceChange() {
        sidebarClose = SidebarClose()
        sidebarPins = SidebarPins()
        removedReference = nil
    }
}
