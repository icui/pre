import AppKit
import EditorCore
import SwiftUI

/// Terminal sessions in a window (PLAN step 13): opening, closing and their sidebar state.
extension WorkspaceWindowModel {
    /// File › New Terminal: the login shell in the main folder, shown in the focused view and
    /// listed as a persistent terminal-session entry.
    func newTerminal() {
        guard let folder = mainFolder else { NSSound.beep(); return }
        let environment = AppEnvironmentStore.shared.effectiveEnvironment
        let launch = TerminalLaunch.shell(environment: environment, workingDirectory: folder,
                                          fallbackShell: ShellEnvironment.defaultUserShell())
        let session = terminals.add(shell: launch.executable, workingDirectory: folder)
        let controller = TerminalController(id: session.id, title: session.title)
        controller.stateChanged = { [weak self] state in
            self?.terminals.setState(state, for: session.id)
        }
        controller.exited = { [weak self] _ in
            // A shell the user ends leaves the sidebar (DESIGN.md Terminal lifetime).
            withAnimation(Motion.layout) { self?.closeTerminal(session.id) }
        }
        terminalControllers[session.id] = controller
        controller.start(launch)
        if let popup = area.popup, popup.entry != session.id { _ = dismissPopupForEscape() }
        open(session.entry)
        focusTerminal(session.id)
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

    /// Ends the terminal's shell and removes its entry and views. Not undoable: the process is gone.
    func closeTerminal(_ id: SmartEntry.ID) {
        terminalControllers.removeValue(forKey: id)?.close()
        guard terminals.session(id) != nil else { return }
        clearClosingRow(id)
        var area = self.area
        area.remove(id)
        terminals.remove(id)
        self.area = area
        syncSelection()
    }

    func closeAllTerminals() {
        for id in terminals.sessions.map(\.id) { closeTerminal(id) }
    }

    var busyTerminals: [TerminalSession] { terminals.busy }

    /// Asks before ending running commands. `terminate` runs only on confirmation.
    func confirmTerminate(_ ids: [SmartEntry.ID], scope: UnsavedChanges.Scope, terminate: @escaping () -> Void) {
        let busy = terminals.busy.filter { ids.contains($0.id) }
        guard !busy.isEmpty else { return terminate() }
        let alert = Self.terminateAlert(for: busy.map(\.title), scope: scope)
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
            alert.messageText = "Terminate running processes in \(titles.count) terminals?"
        }
        let them = titles.count == 1 ? "it" : "them"
        switch scope {
        case .view: alert.informativeText = "Closing the terminal ends its command."
        case .window: alert.informativeText = "Closing this window ends \(them)."
        case .app: alert.informativeText = "Quitting Pre ends \(them)."
        }
        let terminate = alert.addButton(withTitle: scope == .app ? "Quit" : "Terminate")
        terminate.hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
        return alert
    }
}
