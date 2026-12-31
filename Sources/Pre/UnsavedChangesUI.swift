import AppKit
import EditorCore
import PreHostUI
import PreWorkspaceUI
import SwiftUI

/// Saving and the save/discard/cancel prompts for closing a pane, a window or the app.
extension WorkspaceWindowModel {
    enum Decision { case save, discard, cancel }

    /// The buffer File › Save acts on: the text view with keyboard focus, else the popup's
    /// file, else the focused pane's.
    var activeBuffer: FileBuffer? {
        let buffers = openBuffers
        if let responder = window?.firstResponder as? NSTextView,
           let buffer = buffers.first(where: { $0.textView === responder }) {
            return buffer
        }
        guard let entry = area.activeEntry.flatMap(entry(id:)), entry.kind == .file else { return nil }
        if let url = entry.url {
            return buffers.first { !$0.isUntitled && $0.url == FileNode.canonical(url) }
        }
        return buffers.first { $0.untitledID == entry.id }
    }

    var unsavedBuffers: [FileBuffer] {
        openBuffers.filter(\.isDirty).sorted { $0.displayName < $1.displayName }
    }

    /// File › Save (⌘S).
    func saveActive() {
        guard let buffer = activeBuffer else { NSSound.beep(); return }
        _ = save([buffer])
    }

    /// The file Edit › Undo and Redo act on when no text has keyboard focus (for example after
    /// a click on a sidebar row): the focused pane's. SwiftUI's hosting view gives non-text
    /// responders its own empty undo manager and never asks the window delegate, so the
    /// standard action would find nothing to undo. Nil while text has focus: then the
    /// standard action goes to that text.
    var unfocusedUndoBuffer: FileBuffer? {
        if window?.firstResponder is NSTextView { return nil }
        return activeBuffer
    }

    /// File › Save All.
    func saveAll() {
        let unsaved = unsavedBuffers
        if unsaved.isEmpty { NSSound.beep() } else { _ = save(unsaved) }
    }

    /// Saves each buffer, stopping at the first failure or cancelled save panel. True if all were saved.
    func save(_ buffers: [FileBuffer]) -> Bool {
        for buffer in buffers {
            if let untitledID = buffer.untitledID {
                guard let destination = chooseSaveDestination(for: buffer) else { return false }
                do {
                    try buffer.saveAs(to: destination)
                    promoteUntitledBuffer(untitledID, buffer: buffer, to: destination)
                } catch {
                    let alert = NSAlert(error: error)
                    alert.messageText = "Couldn't save \(destination.lastPathComponent)."
                    if let window { alert.beginSheetModal(for: window) } else { alert.runModal() }
                    return false
                }
                continue
            }
            do {
                try buffer.save()
            } catch {
                let alert = NSAlert(error: error)
                alert.messageText = "Couldn't save \(buffer.displayName)."
                if let window { alert.beginSheetModal(for: window) } else { alert.runModal() }
                return false
            }
        }
        return true
    }

    private func chooseSaveDestination(for buffer: FileBuffer) -> URL? {
        let panel = NSSavePanel()
        panel.directoryURL = buffer.defaultSaveDirectory ?? mainFolder
        panel.nameFieldStringValue = buffer.displayName
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        return FileNode.canonical(url)
    }

    /// View › Layout › Close Split (⌥⇧⌘W): closes the pane and removes its slot from the split layout
    /// without leaving an empty pane behind.
    func requestCloseSplit(_ pane: MainAreaLayout.PaneID? = nil) {
        guard area.layout.slots.count > 1,
              let pane = pane ?? area.layout.focusedPane else { return }
        withAnimation(Motion.spring) {
            requestClosePane(pane, collapseSlot: true)
        }
    }

    /// File › Close Other Panes (⌥⌘W): closes every pane but the focused one, each as ⌘W would.
    /// Panes that need a question (unsaved file, running command or reply) ask in turn, since
    /// the window queues their sheets; Cancel keeps just that pane.
    func requestCloseOtherPanes() {
        guard let kept = area.layout.focusedPane else { return }
        for pane in area.layout.slots.map(\.pane) where pane != kept { requestClosePane(pane, collapseSlot: true) }
    }

