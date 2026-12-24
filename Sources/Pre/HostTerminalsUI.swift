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
        let preferred: UUID? = if case .remote(let id, _) = runDestinationPreference.host { id } else { nil }
        let hosts = ExecutionHostsModel.shared
        terminalOptions = TerminalOptionsModel(
            hosts: hosts,
            hostID: preferred.flatMap { id in hosts.list.hosts.contains { $0.id == id } ? id : nil },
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
        case .newOnHost(let host): newRemoteTerminal(on: host.id, hostName: host.name)
        case .attach(let record, let connection): openHostTerminal(record, over: connection)
        }
    }

    /// Opens a terminal on a host in this workspace's synced folder, brought up to date first.
    func newRemoteTerminal(on hostID: UUID, hostName: String,
                           splitting edge: MainAreaLayout.Edge? = nil, asPopup: Bool? = nil) {
        guard let mainFolder else { NSSound.beep(); return }
        guard let host = ExecutionHostsModel.shared.list.hosts.first(where: { $0.id == hostID }) else {
            presentRemoteTerminalError(hostName: hostName,
                                       message: "\(hostName) is no longer in Settings › Hosts.",
                                       splitting: edge, asPopup: asPopup)
            return
        }
        Task { [weak self] in
            guard let self else { return }
            do {
                let ready = try await hostSync.ready(.syncedFolder, for: mainFolder, on: host, purpose: .terminal)
                if git == nil { refreshGit(immediate: true) }
                let size = estimatedTerminalSize(splitting: edge, asPopup: asPopup)
                do {
                    let record = try await RemoteTerminal.start(in: ready.worktree, path: ready.path, place: .syncedFolder,
                                                                host: host, over: ready.connection,
                                                                columns: size.columns, rows: size.rows)
                    openHostTerminal(record, over: ready.connection, notice: ready.notice, splitting: edge, asPopup: asPopup)
                } catch {
                    ready.connection.close()
                    throw error
                }
            } catch {
                guard !HostSync.isDeclined(error) else { return }
                presentRemoteTerminalError(hostName: host.name, message: error.localizedDescription,
                                           retry: { [weak self] in
                                               self?.newRemoteTerminal(on: hostID, hostName: hostName, splitting: edge, asPopup: asPopup)
                                           },
                                           splitting: edge, asPopup: asPopup)
            }
        }
    }

    /// Opens a login shell directly in `directory` on `hostID` (nothing is synced).
    func openHostDirectoryTerminal(hostID: UUID, directory: String,
                                   splitting edge: MainAreaLayout.Edge? = nil, asPopup: Bool? = nil) {
        guard let mainFolder else { NSSound.beep(); return }
        let hosts = ExecutionHostsModel.shared
        guard let host = hosts.list.hosts.first(where: { $0.id == hostID }) else {
            presentRemoteTerminalError(hostName: "Host", message: "This host is no longer in Settings › Hosts.",
                                       splitting: edge, asPopup: asPopup)
            return
        }
        Task { [weak self] in
            guard let self else { return }
            do {
                let workspaceID = (try? HostProjectIDs.identity(for: self.git?.root ?? mainFolder)) ?? hosts.list.device
                let connection = try await hosts.backend.open(host, workspace: workspaceID) { _ in }
                let size = estimatedTerminalSize(splitting: edge, asPopup: asPopup)
                do {
                    let record = try await RemoteTerminal.start(inDirectory: directory, host: host, over: connection,
                                                                columns: size.columns, rows: size.rows)
                    self.openHostTerminal(record, over: connection, splitting: edge, asPopup: asPopup)
                } catch {
                    connection.close()
                    throw error
                }
            } catch {
                self.presentRemoteTerminalError(hostName: host.name, message: error.localizedDescription,
                                                retry: { [weak self] in
                                                    self?.openHostDirectoryTerminal(hostID: hostID, directory: directory,
                                                                                    splitting: edge, asPopup: asPopup)
                                                },
                                                splitting: edge, asPopup: asPopup)
            }
        }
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

    private func presentRemoteTerminalError(hostName: String, message: String, retry: (() -> Void)? = nil,
                                            splitting edge: MainAreaLayout.Edge? = nil, asPopup: Bool? = nil) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Couldn’t Open Terminal on \(hostName)"
        alert.informativeText = message
        if retry != nil { alert.addButton(withTitle: "Retry") }
        alert.addButton(withTitle: "Open Local Terminal")
        alert.addButton(withTitle: "Options…")
        alert.addButton(withTitle: "Cancel")
        let handle = { [weak self] (response: NSApplication.ModalResponse) in
            guard let self else { return }
            if let retry {
                switch response {
                case .alertFirstButtonReturn: retry()
                case .alertSecondButtonReturn: self.newLocalTerminal(splitting: edge, asPopup: asPopup)
                case .alertThirdButtonReturn: self.showTerminalOptions()
                default: break
                }
            } else {
                switch response {
                case .alertFirstButtonReturn: self.newLocalTerminal(splitting: edge, asPopup: asPopup)
                case .alertSecondButtonReturn: self.showTerminalOptions()
                default: break
                }
            }
        }
        if let window { alert.beginSheetModal(for: window, completionHandler: handle) } else { handle(alert.runModal()) }
    }

    // MARK: Shells on hosts

    func openHostTerminal(_ record: HostTerminalRecord, over connection: HostConnection, notice: String? = nil,
                          splitting edge: MainAreaLayout.Edge? = nil, asPopup: Bool? = nil) {
        updateHostTerminals { $0.add(record, for: $1) }
        let session = terminals.add(host: record)
        connectHostTerminal(session, record, initial: connection)
        terminalControllers[session.id]?.remote?.notice = notice
        show(session.id, splitting: edge, asPopup: asPopup)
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
        controller.start(on: ExecutionHostsModel.shared.terminal(record, initial: initial))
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
