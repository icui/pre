import AppKit
import Combine
import EditorCore
import PreHostUI
import PreWorkspaceUI
import SwiftUI

/// Terminals on hosts (step 4): the options sheet, and shells that outlive this window.
extension WorkspaceWindowModel {
    private static let hostTerminalsURL = HostTerminalStore.url(in: AppSupport.folder())

    private func updateHostTerminals(_ change: (inout HostTerminalStore, String) -> Void) {
        guard let mainFolder else { return }
        // Read again each time: another window saves its own project's terminals to the same file.
        var store = HostTerminalStore.load(from: Self.hostTerminalsURL)
        change(&store, FileNode.canonical(mainFolder).path)
        do {
            try store.save(to: Self.hostTerminalsURL)
        } catch {
            presentRunError(title: "Couldn’t Save the Terminal List", message: error.localizedDescription)
        }
    }

    func showTerminalOptions() {
        guard let mainFolder else { NSSound.beep(); return }
        let preferred = runDestinationPreference.host
        let hosts = ExecutionHostsModel.shared
        let isMissing = runHostProblem(preferred) != nil
        terminalOptions = TerminalOptionsModel(
            hosts: hosts,
            hostID: isMissing ? nil : preferred.hostID,
            worktree: runDestinationPreference.worktree,
            missingHost: isMissing ? preferred.displayName : nil,
            runsLocally: true,
            shown: Set(terminals.sessions.compactMap { $0.host?.run.id }),
            initialSize: estimatedTerminalSize(),
            project: { [weak self] in try HostProjectIDs.identity(for: self?.git?.root ?? mainFolder) },
            choose: { [weak self] choice in self?.openTerminal(choice) })
    }

    private func openTerminal(_ choice: TerminalOptionsModel.Choice) {
        terminalOptions = nil
        switch choice {
        case .local: newLocalTerminal()
        case .newOnHost(let host, let worktree): newRemoteTerminal(on: host.id, hostName: host.name, worktree: worktree)
        case .attach(let record, let connection): openHostTerminal(record, over: connection)
        }
    }

    /// Opens a terminal on a host in `worktree`, or in this workspace's synced folder, brought up to date first.
    func newRemoteTerminal(on hostID: UUID, hostName: String, worktree: ChosenWorktree? = nil,
                           splitting edge: MainAreaLayout.Edge? = nil, asPopup: Bool? = nil) {
        startHostTerminal(on: hostID, hostName: hostName, directory: nil, worktree: worktree, splitting: edge, asPopup: asPopup)
    }

    /// Opens a login shell directly in `directory` on `hostID` (nothing is synced).
    func openHostDirectoryTerminal(hostID: UUID, directory: String,
                                   splitting edge: MainAreaLayout.Edge? = nil, asPopup: Bool? = nil) {
        startHostTerminal(on: hostID, hostName: "Host", directory: directory, worktree: nil, splitting: edge, asPopup: asPopup)
    }

    /// Shows the terminal's pane or popup right away; the shell takes it over once it runs.
    private func startHostTerminal(on hostID: UUID, hostName: String, directory: String?, worktree: ChosenWorktree?,
                                   splitting edge: MainAreaLayout.Edge?, asPopup: Bool?) {
        guard let mainFolder else { NSSound.beep(); return }
        guard let host = ExecutionHostsModel.shared.list.hosts.first(where: { $0.id == hostID }) else {
            presentMissingHost(hostName, splitting: edge, asPopup: asPopup)
            return
        }
        let size = estimatedTerminalSize(splitting: edge, asPopup: asPopup)
        let before = area
        let session = terminals.add(startingOn: host.id, hostName: host.name, directory: directory, worktree: worktree, workingDirectory: mainFolder)
        show(session.id, splitting: edge, asPopup: asPopup)
        // Nothing takes typing yet, and it mustn't land in the editor shown before.
        window?.makeFirstResponder(nil)
        connectStartingTerminal(session.id, size: size, undo: (before, area))
    }

    /// Retry in a pane whose terminal couldn't be opened.
    func retryStartingTerminal(_ id: SmartEntry.ID) {
        guard terminals.session(id)?.starting?.failure != nil else { return }
        terminals.setFailure(nil, for: id)
        connectStartingTerminal(id, size: estimatedTerminalSize(asPopup: area.popup?.entry == id))
    }

