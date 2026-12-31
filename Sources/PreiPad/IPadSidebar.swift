#if os(iOS)
import EditorCore
import PreWorkspaceUI
import SwiftUI

/// The sidebar's rows: which entries it lists, their order and limits (Settings › Sidebar), and closing,
/// hiding and restoring them. Uses the Mac's rules from EditorCore.
extension IPadModel {
    var sidebar: SidebarList { sidebarList() }

    /// Without the row limits, for the command palette and Next Unread.
    func sidebarList(limitVisibleRows: Bool = true) -> SidebarList {
        var list = SidebarList(entries: pins.apply(to: unorderedEntries + (workspaces?.sharedEntries(for: self) ?? [])), close: sidebarClose)
        guard workspace != nil else { return list }
        let mode = DynamicSidebarMode(rawValue: settings.string(for: .sidebarOrder)) ?? .groups
        let ranking = rankingRequest(for: list.recent, mode: mode)
        let ranked = CuratedSidebarRanker.rank(ranking)
        rankingReasons = ranked.reasons
        let unsaved = Set(ranking.candidates.filter(\.isUnsaved).map(\.id))
        list.setRecent(sidebarActivity.sorted(
            list.recent, mode: mode, custom: settings.stringArray(for: .sidebarGroupOrder), heldOrder: heldSidebarOrder,
            limits: limitVisibleRows ? sidebarRowLimits : [:], preferredOrder: ranked.orderedIDs,
            openIDs: area.shownEntries, unlimitedIDs: unsaved.union(unreadEntries),
            priorityIDs: Set(ranking.candidates.filter { $0.buildErrorCount > 0 }.map(\.id))))
        return list
    }

    var pinnedEntryDefaults: [SmartEntry] {
        guard let mainEntry else { return [] }
        let changes = git?.changes ?? (gitRepositoryError == nil ? nil : .changes(count: 0))
        return SidebarPins.settingsDefaults(folders: [mainEntry], repository: [changes].compactMap { $0 },
                                            tasks: tasksCatalog.workspace.tasks, extras: [.history()])
    }

    func setPinnedEntry(_ entry: SmartEntry, visible: Bool) {
        withAnimation(reduceMotion ? nil : Motion.spring) {
            if visible {
                pins.pin(entry.id, defaultPersistent: entry.isPersistent)
                sidebarClose.unhide(entry.id)
            } else if entry.isPersistent {
                sidebarClose.hide(entry.id)
            } else {
                pins.unpin(entry.id, defaultPersistent: false)
            }
        }
    }

    func restoreDefaultEntries(_ entry: SmartEntry?) {
        let defaults = pinnedEntryDefaults
        let restored = Set((entry.map { [$0] } ?? defaults).filter(\.isPersistent).map(\.id))
        withAnimation(reduceMotion ? nil : Motion.spring) {
            sidebarClose.unhide { restored.contains($0) }
            pins.restoreSettings(defaults, entry: entry)
        }
    }

    func movePinnedEntry(_ id: SmartEntry.ID, before target: SmartEntry.ID?) {
        withAnimation(reduceMotion ? nil : Motion.spring) {
            _ = pins.reorderPersistent(id, before: target, in: pins.settingsEntries(pinnedEntryDefaults).map(\.id))
        }
    }

    /// Opens Settings at the pinned entries.
    func showPinnedEntrySettings() { showSettings(.sidebar) }

    /// Every entry the sidebar can list, before pins, closes and ranking.
    private var unorderedEntries: [SmartEntry] {
        guard let mainEntry else { return [.home(pinned: true)] + recent.entries.filter { $0.kind != .home } }
        var entries = [mainEntry]
        if let git {
            entries.append(git.changes(remoteCount: remoteChangeCount))
        } else if gitRepositoryError != nil {
            entries.append(.changes(count: 0))
        }
        entries.append(.plan(for: plan.document))
        entries += chats.sidebarEntries + terminalSidebarEntries + taskSidebarEntries
        let commits = git?.commits ?? []
        let commitIDs = Set(commits.map(\.id))
        // An opened commit is also a recent entry; list it once, in history order.
        let opened = recent.entries.filter { !commitIDs.contains($0.id) }
        entries += opened.filter { $0.kind != .commit }.map { entry in
            var entry = entry
            entry.isUnread = unreadEntries.contains(entry.id)
            return entry
        }
        entries += commits + opened.filter { $0.kind == .commit }
        // Tools pinned in Settings may never have been opened, and diffs are listed only while pinned.
        for id in pins.pinned where !entries.contains(where: { $0.id == id }) {
            if let tool = entry(id: id), [.settings, .find, .help, .problems, .tasksEditor, .history, .diff].contains(tool.kind) {
                entries.append(tool)
            }
        }
        return entries
    }

