import AppKit
import EditorCore
import PreWorkspaceUI
import SwiftUI

/// Terminal sessions in a window (PLAN step 13): opening, closing and their sidebar state.
extension WorkspaceWindowModel {
    /// The sidebar's terminal rows: sessions, or the Terminal entry while none runs.
    var terminalSidebarEntries: [SmartEntry] {
        guard mainFolder != nil else { return [] }
        let entries = terminals.sidebarEntries.map { entry -> SmartEntry in
            guard entry.id == SmartEntry.terminalLauncherID,
                  runDestinationPreference.host != .thisMac else { return entry }
            var copy = entry
            copy.detail = runDestinationPreference.title
            return copy
        }
        return entries + terminalHistory.map(\.entry)
    }

    func newTerminal(in directory: URL? = nil, splitting edge: MainAreaLayout.Edge? = nil, asPopup: Bool? = nil) {
        if directory == nil, case .remote(let hostID, let hostName) = runDestinationPreference.host {
            newRemoteTerminal(on: hostID, hostName: hostName, worktree: runDestinationPreference.worktree, splitting: edge, asPopup: asPopup)
            return
        }
        newLocalTerminal(in: directory, splitting: edge, asPopup: asPopup)
    }

    func newLocalTerminal(in directory: URL? = nil, splitting edge: MainAreaLayout.Edge? = nil, asPopup: Bool? = nil) {
        guard let session = addLocalTerminal(in: directory) else { return }
        show(session.id, splitting: edge, asPopup: asPopup)
    }

    /// Starts a shell without showing it.
    func addLocalTerminal(in directory: URL? = nil) -> TerminalSession? {
        guard let folder = directory ?? mainFolder else { NSSound.beep(); return nil }
        let launch = TerminalLaunch.shell(environment: AppEnvironmentStore.shared.effectiveEnvironment,
                                          workingDirectory: folder,
                                          fallbackShell: ShellEnvironment.defaultUserShell())
        let session = terminals.add(shell: launch.executable, workingDirectory: folder)
        start(session, launch: launch)
        return session
    }

    /// Runs a shell command line in a new terminal (`$ swift build` in the input box; tasks
    /// and agent sign-in use it too). The terminal stays listed, Exited with its code, when
    /// the command ends on its own. `workingDirectory` defaults to the main folder.
    @discardableResult
    func runInTerminal(_ command: String, workingDirectory: URL? = nil,
                       environmentAdditions: [String: String] = [:], show shows: Bool = true) -> SmartEntry.ID? {
        guard let folder = workingDirectory ?? mainFolder else { NSSound.beep(); return nil }
        let launch = commandLaunch(command, in: folder, environmentAdditions: environmentAdditions)
        let session = terminals.add(shell: launch.executable, workingDirectory: folder, command: command)
        commandAdditions[session.id] = environmentAdditions
        start(session, launch: launch)
        if shows { show(session.id) }
        return session.id
    }

    /// The same, for an executable and its arguments, each passed through exactly.
    @discardableResult
    func runInTerminal(executable: String, arguments: [String], workingDirectory: URL? = nil,
                       environmentAdditions: [String: String] = [:]) -> SmartEntry.ID? {
        runInTerminal(TerminalLaunch.quote([executable] + arguments), workingDirectory: workingDirectory,
                      environmentAdditions: environmentAdditions)
    }

    /// Rerun on an exited command terminal: the same command, folder and environment
    /// additions, in the same entry and pane, with a fresh screen.
    func rerunTerminal(_ id: SmartEntry.ID) {
        guard let session = terminals.session(id), let command = session.command, !session.isRunning else { return }
        terminalControllers.removeValue(forKey: id)?.close()
        terminals.setState(.busy, for: id)
        start(session, launch: commandLaunch(command, in: session.workingDirectory,
                                             environmentAdditions: commandAdditions[id] ?? [:]))
        if area.layout.pane(containing: id) != nil || area.popup?.entry == id { focusTerminal(id) }
    }

    private func commandLaunch(_ command: String, in folder: URL, environmentAdditions: [String: String]) -> TerminalLaunch {
        let environment = AppEnvironmentStore.shared.effectiveEnvironment.merging(environmentAdditions) { $1 }
        return TerminalLaunch.command(command, environment: environment, workingDirectory: folder,
                                      fallbackShell: ShellEnvironment.defaultUserShell())
    }

    private func start(_ session: TerminalSession, launch: TerminalLaunch) {
        let id = session.id
        let controller = TerminalController(id: id, title: session.title)
        controller.configureLinks(workingDirectory: session.workingDirectory, singleClick: false)
        controller.onOpenLink = { [weak self] link in
            self?.openProblemLocation(link.fileURL, line: link.line, column: link.column, showsProblems: true)
        }
        controller.stateChanged = { [weak self] state in
            self?.terminals.setState(state, for: id)
        }
        controller.exited = { [weak self, weak controller] code in
            guard let self, let controller, self.terminalControllers[id] === controller,
                  let session = self.terminals.session(id) else { return }
            self.terminals.setState(.exited(code), for: id)
            if let command = session.command { self.nameTerminal(session, commands: command) }
            if session.removedOnExit {
                // A shell the user ends leaves the sidebar (DESIGN.md Terminal lifetime).
                withAnimation(Motion.spring) { self.closeTerminal(id) }
            }
        }
        terminalControllers[id] = controller
        observeChatSelection(controller)
        controller.view.optionAsMetaKey = settings.bool(for: .terminalOptionAsMeta)
        if let root = mainFolder, session.workingDirectory.path == root.path ||
            session.workingDirectory.path.hasPrefix(root.path + "/") {
            controller.direct.window = self
        }
        controller.start(launch, pollsForeground: session.command == nil)
    }