    /// `undo` is the main area before and after the terminal was shown, to go back to when the
    /// person declines a question.
    private func connectStartingTerminal(_ id: SmartEntry.ID, size: (columns: Int, rows: Int),
                                         undo: (before: MainAreaState, after: MainAreaState)? = nil) {
        guard let mainFolder, let start = terminals.session(id)?.starting else { return }
        let hosts = ExecutionHostsModel.shared
        guard let host = hosts.list.hosts.first(where: { $0.id == start.hostID }) else {
            terminals.setFailure("\(start.hostName) is no longer in Settings › Hosts.", for: id)
            return
        }
        Task { [weak self] in
            guard let self else { return }
            do {
                let connection: HostConnection
                var ready: HostSync.Ready?
                if start.directory != nil {
                    let workspaceID = (try? HostProjectIDs.identity(for: git?.root ?? mainFolder)) ?? hosts.list.device
                    connection = try await hosts.backend.open(host, workspace: workspaceID) { _ in }
                } else {
                    let synced = try await hostSync.ready(for: mainFolder, on: host, worktree: start.worktree, purpose: .terminal,
                                                                isWanted: { [weak self] in self?.terminals.session(id) != nil })
                    if git == nil { refreshGit(immediate: true) }
                    connection = synced.connection
                    ready = synced
                }
                // Closed meanwhile.
                guard terminals.session(id) != nil else { return connection.close() }
                let record: HostTerminalRecord
                do {
                    if let ready {
                        record = try await RemoteTerminal.start(in: ready.worktree, path: ready.path, place: .syncedFolder, chosen: start.worktree,
                                                                host: host, over: connection,
                                                                columns: size.columns, rows: size.rows)
                    } else {
                        record = try await RemoteTerminal.start(inDirectory: start.directory ?? "", host: host, over: connection,
                                                                columns: size.columns, rows: size.rows)
                    }
                } catch {
                    connection.close()
                    throw error
                }
                guard let session = terminals.started(id, as: record) else { return await connection.abandon(record.run.id) }
                updateHostTerminals { $0.add(record, for: $1) }
                connectHostTerminal(session, record, initial: connection)
                terminalControllers[session.id]?.remote?.notice = ready?.notice
                replaceTerminalEntry(id, with: session)
            } catch {
                guard HostSync.isDeclined(error) else { return terminals.setFailure(error.localizedDescription, for: id) }
                let restores = undo.map { area == $0.after } ?? false
                withAnimation(Motion.spring) {
                    self.removeTerminalEntry(id)
                    if restores, let undo {
                        self.area = undo.before
                        self.syncSelection()
                    }
                }
                // A popup this one replaced comes back up.
                if restores, let undo, let top = undo.before.popup?.entry,
                   !undo.after.popups.contains(where: { $0.entry == top }), let entry = entry(id: top) {
                    presentPopup(entry)
                }
            }
        }
    }

    /// `session` takes over the pane or popup, sidebar row and rank of the terminal `id` that was
    /// starting. It gets the keyboard unless the person has moved on.
    private func replaceTerminalEntry(_ id: SmartEntry.ID, with session: TerminalSession) {
        sidebarActivity.transfer(from: id, to: session.id)
        heldSidebarOrder = heldSidebarOrder?.map { $0 == id ? session.id : $0 }
        sidebarPins.rename(entry: id, to: session.id)
        sidebarClose.rename(entry: id, to: session.id, renamedEntry: session.entry)
        area.rename(entry: id, to: session.id)
        renamePopupEntry(id, session.entry)
        syncSelection()
        saveArea()
        if area.activeEntry == session.id, window?.firstResponder === window { focusTerminal(session.id) }
    }

    /// Open on This Mac in a pane whose host terminal couldn't be opened: a shell here instead, in the same place.
    func openLocalTerminal(insteadOf id: SmartEntry.ID) {
        guard terminals.session(id) != nil, let session = addLocalTerminal() else { return }
        window?.makeFirstResponder(nil)
        replaceTerminalEntry(id, with: session)
        terminals.remove(id)
    }