    /// Closes a pane (× or ⌘W) and ends or resets what it shows (`PaneCloseAction`): a terminal
    /// or chat ends, a task stops and clears, a persistent pane starts fresh next time, and
    /// unsaved work asks first. − (Minimize to Sidebar) is the way to keep things as they are.
    func requestClosePane(_ pane: MainAreaLayout.PaneID? = nil, collapseSlot: Bool = false) {
        guard let pane = pane ?? area.layout.focusedPane else { return }
        guard let id = area.layout.entry(in: pane), let entry = entry(id: id) else {
            return closePane(pane, collapseSlot: collapseSlot)
        }
        let close = { [weak self] in withAnimation(Motion.spring) { self?.closePane(pane, collapseSlot: collapseSlot) } }
        switch PaneCloseAction.for(entry, paneCloseContext(entry)) {
        case .closePane:
            closePane(pane, collapseSlot: collapseSlot)
        case .saveOrDiscard:
            if entry.kind == .tasksEditor {
                askAboutTaskDrafts { [weak self] in self?.resetViewState(entry); close() }
                return
            }
            guard let buffer = unsavedBuffers.first(where: { $0.entryID == id })
            else { return closePane(pane, collapseSlot: collapseSlot) }
            ask(about: [buffer], scope: .pane) { [weak self] decision in
                guard let self else { return }
                switch decision {
                case .save: if self.save([buffer]) { self.closePane(pane, collapseSlot: collapseSlot) }
                case .discard: self.discardEdits(buffer); self.closePane(pane, collapseSlot: collapseSlot)
                case .cancel: break
                }
            }
        case .reset:
            resetViewState(entry)
            closePane(pane, collapseSlot: collapseSlot)
        case .endTerminal:
            confirmTerminate([id], scope: .pane) { [weak self] in
                withAnimation(Motion.spring) {
                    self?.closeTerminal(id, rememberingPane: pane)
                    if collapseSlot { self?.area.close(pane, collapseSlot: true) }
                }
            }
        case .finishChat:
            confirmStopChat(id) { [weak self] in
                self?.finishChat(id) { [weak self] in
                    // An empty chat is already gone from its pane; Close Split still removes the slot.
                    let shown = self?.area.layout.entry(in: pane)
                    if shown == id || (shown == nil && collapseSlot) { close() }
                }
            }
        case .resetTask:
            confirmTerminate([id], scope: .pane) { [weak self] in
                self?.afterTaskStopForClose(id) { window in
                    window.resetConfiguredTask(id)
                    if window.area.layout.entry(in: pane) == id { close() }
                }
            }
        case .endTaskRun:
            confirmTerminate([id], scope: .pane) { [weak self] in
                self?.afterTaskStopForClose(id) { window in
                    let collapse = collapseSlot && window.area.layout.entry(in: pane) == id
                    withAnimation(Motion.spring) {
                        window.closeTaskRun(id)
                        if collapse { window.area.close(pane, collapseSlot: true) }
                    }
                }
            }
        }
    }

    func paneCloseContext(_ entry: SmartEntry) -> PaneCloseAction.Context {
        let id = entry.id
        if let session = terminals.session(id) {
            return .init(isBusy: session.state == .busy, isLive: true)
        }
        if let chat = chats.session(id) {
            return .init(isBusy: chat.isRunning || !backgroundTasks(chat).isEmpty, isLive: !chat.isFinished)
        }
        if entry.kind == .build, let run = taskRuns.run(id) {
            return .init(isBusy: run.isRunning, isLive: true)
        }
        if entry.kind == .tasksEditor { return .init(isUnsaved: tasksEditorState.hasUnsavedChanges) }
        return .init(isUnsaved: unsavedEntries.contains(id))
    }