    /// Workspace › Show Terminal (⌘J, ⌃`, ⌥⌘J for popup): in a terminal, goes back to where it was
    /// shown from; otherwise shows and focuses the last-used terminal (a shell before a finished
    /// command), or opens a new one when there is none.
    func showTerminal(asPopup: Bool? = nil) {
        if focusedTerminalID != nil {
            if let back = showTerminalReturn, back.entry != focusedTerminalID, let entry = entry(id: back.entry) {
                showTerminalReturn = nil
                if area.popups.contains(where: { $0.entry == back.entry }) {
                    openFromView(entry)
                } else {
                    open(entry)
                }
                let responder = back.responder
                DispatchQueue.main.async { [weak self] in
                    guard let window = self?.window, let view = responder as? NSView, view.window === window else { return }
                    window.makeFirstResponder(view)
                }
            }
            return
        }
        let from = area.activeEntry
        let responder = window?.firstResponder
        // Running terminals only: a finished command isn't brought back; a new shell starts.
        let candidates = terminals.active
        let target = candidates.first { $0.id == lastTerminalID && $0.command == nil }
            ?? candidates.last { $0.command == nil }
            ?? candidates.first { $0.id == lastTerminalID }
            ?? candidates.last
        if let target { show(target.id, asPopup: asPopup) } else { newTerminal(asPopup: asPopup) }
        showTerminalReturn = from.map { ($0, responder) }
    }

    func show(_ id: SmartEntry.ID, splitting edge: MainAreaLayout.Edge? = nil, asPopup: Bool? = nil) {
        guard let session = terminals.session(id) else { return }
        showSession(session.entry, launcher: SmartEntry.terminalLauncherID, splitting: edge, asPopup: asPopup)
        focusTerminal(id)
    }

    /// Keeps chat suggestions and Use Again in step with the terminal's selection, as editors do.
    func observeChatSelection(_ controller: TerminalController) {
        let id = controller.id
        controller.view.onSelectionChanged = { [weak self, weak controller] in
            guard let self, let view = controller?.view else { return }
            if let text = view.selectedText, let entry = self.entry(id: id),
               let context = self.outputSelectionChatContext(entry, text: text) {
                self.lastChatSelection = context
            }
            if !self.chatComposers.isEmpty { self.objectWillChange.send() }
        }
    }

    var focusedTerminal: TerminalController? {
        focusedTerminalID.flatMap { terminalControllers[$0] ?? taskControllers[$0] }
    }

    /// The current local working directory for a live or archived local terminal (nil for host terminals),
    /// remapped under `mainFolder` when the workspace path goes through a symlink.
    func terminalDirectory(for id: SmartEntry.ID, refresh: Bool = false) -> URL? {
        let raw: URL?
        if let controller = terminalControllers[id] {
            guard controller.remote == nil else { return nil }
            if refresh { controller.refreshDirectory() }
            raw = controller.directory ?? terminals.session(id)?.workingDirectory
        } else if let session = terminals.session(id), session.host == nil {
            raw = session.workingDirectory
        } else if let history = terminalHistory.first(where: { $0.id == id }), history.hostID == nil {
            raw = history.directory
        } else {
            raw = nil
        }
        return raw.map { TerminalSession.mappedDirectory($0, workspaceRoot: mainFolder) }
    }