    /// Approximate character dimensions for the pane or popup a new host terminal will open in,
    /// so the remote shell starts near the real width instead of 80 columns.
    private func estimatedTerminalSize(splitting edge: MainAreaLayout.Edge? = nil, asPopup: Bool? = nil) -> (columns: Int, rows: Int) {
        let main = mainAreaFrame
        guard main.width > 40, main.height > 40 else { return (80, 24) }
        let side: CGFloat = 10, top = MainAreaTree.topInset, bottom: CGFloat = 10
        let areaSize = CGSize(width: max(0, main.width - side * 2), height: max(0, main.height - top - bottom))
        let targetSize: CGSize
        if asPopup == true, edge == nil {
            let bounds = PopupPlacement.bounds(forMainArea: main, sidebarIconTrailingEdge: 16 + PopupMetrics.sidebarIconWidth)
            targetSize = PopupMetrics.popupFrame(in: bounds).size
        } else {
            let geometry = SplitGeometry(root: layout.root, size: areaSize, fractions: layout.splitFractionsCGFloat)
            var base = geometry.panes.first(where: { $0.id == layout.focusedPane })?.frame.size
                ?? geometry.panes.first?.frame.size
                ?? areaSize
            if let edge {
                let gap: CGFloat = 10
                switch edge.axis {
                case .horizontal: base.width = max(0, (base.width - gap) / 2)
                case .vertical: base.height = max(0, (base.height - gap) / 2)
                }
            }
            targetSize = base
        }
        // Pane header (~38 pt), FillView insets (left 12, top 8, bottom 8), SlimTerminalScroller (14 pt).
        let width = max(0, targetSize.width - 12 - 14)
        let height = max(0, targetSize.height - 38 - 16)
        let font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        let cellWidth = max(1, ("W" as NSString).size(withAttributes: [.font: font]).width)
        let cellHeight = max(1, ceil(font.ascender - font.descender + font.leading))
        return (max(20, Int(width / cellWidth)), max(5, Int(height / cellHeight)))
    }