    /// Puts a persistent pane's state back to how a fresh window shows it.
    func resetViewState(_ entry: SmartEntry) {
        switch entry.kind {
        case .mainFolder, .referenceFolder, .folder:
            if let url = entry.url { resetExplorer(for: url) }
        case .changes:
            commitMessage = ""
            clearAutoCommitMessage()
            commitOptions = .remembered
            gitActionError = nil
        case .worktrees:
            if !worktreeCreationState.isCreating {
                worktreeCreationState.isPresented = false
                worktreeCreationState.validationError = nil
            }
        case .find: findViewState.reset()
        case .history: historyViewState.reset()
        case .github: gitHubViewState.reset()
        case .settings: settingsViewState.reset()
        case .help:
            guideLibrary.filter = ""
            guideLibrary.selection = nil
        case .tasksEditor: tasksEditorState.reset()
        default: break
        }
    }

    /// The task editor has unsaved drafts: Save, Discard or Cancel; `proceed` runs after Save or Discard.
    private func askAboutTaskDrafts(proceed: @escaping () -> Void) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Save changes to your tasks?"
        alert.informativeText = "Closing the task editor discards edits you haven't saved."
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Discard").hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
        let handle: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            guard let self else { return }
            switch response {
            case .alertFirstButtonReturn:
                if self.saveTasksEditor(scope: self.tasksEditorState.scope) { proceed() }
            case .alertSecondButtonReturn: proceed()
            default: break
            }
        }
        if let window { alert.beginSheetModal(for: window, completionHandler: handle) } else { handle(alert.runModal()) }
    }

    /// Before the window closes: true to close now; otherwise `proceed` runs once the person
    /// has saved or discarded (a cancel never calls it).
    func confirmWindowClose(proceed: @escaping () -> Void) -> Bool {
        let unsaved = unsavedBuffers
        // Remote builds belong to the host and detach cleanly when the window closes.
        let busy = busyTerminals.map(\.id)
            + runningTaskRuns.filter { $0.host == .thisMac }.map(\.id)
            + chatsWithBackgroundTasks.map(\.id)
        guard !unsaved.isEmpty || !busy.isEmpty else { return true }
        // Then running terminal commands and tasks, once the files are dealt with.
        let confirmTerminals = { [weak self] (proceed: @escaping () -> Void) in
            guard let self else { return }
            // The unsaved-changes sheet is still attached while its handler runs.
            DispatchQueue.main.async {
                self.confirmTerminate(busy, scope: .window, terminate: proceed)
            }
        }
        guard !unsaved.isEmpty else {
            confirmTerminate(busy, scope: .window, terminate: proceed)
            return false
        }
        ask(about: unsaved, scope: .window) { [weak self] decision in
            guard let self else { return }
            switch decision {
            case .save: if self.save(unsaved) { busy.isEmpty ? proceed() : confirmTerminals(proceed) }
            case .discard:
                // Drafts go only once the window really closes; cancelling at the terminal
                // prompt leaves the edits open, and their drafts with them.
                let discard = {
                    unsaved.forEach { $0.discardDraft() }
                    proceed()
                }
                busy.isEmpty ? discard() : confirmTerminals(discard)
            case .cancel: break
            }
        }
        return false
    }

    /// A sheet on the window, or app-modal without one. Buttons follow the system order:
    /// Save (Return), Cancel (Escape), Don't Save (⌘D).
    func ask(about buffers: [FileBuffer], scope: UnsavedChanges.Scope, decided: @escaping (Decision) -> Void) {
        guard let alert = Self.alert(for: buffers, scope: scope) else { return decided(.discard) }
        if let window {
            alert.beginSheetModal(for: window) { decided(Self.decision($0)) }
        } else {
            decided(Self.decision(alert.runModal()))
        }
    }

    static func alert(for buffers: [FileBuffer], scope: UnsavedChanges.Scope) -> NSAlert? {
        guard let prompt = UnsavedChanges.prompt(for: buffers.map(\.displayName), scope: scope) else { return nil }
        let alert = NSAlert()
        alert.messageText = prompt.message
        alert.informativeText = prompt.information
        alert.addButton(withTitle: prompt.saveTitle)
        alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
        let discard = alert.addButton(withTitle: prompt.discardTitle)
        discard.keyEquivalent = "d"
        discard.keyEquivalentModifierMask = .command
        discard.hasDestructiveAction = true
        return alert
    }

    static func decision(_ response: NSApplication.ModalResponse) -> Decision {
        switch response {
        case .alertFirstButtonReturn: .save
        case .alertThirdButtonReturn: .discard
        default: .cancel
        }
    }
}