    private var sidebarRowLimits: [DynamicSidebarGroup: Int] {
        [.files: settings.int(for: .sidebarFileLimit), .folders: settings.int(for: .sidebarFolderLimit),
         .history: settings.int(for: .sidebarHistoryLimit),
         .commits: settings.int(for: .sidebarCommitLimit), .chats: settings.int(for: .sidebarChatLimit)]
    }

    private func rankingRequest(for entries: [SmartEntry], mode: DynamicSidebarMode) -> SidebarRankingRequest {
        let snapshot = problems.snapshotForAgent()
        let errors = Dictionary(snapshot.buildErrorSignals.map { (FileNode.canonical($0.fileURL).path, $0) },
                                uniquingKeysWith: { first, _ in first })
        let shown = area.shownEntries
        let focused = area.activeEntry
        var commits = 0
        let candidates = entries.map { entry in
            let signal = entry.url.flatMap { errors[FileNode.canonical($0).path] }
            var gitStatus: String?
            if case .git(let code)? = decorated(entry).badge { gitStatus = code }
            var sequence: Int?
            if entry.kind == .commit {
                sequence = commits
                commits += 1
            }
            return SidebarRankingCandidate(
                id: entry.id, kind: entry.kind, title: entry.title, detail: entry.detail,
                isOpenInMainArea: shown.contains(entry.id), isFocusedInMainArea: focused == entry.id,
                isUnsaved: entry.url.map { buffers[$0]?.isEdited == true } ?? false, gitStatus: gitStatus,
                activityRank: sidebarActivity.rank(for: entry.id), editRecencyRank: editRanks[entry.id] ?? 0,
                closedAt: closedPaneDates[entry.id], buildErrorCount: signal?.errorCount ?? 0,
                buildWarningCount: signal?.warningCount ?? 0, buildTaskLabel: signal?.taskLabel, sequenceIndex: sequence)
        }
        return SidebarRankingRequest(workspaceName: projectTitle, focusedEntryID: focused,
                                     focusedEntryTitle: focused.flatMap { entry(id: $0)?.title },
                                     activeBuildErrorCount: snapshot.errorCount, mode: mode, candidates: candidates)
    }

    /// Keeps rows from moving under the pointer.
    func holdSidebarOrder(_ hold: Bool) {
        if !hold { heldSidebarOrder = nil } else if heldSidebarOrder == nil { heldSidebarOrder = sidebar.recent.map(\.id) }
    }

    /// `entry` as the sidebar shows it: pinned or not.
    func pinned(_ entry: SmartEntry) -> SmartEntry {
        var entry = entry
        entry.isPersistent = pins.isPersistent(entry, hasMainFolder: workspace != nil)
        return entry
    }

    /// What choosing `entry` shows: Chat starts a chat and Configure Task opens the tasks file; others show themselves.
    func launched(_ entry: SmartEntry) -> SmartEntry? {
        switch entry.id {
        case SmartEntry.chatLauncherID:
            sidebarClose.unhide(entry.id)
            return addChat().entry
        case SmartEntry.configureBuildID:
            return workspaceTasksEntry()
        default:
            return entry
        }
    }

    var nextUnreadEntry: SmartEntry? {
        sidebarList(limitVisibleRows: false).visibleEntries.first(where: \.isUnread)
    }

    // MARK: Closing

    /// What a left swipe on a row offers instead of a plain Close.
    func swipeActions(_ entry: SmartEntry) -> SidebarSwipeActions? {
        let chat = chats.session(entry.id)
        let isBusy = terminals.session(entry.id)?.state == .busy || taskRuns.run(entry.id)?.isRunning == true
            || chat?.isRunning == true
        return SidebarSwipeActions.for(entry, isUnsaved: entry.url.map { buffers[$0]?.isEdited == true } ?? false, isBusy: isBusy,
                                       isKept: keepsInSidebar(entry))
    }

    /// The person pinned `entry`, so it has Unpin instead of Close or Hide.
    func keepsInSidebar(_ entry: SmartEntry) -> Bool {
        let isLive = terminals.session(entry.id) != nil || chats.session(entry.id)?.isFinished == false
        return pins.keeps(entry, isLive: isLive, hasMainFolder: workspace != nil)
    }

    /// Saves a file's edits and closes it. It stays open if saving fails.
    func saveAndClose(_ entry: SmartEntry) {
        guard let url = entry.url else { return }
        Task { if await saveAsync(url) { closeEntry(entry.id) } }
    }

    /// Reverts a file's edits and closes it. One the person pinned stays, showing the file on disk.
    func discardAndClose(_ entry: SmartEntry) {
        if let url = entry.url, keepsInSidebar(entry) { return reload(url) }
        if let url = entry.url { dropFileState(at: url) }
        closeEntry(entry.id)
    }

