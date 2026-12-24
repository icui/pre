import AppKit
import Combine
import EditorCore
import PreHostUI
import PreWorkspaceUI
import SwiftUI

/// Terminals in execution copies (step 4): the options sheet, shells on hosts that outlive this
/// window, and shells in this Mac's worktrees.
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

    /// `hostID` and `joining` preselect a host and one of its worktrees.
    func showTerminalOptions(hostID: UUID? = nil, joining: String? = nil) {
        guard let mainFolder else { NSSound.beep(); return }
        let preferred: UUID? = if case .remote(let id, _) = runDestinationPreference.host { id } else { nil }
        let hosts = ExecutionHostsModel.shared
        let linked = linkedRemoteFolder
        terminalOptions = TerminalOptionsModel(
            hosts: hosts,
            hostID: hostID ?? preferred.flatMap { id in hosts.list.hosts.contains { $0.id == id } ? id : nil },
            joining: joining,
            hasGit: git != nil,
            shown: Set(terminals.sessions.compactMap { $0.host?.run.id }),
            localWorktrees: { [weak self] in await self?.worktreeManager?.statuses() ?? [] },
            hostFolder: { id in linked?.hostID == id ? linked : nil },
            hostBranch: { [weak self] folder in
                await self?.hostSync.refreshBranch(of: folder, for: mainFolder)
                return self?.hostSync.branch(of: folder)
            },
            project: { [weak self] in try HostProjectIDs.identity(for: self?.git?.root ?? mainFolder) },
            choose: { [weak self] choice in self?.openTerminal(choice) })
    }

    private func openTerminal(_ choice: TerminalOptionsModel.Choice) {
        terminalOptions = nil
        switch choice {
        case .local(.newWorktree): newWorktreeTerminal()
        case .local(.join(let id)):
            guard let record = worktreeManager?.record(id), record.exists else {
                return presentRunError(title: "Couldn’t Open a Terminal", message: "Worktree \(id) no longer exists.")
            }
            newTerminal(inWorktree: record)
        case .local: newLocalTerminal()
        case .newOnHost(let host, let worktree): newRemoteTerminal(on: host.id, hostName: host.name, inNewWorktree: worktree)
        case .attach(let record, let connection): openHostTerminal(record, over: connection)
        }
    }

    /// Opens a terminal on a host in this workspace's synced folder, brought up to date first, or
    /// in a new worktree.
    func newRemoteTerminal(on hostID: UUID, hostName: String, inNewWorktree: Bool = false, includeDrafts: Bool? = nil,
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
                var drafts: [String: Data] = [:]
                if inNewWorktree, includeDrafts != false, let root = git?.root {
                    drafts = await sendableDrafts(in: root)
                    if includeDrafts == nil, !drafts.isEmpty {
                        askToIncludeDrafts(drafts.count, for: "the new terminal") { [weak self] in
                            self?.newRemoteTerminal(on: hostID, hostName: hostName, inNewWorktree: true, includeDrafts: $0,
                                                    splitting: edge, asPopup: asPopup)
                        }
                        return
                    }
                }
                let ready = try await hostSync.ready(inNewWorktree ? .newWorktree : .syncedFolder, for: mainFolder, on: host,
                                                     purpose: .terminal, drafts: drafts)
                if git == nil { refreshGit(immediate: true) }
                do {
                    let record = try await RemoteTerminal.start(in: ready.worktree, path: ready.path, place: inNewWorktree ? .worktree : .syncedFolder,
                                                                host: host, over: ready.connection)
                    openHostTerminal(record, over: ready.connection, notice: ready.notice, splitting: edge, asPopup: asPopup)
                } catch {
                    ready.connection.close()
                    throw error
                }
            } catch {
                guard !HostSync.isDeclined(error) else { return }
                presentRemoteTerminalError(hostName: host.name, message: error.localizedDescription,
                                           retry: { [weak self] in
                                               self?.newRemoteTerminal(on: hostID, hostName: hostName, inNewWorktree: inNewWorktree,
                                                                       includeDrafts: includeDrafts, splitting: edge, asPopup: asPopup)
                                           },
                                           splitting: edge, asPopup: asPopup)
            }
        }
    }

    /// Opens a login shell directly in `directory` on `hostID` (no worktree, no snapshot).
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
                do {
                    if let folder = linkedRemoteFolder, folder.hostID == hostID, folder.path == directory {
                        await hostSync.refreshBranch(of: folder, for: mainFolder, over: connection)
                    }
                    let record = try await RemoteTerminal.start(inDirectory: directory, host: host, over: connection)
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

    /// A shell in a managed worktree here. The worktree stays until it's released or removed.
    func newTerminal(inWorktree record: RunWorktree) {
        _ = try? worktreeManager?.update(record.id) { $0.kept = true }
        newTerminal(in: record.folder)
    }

    func newWorktreeTerminal() {
        guard let root = git?.root, let manager = worktreeManager else { NSSound.beep(); return }
        Task { [weak self] in
            guard let self else { return }
            let drafts = await sendableDrafts(in: root)
            let make = { [weak self] (drafts: [String: Data]) in
                Task { @MainActor in
                    do {
                        let record = try await RunWorktrees.prepare(IsolatedWorktreeRequest(manager: manager, source: root),
                                                                    label: "Terminal", drafts: drafts)
                        self?.refreshRelatedRepoWindows(mainWorktreePath: self?.git?.mainWorktree?.path)
                        self?.newTerminal(inWorktree: record)
                    } catch {
                        self?.presentRunError(title: "Couldn’t Create a Worktree", message: error.localizedDescription)
                    }
                }
            }
            if drafts.isEmpty { _ = make([:]) } else {
                askToIncludeDrafts(drafts.count, for: "the new terminal") { _ = make($0 ? drafts : [:]) }
            }
        }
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