/// Sits in front of SwiftUI's window delegate to ask before a window with unsaved files
/// closes. Everything else is forwarded to the original delegate.
@MainActor
final class WindowCloseGuard: NSObject, NSWindowDelegate {
    weak var original: NSWindowDelegate?
    weak var model: WorkspaceWindowModel?
    private var approved = false
    /// Installs the guard once; SwiftUI keeps its delegate as `original`.
    static func install(on window: NSWindow, model: WorkspaceWindowModel) {
        if let guardian = window.delegate as? WindowCloseGuard {
            guardian.model = model
            return
        }
        let guardian = WindowCloseGuard()
        guardian.original = window.delegate
        guardian.model = model
        model.closeGuard = guardian // `NSWindow.delegate` is weak
        window.delegate = guardian
    }

    override func responds(to selector: Selector!) -> Bool {
        super.responds(to: selector) || (original?.responds(to: selector) ?? false)
    }

    override func forwardingTarget(for selector: Selector!) -> Any? {
        original?.responds(to: selector) == true ? original : super.forwardingTarget(for: selector)
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        let originalAllows = { self.original?.windowShouldClose?(sender) ?? true }
        if approved { approved = false; return originalAllows() }
        guard let model else { return originalAllows() }
        // Finish edits and running work in hidden checkouts before closing their shared window.
        if let other = model.workspaces?.all.first(where: {
            $0 !== model && ($0.checkoutHasEdits || !$0.busyTerminals.isEmpty ||
                $0.runningTaskRuns.contains { $0.host == .thisMac } || !$0.chatsWithBackgroundTasks.isEmpty)
        }) {
            model.workspaces?.show(other)
            let alert = NSAlert()
            alert.messageText = "This workspace still has unsaved edits or running work."
            alert.informativeText = "Save or discard edits and finish running work, then close the window again."
            alert.beginSheetModal(for: sender)
            return false
        }
        let closeNow = model.confirmWindowClose { [weak self, weak sender] in
            // The sheet is still attached while its handler runs, and a window with a
            // sheet refuses to close: close on the next turn of the run loop.
            DispatchQueue.main.async {
                self?.approved = true
                sender?.performClose(nil)
            }
        }
        return closeNow ? originalAllows() : false
    }
}

/// Quitting asks once about every window's unsaved files and defers termination until
/// active workspace process groups finish cancelling so no child processes are orphaned.
final class PreAppDelegate: NSObject, NSApplicationDelegate {
    @MainActor private var isCancellingForQuit = false

    var workspaceWindowAction: OpenWindowAction?

    /// Finder, the Dock and the `pre` shell command: folders open as workspace windows, files in
    /// the window whose folder holds them. Deferred a turn so a cold launch has its window action.
    func application(_ application: NSApplication, open urls: [URL]) {
        DispatchQueue.main.async { [weak self] in
            guard let workspaceWindowAction = self?.workspaceWindowAction else { return }
            WorkspaceRegistry.shared.openFromOutside(urls.filter(\.isFileURL), openWindow: workspaceWindowAction)
        }
    }

    /// Lists File › Open Recent's workspace folders in the Dock icon's menu.
    @MainActor func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        let urls = WorkspaceRegistry.shared.recents.urls
        guard !urls.isEmpty else { return nil }
        let menu = NSMenu()
        for url in urls {
            let item = NSMenuItem(title: url.lastPathComponent, action: #selector(openRecentFromDock(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = url
            item.toolTip = (url.path as NSString).abbreviatingWithTildeInPath
            menu.addItem(item)
        }
        return menu
    }