    /// Gives the terminal keyboard focus once its view is in the window.
    func focusTerminal(_ id: SmartEntry.ID, attempt: Int = 0) {
        guard let view = terminalControllers[id]?.view else { return }
        if let window = view.window, window == self.window {
            window.makeFirstResponder(view)
        } else if attempt < 10 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
                self?.focusTerminal(id, attempt: attempt + 1)
            }
        }
    }

    /// Ends the shell and removes its panes. A pane close can reopen the saved transcript.
    func closeTerminal(_ id: SmartEntry.ID, rememberingPane pane: MainAreaLayout.PaneID? = nil) {
        if terminals.session(id)?.host != nil { return endHostTerminal(id) }
        if let controller = terminalControllers[id], let session = terminals.session(id),
           settings.int(for: .terminalHistoryLimit) > 0 {
            let exitCode: Int32? = if case .exited(let code) = session.state { code } else { nil }
            controller.refreshDirectory()
            let record = TerminalHistory(id: session.historyID, title: session.title, command: session.command,
                shell: controller.shell, directory: controller.directory ?? session.workingDirectory,
                started: controller.started, exitCode: exitCode, buffer: controller.view.getTerminal().getBufferAsData())
            // The archive takes the terminal's rank and held row, so it shows as the latest past terminal.
            sidebarActivity.transfer(from: id, to: record.id)
            heldSidebarOrder = heldSidebarOrder?.map { $0 == id ? record.id : $0 }
            updateTerminalHistory(adding: record)
            let commands = session.command ?? record.shellCommands.joined(separator: "\n")
            nameTerminal(session, commands: commands)
            if let pane, layout.entry(in: pane) == id, terminalHistory.contains(where: { $0.id == record.id }) {
                rememberClosedPane(pane, reopening: record.id)
            }
        }
        terminalControllers.removeValue(forKey: id)?.close()
        commandAdditions.removeValue(forKey: id)
        removeTerminalEntry(id)
    }

    func removeTerminalEntry(_ id: SmartEntry.ID) {
        guard terminals.session(id) != nil else { return }
        clearClosingRow(id)
        var area = self.area
        area.remove(id)
        terminals.remove(id)
        self.area = area
        syncSelection()
    }

    private func nameTerminal(_ session: TerminalSession, commands: String) {
        guard !session.requestedTitle, !commands.isEmpty, settings.bool(for: .intelligenceEnabled),
              intelligenceAvailability.isAvailable else { return }
        terminals.markTitleRequested(session.id)
        let provider = intelligenceProvider
        Task { [weak self] in
            let title = await Task.detached(priority: .utility) { await provider.generateTerminalTitle(commands: commands) }.value
            guard let self, let title, self.settings.bool(for: .intelligenceEnabled) else { return }
            self.pendingTerminalTitles[session.historyID] = title
            if self.heldSidebarOrder == nil { self.applyPendingTerminalTitles() }
        }
    }

    func applyPendingTerminalTitles() {
        let pending = pendingTerminalTitles
        pendingTerminalTitles.removeAll()
        guard settings.bool(for: .intelligenceEnabled) else { return }
        let archived = pending.filter { !terminals.rename(historyID: $0.key, title: $0.value) }
        if !archived.isEmpty { updateTerminalHistory(titles: archived) }
    }

    func updateTerminalHistory(adding record: TerminalHistory? = nil, removing removedID: String? = nil, titles: [String: String] = [:]) {
        guard let mainFolder else { return }
        do {
            let updated = try TerminalHistory.update(main: mainFolder, adding: record, removing: removedID, titles: titles,
                limit: settings.int(for: .terminalHistoryLimit), keepOutOfGit: keepsDotPreOutOfGit)
            if updated != terminalHistory {
                let removed = Set(terminalHistory.map(\.id)).subtracting(updated.map(\.id))
                terminalHistory = updated
                if !removed.isEmpty {
                    area.prune { !removed.contains($0) }
                    sidebarPins.prune { !removed.contains($0) }
                    syncSelection()
                }
            }
            terminalHistoryError = nil
        } catch {
            terminalHistoryError = "Terminal history: " + error.localizedDescription
        }
    }

    /// The window is closing or Pre is quitting. Host terminals only detach: they keep running,
    /// and stay listed and in their panes for next time.
    func closeAllTerminals() {
        for session in terminals.sessions {
            if session.host == nil { closeTerminal(session.id) } else { terminalControllers[session.id]?.close() }
        }
    }

    var busyTerminals: [TerminalSession] { terminals.busyHere }

    /// Asks before ending running terminal commands, running tasks or chats' background work. `terminate` runs only on confirmation.
    func confirmTerminate(_ ids: [SmartEntry.ID], scope: UnsavedChanges.Scope, terminate: @escaping () -> Void) {
        let busyTerminalTitles = terminals.busy.filter { ids.contains($0.id) }.map(\.title)
        let runningTaskTitles = taskRuns.running.filter { ids.contains($0.id) }.map(\.title)
        let chatTitles = chatsWithBackgroundTasks.filter { ids.contains($0.id) }.map(\.title)
        let titles = busyTerminalTitles + runningTaskTitles + chatTitles
        guard !titles.isEmpty else { return terminate() }
        let alert = Self.terminateAlert(for: titles, scope: scope)
        if let window {
            alert.beginSheetModal(for: window) { if $0 == .alertFirstButtonReturn { terminate() } }
        } else if alert.runModal() == .alertFirstButtonReturn {
            terminate()
        }
    }

    static func terminateAlert(for titles: [String], scope: UnsavedChanges.Scope) -> NSAlert {
        let alert = NSAlert()
        alert.alertStyle = .warning
        if titles.count == 1 {
            alert.messageText = "Terminate the running process in “\(titles[0])”?"
        } else {
            alert.messageText = "Terminate \(titles.count) running processes?"
        }
        let them = titles.count == 1 ? "it" : "them"
        switch scope {
        case .pane: alert.informativeText = "Closing it ends the running command."
        case .window: alert.informativeText = "Closing this window ends \(them)."
        case .app: alert.informativeText = "Quitting Pre ends \(them)."
        }
        let terminate = alert.addButton(withTitle: scope == .app ? "Quit" : "Terminate")
        terminate.hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
        return alert
    }
}
