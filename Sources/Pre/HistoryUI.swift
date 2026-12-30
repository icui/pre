import AppKit
import EditorCore
import PreWorkspaceUI
import SwiftUI

extension WorkspaceWindowModel {
    /// Go › History (`⌘Y`, `⌥⌘Y` for popup): opens History where Navigation entries open, or focuses it where it is.
    /// `segment` selects that list first (Show All in History from a sidebar row).
    func showHistory(_ segment: HistorySegment? = nil, asPopup: Bool? = nil) {
        if let segment {
            historyViewState.query = ""
            historyViewState.segment = segment
        }
        markHistoryShown()
        sidebarClose.unhide(SmartEntry.historyID)
        if let asPopup {
            open(entry(id: SmartEntry.historyID) ?? .history(), asPopup: asPopup)
        } else if area.isLaunchingPopup {
            openFromView(entry(id: SmartEntry.historyID) ?? .history())
        } else if let pane = area.layout.pane(containing: SmartEntry.historyID) {
            focusPane(pane)
        } else if area.popup?.entry != SmartEntry.historyID {
            open(entry(id: SmartEntry.historyID) ?? .history())
        }
    }

    /// Opens Changes with its Commit History section visible (from a sidebar commit row).
    func showCommitHistory(filePath: String? = nil) {
        commitHistoryState.filePath = filePath
        guard let changes = git?.changes else { return }
        UserDefaults.standard.set(true, forKey: ChangesLayoutKeys.showsHistory)
        sidebarClose.unhide(changes.id)
        if let pane = area.layout.pane(containing: changes.id) {
            focusPane(pane)
        } else if area.popup?.entry != changes.id {
            open(changes)
        }
    }

    /// The History segment that lists `entry`, when it is a past chat or closed terminal.
    func historySegment(for entry: SmartEntry) -> HistorySegment? {
        guard mainFolder != nil, let segment = HistorySegment(entry) else { return nil }
        if segment == .chats, chats.session(entry.id)?.isFinished != true { return nil }
        return segment
    }

    /// Deletes a past chat or closed terminal for good, asking first.
    func confirmDeleteHistory(_ entry: SmartEntry) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Delete “\(entry.title)”?"
        alert.informativeText = "This deletes its saved \(entry.kind == .chat ? "transcript" : "output"). You can’t undo this."
        alert.addButton(withTitle: "Delete").hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
        let delete = { [weak self] in
            guard let self else { return }
            withAnimation(Motion.spring) {
                if entry.kind == .chat { self.removeChat(entry.id) } else { self.updateTerminalHistory(removing: entry.id) }
            }
            self.sidebarPins.remove(entry.id)
            self.sidebarClose.remove(entry.id)
        }
        if let window {
            alert.beginSheetModal(for: window) { if $0 == .alertFirstButtonReturn { delete() } }
        } else if alert.runModal() == .alertFirstButtonReturn {
            delete()
        }
    }

    /// Past chats, newest finished first.
    var pastChats: [ChatSession] {
        chats.sessions.filter(\.isFinished).sorted { $0.finished! > $1.finished! }
    }
}

struct HistoryView: View {
    @ObservedObject var window: WorkspaceWindowModel
    @ObservedObject var state: HistoryViewState

    var body: some View {
        HistoryPaneView(state: state, pastChats: window.pastChats, terminalHistory: window.terminalHistory) { entry in
            window.openLink(entry, placement: .forClick)
        } rowMenu: { entry in
            Button("Open") { window.openLink(entry) }
            Button("Open in Pane") { window.openLink(entry, placement: .pane) }
            Button("Open to the Right") { window.openLink(entry, placement: .split(.right)) }
            Divider()
            AddToChatAction(window: window, title: "Add to Context") { await window.sidebarChatContext(entry) }
            Divider()
            Button("Delete…", role: .destructive) { window.confirmDeleteHistory(entry) }
        }
        .forwardReadOnlyTyping()
        .onExitCommand { window.escape() }
    }
}