    @MainActor @objc private func openRecentFromDock(_ sender: NSMenuItem) {
        guard let url = sender.representedObject as? URL, let workspaceWindowAction else { return }
        let registry = WorkspaceRegistry.shared
        NSApp.activate()
        registry.open(url, from: registry.activeWindow, openWindow: workspaceWindowAction)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        MainActor.assumeIsolated {
            AppEnvironmentStore.shared.startIfNeeded()
            KeybindingDispatch.install()
            RichTextCopy.install()
            // Every Pre text view runs on TextKit 2; reading `layoutManager` or showing content
            // TextKit 2 can't lay out switches a view back for good. Logged so it's caught.
            NotificationCenter.default.addObserver(forName: NSTextView.willSwitchToNSLayoutManagerNotification,
                                                   object: nil, queue: nil) { note in
                NSLog("Pre: a text view (%@) is switching to TextKit 1", String(describing: note.object.map { type(of: $0) }))
            }
            // Marks the agents' test build (`Pre Dev.app`) in the Dock next to the installed Pre.
            if AppSupport.folderName != "Pre" { NSApp.dockTile.badgeLabel = "Dev" }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        MainActor.assumeIsolated {
            AppEnvironmentStore.shared.cancelPendingProbes()
            for window in WorkspaceRegistry.shared.windows {
                window.saveChats()
                window.closeAllTerminals()
                window.closeAllTaskRuns()
                window.closeAllChats()
            }
            for run in WorkspaceRegistry.shared.allActiveRuns {
                run.cancel()
            }
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        MainActor.assumeIsolated {
            if isCancellingForQuit {
                return .terminateLater
            }
            let windows = WorkspaceRegistry.shared.windows
            let unsaved = windows.flatMap { window in window.unsavedBuffers.map { (window, $0) } }
            var discarded: [FileBuffer] = []
            if let alert = WorkspaceWindowModel.alert(for: unsaved.map(\.1), scope: .app) {
                switch WorkspaceWindowModel.decision(alert.runModal()) {
                case .save:
                    for window in windows where !window.save(window.unsavedBuffers) { return .terminateCancel }
                case .discard:
                    discarded = unsaved.map(\.1)
                case .cancel:
                    return .terminateCancel
                }
            }

            // Remote builds belong to the host and detach cleanly on quit (surviving relaunch).
            let busy = windows.flatMap {
                $0.busyTerminals.map(\.title)
                + $0.runningTaskRuns.filter { $0.host == .thisMac }.map(\.title)
                + $0.chatsWithBackgroundTasks.map(\.title)
            }
            if !busy.isEmpty,
               WorkspaceWindowModel.terminateAlert(for: busy, scope: .app).runModal() != .alertFirstButtonReturn {
                return .terminateCancel
            }
            // Only now is quitting certain; a cancel above keeps the edits and their drafts.
            discarded.forEach { $0.discardDraft() }
            for window in windows {
                window.closeAllTerminals()
                window.closeAllTaskRuns()
                window.closeAllChats()
            }

            AppEnvironmentStore.shared.cancelPendingProbes()
            guard DirectComparison.hasPins || !WorkspaceRegistry.shared.allActiveRuns.isEmpty else { return .terminateNow }

            isCancellingForQuit = true
            Task { @MainActor in
                let activeRuns = WorkspaceRegistry.shared.allActiveRuns
                // Every run's grace period (at most 2 s) has passed by then, so each process group
                // has already had SIGKILL; asking the person can't make anything stop sooner.
                if !(await ProcessRunner.cancelAndWait(activeRuns, timeout: 3.0)) {
                    Self.killUnfinished(activeRuns)
                }
                await DirectComparison.releaseForQuit()
                sender.reply(toApplicationShouldTerminate: true)
            }
            return .terminateLater
        }
    }

    /// Logs runs still unfinished at quit (to find what holds them) and SIGKILLs their groups.
    @MainActor
    private static func killUnfinished(_ runs: [ProcessRun]) {
        for run in runs {
            guard let pid = run.pid, pid > 0 else { continue }
            var path = [CChar](repeating: 0, count: Int(MAXPATHLEN))
            let name = proc_pidpath(pid, &path, UInt32(path.count)) > 0 ? String(cString: path) : "exited"
            let groupAlive = kill(-pid, 0) == 0 || errno != ESRCH
            NSLog("Pre: quitting with an unfinished run, pid %d (%@), process group %@", pid, name,
                  groupAlive ? "alive" : "gone")
            kill(-pid, SIGKILL)
        }
    }
}