    private func presentMissingHost(_ hostName: String, splitting edge: MainAreaLayout.Edge?, asPopup: Bool?) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Couldn’t Open Terminal on \(hostName)"
        alert.informativeText = "\(hostName) is no longer in Settings › Hosts. \(Self.chooseRunHostHint)"
        alert.addButton(withTitle: "Open on This Mac")
        alert.addButton(withTitle: "Options…")
        alert.addButton(withTitle: "Cancel")
        let handle = { [weak self] (response: NSApplication.ModalResponse) in
            switch response {
            case .alertFirstButtonReturn: self?.newLocalTerminal(splitting: edge, asPopup: asPopup)
            case .alertSecondButtonReturn: self?.showTerminalOptions()
            default: break
            }
        }
        if let window { alert.beginSheetModal(for: window, completionHandler: handle) } else { handle(alert.runModal()) }
    }

    // MARK: Shells on hosts

    /// Comes back to a shell already running on a host.
    func openHostTerminal(_ record: HostTerminalRecord, over connection: HostConnection) {
        updateHostTerminals { $0.add(record, for: $1) }
        let session = terminals.add(host: record)
        connectHostTerminal(session, record, initial: connection)
        show(session.id)
    }

    /// Before the saved layout is read, so its panes find them. Each attaches when it's first shown.
    func restoreHostTerminals(main: URL) {
        for record in HostTerminalStore.load(from: Self.hostTerminalsURL).records(for: FileNode.canonical(main).path)
        where terminals.session(record.id) == nil {
            connectHostTerminal(terminals.add(host: record), record)
        }
    }

    private func connectHostTerminal(_ session: TerminalSession, _ record: HostTerminalRecord, initial: HostConnection? = nil) {
        let id = session.id
        let controller = TerminalController(id: id, title: session.title)
        controller.stateChanged = { [weak self] in self?.terminals.setState($0, for: id) }
        controller.exited = { [weak self, weak controller] _ in
            guard let self, let controller, terminalControllers[id] === controller else { return }
            // As a shell here does when the person ends it. Its edits stay in the folder.
            withAnimation(Motion.spring) { self.forgetHostTerminal(id) }
        }
        terminalControllers[id] = controller
        observeChatSelection(controller)
        controller.view.optionAsMetaKey = settings.bool(for: .terminalOptionAsMeta)
        let remote = ExecutionHostsModel.shared.terminal(record, initial: initial)
        remote.onWorkEnded = { [weak self] in self?.noteHostWorkEnded(on: record.hostID, in: record.worktree) }
        controller.onOpenHostPath = { [weak self, weak remote] link in
            self?.openHostPath(link, directory: remote?.terminal?.directory ?? record.path, in: record)
        }
        controller.start(on: remote)
    }

    /// The person closed it, so the shell ends on the host. If the host can't be reached to do
    /// that, they choose: keep it listed, or stop listing a shell that may still be running.
    /// A terminal listed as busy was already asked about. One not shown since launch looks idle
    /// until it attaches, so a command found running then is asked about here.
    func endHostTerminal(_ id: SmartEntry.ID, confirmed: Bool = false) {
        guard let remote = terminalControllers[id]?.remote else { return forgetHostTerminal(id) }
        let confirmed = confirmed || terminals.session(id)?.state == .busy
        Task { [weak self] in
            let result = await remote.end(confirmed: confirmed)
            guard let self, let session = terminals.session(id) else { return }
            switch result {
            case .ended: return withAnimation(Motion.spring) { self.forgetHostTerminal(id) }
            case .busy:
                let alert = Self.terminateAlert(for: [session.title], scope: .pane)
                let handle = { [weak self] (response: NSApplication.ModalResponse) in
                    if response == .alertFirstButtonReturn { self?.endHostTerminal(id, confirmed: true) }
                }
                if let window { alert.beginSheetModal(for: window, completionHandler: handle) } else { handle(alert.runModal()) }
                return
            case .unreachable: break
            }
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = "\(remote.record.hostName) can’t be reached to end this shell."
            alert.informativeText = "It may still be running there. Keep it here to reattach or end it later. "
                + "If you remove it, New Terminal with Options can still find it once the host is back."
            alert.addButton(withTitle: "Keep")
            alert.addButton(withTitle: "Remove from Pre")
            let handle = { [weak self] (response: NSApplication.ModalResponse) in
                if response == .alertSecondButtonReturn { withAnimation(Motion.spring) { self?.forgetHostTerminal(id) } }
            }
            if let window { alert.beginSheetModal(for: window, completionHandler: handle) } else { handle(alert.runModal()) }
        }
    }

    private func forgetHostTerminal(_ id: SmartEntry.ID) {
        if let controller = terminalControllers[id], let session = terminals.session(id),
           let record = session.host, settings.int(for: .terminalHistoryLimit) > 0 {
            let remote = controller.remote
            let remotePath = remote?.terminal?.directory ?? record.path
            let exitCode: Int32? = if case .ended(let outcome)? = remote?.state { outcome.exitCode } else { nil }
            let history = TerminalHistory(
                id: session.historyID,
                title: session.title,
                command: session.command,
                shell: record.hostName,
                directory: URL(filePath: remotePath),
                started: controller.started,
                exitCode: exitCode,
                buffer: controller.view.getTerminal().getBufferAsData(),
                hostID: record.hostID,
                hostName: record.hostName,
                hostPlace: record.place,
                hostWorktree: record.worktree
            )
            sidebarActivity.transfer(from: id, to: history.id)
            heldSidebarOrder = heldSidebarOrder?.map { $0 == id ? history.id : $0 }
            updateTerminalHistory(adding: history)
        }
        terminalControllers.removeValue(forKey: id)?.close()
        updateHostTerminals { $0.remove(id, for: $1) }
        removeTerminalEntry(id)
    }
}

struct TerminalOptionsSheet: View {
    @ObservedObject var options: TerminalOptionsModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("New Terminal").font(.headline)
            Form { TerminalOptionsFields(options) }.formStyle(.columns)
            TerminalOptionsDetails(options)
            HStack {
                if options.isOpening { ProgressView().controlSize(.small) }
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(title) { options.open() }.keyboardShortcut(.defaultAction).disabled(!options.canOpen)
            }
        }
        .padding(20)
        .frame(width: 520)
        .onDisappear { options.close() }
        .accessibilityIdentifier("PreTerminalOptionsSheet")
    }

    private var title: String {
        switch options.folder {
        case .reattach: "Reattach"
        default: "Open"
        }
    }
}
