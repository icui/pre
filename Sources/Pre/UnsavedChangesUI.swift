import AppKit
import EditorCore
import SwiftUI

/// Saving and the save/discard/cancel prompts for closing a view, a window or the app.
extension WorkspaceWindowModel {
    enum Decision { case save, discard, cancel }

    /// The buffer File › Save acts on: the text view with keyboard focus, else the popup's
    /// file, else the focused view's.
    var activeBuffer: FileBuffer? {
        let buffers = openBuffers
        if let responder = window?.firstResponder as? NSTextView,
           let buffer = buffers.first(where: { $0.textView === responder }) {
            return buffer
        }
        guard let entry = area.activeEntry.flatMap(entry(id:)), entry.kind == .file, let url = entry.url else { return nil }
        return buffers.first { $0.url == FileNode.canonical(url) }
    }

    var unsavedBuffers: [FileBuffer] {
        openBuffers.filter(\.isDirty).sorted { $0.url.lastPathComponent < $1.url.lastPathComponent }
    }

    /// File › Save (⌘S).
    func saveActive() {
        guard let buffer = activeBuffer else { NSSound.beep(); return }
        _ = save([buffer])
    }

    /// The file Edit › Undo and Redo act on when no text has keyboard focus (for example after
    /// a click on a sidebar row): the focused view's. SwiftUI's hosting view gives non-text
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

    /// Saves each buffer, stopping at the first failure, which is shown. True if all were saved.
    func save(_ buffers: [FileBuffer]) -> Bool {
        for buffer in buffers {
            do {
                try buffer.save()
            } catch {
                let alert = NSAlert(error: error)
                alert.messageText = "Couldn't save \(buffer.url.lastPathComponent)."
                if let window { alert.beginSheetModal(for: window) } else { alert.runModal() }
                return false
            }
        }
        return true
    }

    /// Closes a view, asking first when it is the only view of an unsaved file.
    func requestCloseView(_ view: MainAreaLayout.ViewID? = nil) {
        guard let view = view ?? area.layout.focusedView else { return }
        // Closing a terminal or an active chat ends it, as a left swipe does (− minimizes instead):
        // a terminal becomes a past terminal, a chat a past chat. Running work asks first.
        if let id = area.layout.entry(in: view) {
            if terminals.session(id) != nil {
                confirmTerminate([id], scope: .view) { [weak self] in
                    withAnimation(Motion.layout) { self?.closeTerminal(id) }
                }
                return
            }
            if let chat = chats.session(id), !chat.isFinished {
                confirmStopChat(id) { [weak self] in
                    self?.finishChat(id)
                    withAnimation(Motion.layout) { self?.closeView(view) }
                }
                return
            }
        }
        guard let id = UnsavedChanges.needsDecision(closing: view, in: area.layout, unsaved: unsavedEntries),
              let buffer = unsavedBuffers.first(where: { SmartEntry.file($0.url, relativeTo: nil).id == id })
        else { return closeView(view) }
        ask(about: [buffer], scope: .view) { [weak self] decision in
            guard let self else { return }
            switch decision {
            case .save: if self.save([buffer]) { self.closeView(view) }
            case .discard: buffer.revert(); self.closeView(view)
            case .cancel: break
            }
        }
    }

    /// Before the window closes: true to close now; otherwise `proceed` runs once the person
    /// has saved or discarded (a cancel never calls it).
    func confirmWindowClose(proceed: @escaping () -> Void) -> Bool {
        let unsaved = unsavedBuffers
        let busy = busyTerminals.map(\.id) + runningTaskRuns.map(\.id)
        guard !unsaved.isEmpty || !busy.isEmpty else { return true }
        // Then running terminal commands and tasks, once the files are dealt with.
        let confirmTerminals = { [weak self] in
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
            case .save: if self.save(unsaved) { busy.isEmpty ? proceed() : confirmTerminals() }
            case .discard: busy.isEmpty ? proceed() : confirmTerminals()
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
        guard let prompt = UnsavedChanges.prompt(for: buffers.map(\.url.lastPathComponent), scope: scope) else { return nil }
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

    func applicationDidFinishLaunching(_ notification: Notification) {
        MainActor.assumeIsolated {
            AppEnvironmentStore.shared.startIfNeeded()
            KeybindingDispatch.install()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        MainActor.assumeIsolated {
            AppEnvironmentStore.shared.cancelPendingProbes()
            for window in WorkspaceRegistry.shared.windows {
                window.closeAllTerminals()
                window.closeAllTaskRuns()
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
            if let alert = WorkspaceWindowModel.alert(for: unsaved.map(\.1), scope: .app) {
                switch WorkspaceWindowModel.decision(alert.runModal()) {
                case .save:
                    for window in windows where !window.save(window.unsavedBuffers) { return .terminateCancel }
                case .discard:
                    break
                case .cancel:
                    return .terminateCancel
                }
            }

            let busy = windows.flatMap { $0.busyTerminals.map(\.title) + $0.runningTaskRuns.map(\.title) }
            if !busy.isEmpty,
               WorkspaceWindowModel.terminateAlert(for: busy, scope: .app).runModal() != .alertFirstButtonReturn {
                return .terminateCancel
            }
            for window in windows {
                window.closeAllTerminals()
                window.closeAllTaskRuns()
            }

            AppEnvironmentStore.shared.cancelPendingProbes()
            let activeRuns = WorkspaceRegistry.shared.allActiveRuns
            guard !activeRuns.isEmpty else { return .terminateNow }

            isCancellingForQuit = true
            Task { @MainActor in
                let allCancelled = await ProcessRunner.cancelAndWait(activeRuns, timeout: 5.0)
                if allCancelled {
                    sender.reply(toApplicationShouldTerminate: true)
                    return
                }
                self.isCancellingForQuit = false
                let quitAnyway = Self.confirmQuitWithStuckProcesses()
                sender.reply(toApplicationShouldTerminate: quitAnyway)
            }
            return .terminateLater
        }
    }

    @MainActor
    private static func confirmQuitWithStuckProcesses() -> Bool {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Some background commands haven’t finished stopping."
        alert.informativeText = "Pre is still cancelling running commands. You can keep waiting and try quitting again, or quit anyway."
        alert.addButton(withTitle: "Keep Waiting")
        let quitAnyway = alert.addButton(withTitle: "Quit Anyway")
        quitAnyway.hasDestructiveAction = true
        return alert.runModal() == .alertSecondButtonReturn
    }
}