    /// Takes an entry that isn't an active chat or a terminal out of the main area and the sidebar. A pinned one is
    /// hidden until it is opened again; ⌘Z undoes either.
    func closeInSidebar(_ id: SmartEntry.ID) {
        guard let entry = entry(id: id).map(pinned) else { return removeFromLayout(id) }
        forgetTaskRun(id)
        if entry.kind == .build, !SmartEntry.isConfiguredTaskID(id) { return removeFromLayout(id) }
        // A commit stays in the history the sidebar lists, so it has to be hidden instead.
        if entry.kind == .commit { recent.remove(id) }
        var area = area, recent = recent, close = sidebarClose
        close.close(entry, area: &area, recents: &recent)
        withAnimation(reduceMotion ? nil : Motion.spring) {
            self.area = area
            self.recent = recent
            sidebarClose = close
        }
        unreadEntries.removeAll { $0 == id }
        undoManager?.removeAllActions(withTarget: self)
        undoManager?.registerUndo(withTarget: self) { model in
            MainActor.assumeIsolated { model.undoSidebarClose() }
        }
        undoManager?.setActionName((entry.isPersistent ? "Hide " : "Close ") + entry.title)
    }

    private func undoSidebarClose() {
        var area = area, recent = recent, close = sidebarClose
        guard let record = close.undo(area: &area, recents: &recent,
                                      preserving: area.shownEntries.union(pins.pinned)) else { return }
        withAnimation(reduceMotion ? nil : Motion.spring) {
            self.area = area
            self.recent = recent
            sidebarClose = close
        }
        if area.shownEntries.contains(record.entry.id) { self.record(record.entry) }
    }
}

/// Asks whether to stop the running reply of a chat that is being closed or finished.
struct IPadCloseChatModifier: ViewModifier {
    @EnvironmentObject private var model: IPadModel

    func body(content: Content) -> some View {
        content.alert("Stop the reply in “\(model.closingChat?.title ?? "")”?",
                      isPresented: Binding(get: { model.closingChat != nil }, set: { if !$0 { model.closingChat = nil } }),
                      presenting: model.closingChat) { chat in
            Button("Stop", role: .destructive) {
                if chat.keepsPane { model.finishChat(chat.id) } else { model.closeEntry(chat.id, confirmed: true) }
            }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("Closing the chat stops the running reply. The chat moves to past chats.")
        }
    }
}

/// Asks before closing panes ends the terminal commands, replies or tasks running in them.
struct IPadClosePanesModifier: ViewModifier {
    @EnvironmentObject private var model: IPadModel

    func body(content: Content) -> some View {
        content.alert(title, isPresented: Binding(get: { !model.closingPanes.isEmpty }, set: { if !$0 { model.closingPanes = [] } }),
                      presenting: model.closingPanes.isEmpty ? nil : model.closingPanes) { panes in
            Button(panes.allSatisfy(Self.isChat) ? "Stop" : "Terminate", role: .destructive) {
                for closing in panes { model.finishClosing(closing, confirmed: true) }
            }
            Button("Cancel", role: .cancel) {}
        } message: { panes in
            if panes.count > 1 {
                Text("Closing these panes ends what is running in them:\n" + panes.map(\.entry.title).joined(separator: "\n"))
            } else if panes.allSatisfy(Self.isChat) {
                Text("Closing the chat stops the running reply. The chat moves to past chats.")
            } else {
                Text("Closing it ends the running command. To keep it running, use Minimize to Sidebar.")
            }
        }
    }

    private static func isChat(_ closing: IPadModel.ClosingPane) -> Bool { closing.entry.kind == .chat }

    private var title: String {
        guard let first = model.closingPanes.first else { return "" }
        if model.closingPanes.count > 1 { return "Stop running work in \(model.closingPanes.count) panes?" }
        return Self.isChat(first) ? "Stop the reply in “\(first.entry.title)”?"
            : "Terminate the running process in “\(first.entry.title)”?"
    }
}

/// Asks whether to save an edited file that is being closed from the sidebar.
struct IPadCloseUnsavedModifier: ViewModifier {
    @EnvironmentObject private var model: IPadModel

    func body(content: Content) -> some View {
        let prompt = model.closingUnsaved.flatMap { UnsavedChanges.prompt(for: [$0.title], scope: .pane) }
        content.alert(prompt?.message ?? "",
                      isPresented: Binding(get: { model.closingUnsaved != nil },
                                           set: { if !$0 { model.closingUnsaved = nil } }),
                      presenting: model.closingUnsaved) { file in
            Button("Save") { model.saveAndClose(file) }
            Button("Discard", role: .destructive) { model.discardAndClose(file) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text(prompt?.information ?? "")
        }
    }
}
#endif
