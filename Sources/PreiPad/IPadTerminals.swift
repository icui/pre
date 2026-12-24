#if os(iOS)
import EditorCore
import PreCore
import PreHostClient
import PreHostUI
import PreWorkspaceUI
import SwiftTerm
import SwiftUI
import UIKit
#if canImport(PreGit)
import PreGit
#endif

/// One host shell on iPad: the shared session (`RemoteTerminal`) and SwiftTerm's view, which
/// keeps its scrollback while it moves between panes and popups.
@MainActor
final class IPadTerminal: NSObject, @preconcurrency TerminalViewDelegate {
    let remote: RemoteTerminal
    let view: IPadTerminalView
    private var isFeeding = false, isReplaying = false

    init(_ remote: RemoteTerminal, title: String) {
        self.remote = remote
        view = IPadTerminalView(frame: CGRect(x: 0, y: 0, width: 640, height: 400), font: .monospacedSystemFont(ofSize: 13, weight: .regular))
        super.init()
        view.terminalDelegate = self
        view.accessibilityLabel = "Terminal \(title)"
        view.onFirstShown = { [weak self] in
            guard let self else { return }
            remote.resize(columns: view.getTerminal().cols, rows: view.getTerminal().rows)
            if remote.state == .detached { remote.attach() }
        }
        remote.onOutput = { [weak self] data, isReplay in
            guard let self else { return }
            isFeeding = true
            isReplaying = isReplay
            view.feed(byteArray: ArraySlice(data))
            isFeeding = false
            isReplaying = false
        }
        remote.onReset = { [weak self] in
            self?.view.getTerminal().resetToInitialState()
            self?.view.getTerminal().clearScrollback()
        }
    }

    func send(source: TerminalView, data: ArraySlice<UInt8>) {
        // While output is fed in, this is the emulator answering a query in it. The answer to an
        // old one would arrive as typing, and nobody typed what can't be sent.
        if isFeeding, isReplaying || remote.state != .attached { return }
        remote.send(Data(data))
    }

    func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) { remote.resize(columns: newCols, rows: newRows) }

    func requestOpenLink(source: TerminalView, link: String, params: [String: String]) {
        guard let url = URL(string: link), ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return }
        UIApplication.shared.open(url)
    }

    func clipboardCopy(source: TerminalView, content: Data) {
        // Old output never replaces what's on the clipboard now.
        if !isReplaying, let text = String(data: content, encoding: .utf8) { UIPasteboard.general.string = text }
    }

    /// A program on a host never reads this iPad's clipboard.
    func clipboardRead(source: TerminalView) -> Data? { nil }
    func setTerminalTitle(source: TerminalView, title: String) {}
    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
    func scrolled(source: TerminalView, position: Double) {}
    func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}
}

/// SwiftTerm's view in the system's colors, taking the keyboard when it's shown.
final class IPadTerminalView: TerminalView {
    var onFirstShown: (() -> Void)?

    override init(frame: CGRect, font: UIFont?) {
        super.init(frame: frame, font: font)
        applyAppearance()
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: IPadTerminalView, _) in view.applyAppearance() }
    }

    required init?(coder: NSCoder) { fatalError() }

    private func applyAppearance() {
        nativeBackgroundColor = UIColor.paneTerminalBackground.resolvedColor(with: traitCollection)
        nativeForegroundColor = UIColor.paneLabel.resolvedColor(with: traitCollection)
        backgroundColor = nativeBackgroundColor
        setNeedsDisplay()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard let onFirstShown, window != nil, bounds.width > 0 else { return }
        self.onFirstShown = nil
        DispatchQueue.main.async {
            onFirstShown()
            _ = self.becomeFirstResponder()
        }
    }
}

/// A host terminal in a pane or popup.
struct IPadTerminalPane: View {
    @EnvironmentObject private var model: IPadModel
    let entryID: SmartEntry.ID

    var body: some View {
        if let terminal = model.hostTerminal(entryID) {
            VStack(spacing: 0) {
                HostTerminalBar(terminal.remote)
                Divider()
                Host(terminal: terminal).id(ObjectIdentifier(terminal)).padding(.leading, 8)
            }
        }
    }

    private struct Host: UIViewRepresentable {
        let terminal: IPadTerminal

        func makeUIView(context: Context) -> UIView {
            let container = UIView()
            terminal.view.frame = container.bounds
            terminal.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            container.addSubview(terminal.view)
            return container
        }

        func updateUIView(_ container: UIView, context: Context) {}
    }
}

enum IPadTerminalAlert: Identifiable {
    case busy(SmartEntry.ID, command: String, host: String)
    case unreachable(SmartEntry.ID, host: String)

    var id: SmartEntry.ID {
        switch self {
        case .busy(let id, _, _), .unreachable(let id, _): id
        }
    }

    var title: String {
        switch self {
        case .busy(_, let command, let host): "End “\(command)” on \(host)?"
        case .unreachable(_, let host): "\(host) can’t be reached to end this shell."
        }
    }

    var message: String {
        switch self {
        case .busy: "Closing this terminal ends the running command. Its files stay on the host."
        case .unreachable:
            "It may still be running there. If you remove it, New Terminal with Options can still find it once the host is back."
        }
    }
}

extension IPadModel {
    private static let hostTerminalsURL = HostTerminalStore.url(in: .applicationSupportDirectory)

    private func updateHostTerminals(_ change: (inout HostTerminalStore, String) -> Void) {
        guard let project = selectedProject else { return }
        var store = HostTerminalStore.load(from: Self.hostTerminalsURL)
        change(&store, project.value.uuidString)
        do { try store.save(to: Self.hostTerminalsURL) } catch {
            message = "Couldn’t save the terminal list: \(error.localizedDescription)"
        }
    }

    /// Before the project's layout is read, so its panes find them. Each attaches when it's first shown.
    func restoreHostTerminals(_ project: Identity<Workspace>) {
        for record in HostTerminalStore.load(from: Self.hostTerminalsURL).records(for: project.value.uuidString) { terminals.add(host: record) }
    }

    /// Another project opens, or none. The shells keep running on their hosts.
    func leaveHostTerminals() {
        for terminal in hostTerminals.values { terminal.remote.detach() }
        hostTerminals.removeAll()
        terminals = TerminalSessions()
    }

    func hostTerminal(_ id: SmartEntry.ID) -> IPadTerminal? {
        if let known = hostTerminals[id] { return known }
        guard let session = terminals.session(id), let record = session.host, let hosts else { return nil }
        return connect(session, to: hosts.terminal(record))
    }

    @discardableResult
    private func connect(_ session: TerminalSession, to remote: RemoteTerminal) -> IPadTerminal {
        let id = session.id
        let terminal = IPadTerminal(remote, title: session.title)
        hostTerminals[id] = terminal
        remote.onStateChange = { [weak self, weak terminal] in
            // Not within the change itself: it can come from a view being made or closed.
            DispatchQueue.main.async {
                guard let self, let terminal, self.hostTerminals[id] === terminal else { return }
                if case .ended = terminal.remote.state {
                    withAnimation(self.reduceMotion ? nil : Motion.spring) { self.forgetHostTerminal(id) }
                } else {
                    self.terminals.setState(terminal.remote.terminal?.foreground != nil && !terminal.remote.isOver ? .busy : .idle, for: id)
                }
            }
        }
        return terminal
    }

    /// iPadOS suspends the app soon after it leaves the screen, so it lets go of its shells itself.
    func suspendHostTerminals() {
        suspendedTerminals = hostTerminals.filter { $0.value.remote.state != .detached && !$0.value.remote.isOver }.map(\.key)
        for id in suspendedTerminals { hostTerminals[id]?.remote.detach() }
    }

    func resumeHostTerminals() {
        for id in suspendedTerminals { hostTerminals[id]?.remote.attach() }
        suspendedTerminals = []
    }

    // MARK: Opening

    func showTerminalOptions(hostID: UUID? = nil, joining: String? = nil) {
        guard let root = workspace?.root, let hosts else { return }
        terminalOptions = TerminalOptionsModel(
            hosts: hosts, hostID: hostID ?? hosts.selected?.id, joining: joining,
            hasGit: git != nil || hasGitDirectory,
            shown: Set(terminals.sessions.compactMap { $0.host?.run.id }),
            hostFolder: { [weak self] in self?.linkedHostFolder(on: $0) },
            hostBranch: { [weak self] folder in
                await self?.hostSync?.refreshBranch(of: folder, for: root)
                return self?.hostSync?.branch(of: folder)
            },
            project: {
                #if canImport(PreGit)
                return try HostProjectIDs.identity(for: EmbeddedGitTransfer.repositoryRoot(root))
                #else
                throw GitSnapshot.Failure.refused("Embedded Git isn’t available in this build.")
                #endif
            },
            choose: { [weak self] choice in
                guard let self else { return }
                terminalOptions = nil
                switch choice {
                case .local: break
                case .newOnHost(let host, let worktree): newHostTerminal(on: host, inNewWorktree: worktree)
                case .attach(let record, let connection): openHostTerminal(record, over: connection)
                }
            })
    }

    /// The host folder this project was cloned from, when that's on `host`.
    func linkedHostFolder(on host: UUID) -> RemoteWorkspaceFolder? {
        guard let project = selectedProject, let folder = destinations.remoteFolder(for: project.value.uuidString), folder.hostID == host else { return nil }
        return folder
    }

    func chosenHostFolder(on host: UUID) -> RemoteWorkspaceFolder? {
        selectedProject.flatMap { destinations.chosenHostFolder(for: $0.value.uuidString, on: host) }
    }

    /// Switch this project's tasks and terminals between the synced folder and the host's own.
    func useHostFolder(_ use: Bool, on host: UUID) {
        guard let project = selectedProject, let root = workspace?.root, var folder = linkedHostFolder(on: host) else { return }
        folder.isChosen = use
        destinations.setRemoteFolder(folder, for: project.value.uuidString)
        do { try destinations.save() } catch { message = "Couldn’t save the folder choice: \(error.localizedDescription)" }
        if use {
            hostSync?.cancelPendingSave(for: root, on: host)
            Task { await hostSync?.refreshBranch(of: folder, for: root) }
        }
    }

    /// Schedules a background sync after saving a file inside the project when using the synced folder.
    /// Always clears remembered uploaded drafts for the saved file, even when Host Folder is selected.
    func noteFileSaved(_ url: URL) {
        guard let root = workspace?.root, let hostSync else { return }
        let prefix = FileNode.canonical(root).path + "/"
        let path = FileNode.canonical(url).path
        guard path.hasPrefix(prefix) else { return }
        let relative = String(path.dropFirst(prefix.count))
        guard !GitSnapshot.isPrivate(relative) else { return }
        hostSync.clearUploadedDrafts(in: root, savedPaths: [relative])
        guard let host = hosts?.selected, chosenHostFolder(on: host.id) == nil else { return }
        hostSync.noteSaved(in: root, root: root, savedPaths: [relative], on: host)
    }

    /// A shell in the synced folder, brought up to date first, or in a new worktree of the saved files.
    func newHostTerminal(on host: ExecutionHostProfile, inNewWorktree: Bool = false) {
        guard let root = workspace?.root, let hostSync else { return }
        let project = selectedProject
        Task {
            do {
                let ready = try await hostSync.ready(inNewWorktree ? .newWorktree : .syncedFolder, for: root, on: host, purpose: .terminal)
                if git == nil { refreshGit() }
                do {
                    guard selectedProject == project else { throw CancellationError() }
                    let record = try await RemoteTerminal.start(in: ready.worktree, path: ready.path, place: inNewWorktree ? .worktree : .syncedFolder,
                                                                host: host, over: ready.connection)
                    openHostTerminal(record, over: ready.connection, notice: ready.notice)
                } catch {
                    ready.connection.close()
                    throw error
                }
            } catch {
                if !HostSync.isDeclined(error) { message = "Couldn’t open a terminal on \(host.name): \(error.localizedDescription)" }
            }
        }
    }

    func openHostTerminal(_ record: HostTerminalRecord, over connection: HostConnection, notice: String? = nil) {
        guard let hosts else { return connection.close() }
        updateHostTerminals { $0.add(record, for: $1) }
        let session = terminals.add(host: record)
        connect(session, to: hosts.terminal(record, initial: connection)).remote.notice = notice
        open(session.entry)
    }

    // MARK: Closing

    /// Close on a terminal's row. A busy one asks first; one whose host can't be reached stays
    /// until the person removes it.
    func closeHostTerminal(_ id: SmartEntry.ID, confirmed: Bool = false) {
        guard let terminal = hostTerminal(id) else { return forgetHostTerminal(id) }
        let host = terminal.remote.record.hostName
        if !confirmed, let command = terminal.remote.terminal?.foreground, !terminal.remote.isOver {
            terminalAlert = .busy(id, command: command, host: host)
            return
        }
        Task { [weak self] in
            let result = await terminal.remote.end(confirmed: confirmed)
            guard let self, terminals.session(id) != nil else { return }
            switch result {
            case .ended: forgetHostTerminal(id)
            case .busy(let command): terminalAlert = .busy(id, command: command, host: host)
            case .unreachable: terminalAlert = .unreachable(id, host: host)
            }
        }
    }

    func forgetHostTerminal(_ id: SmartEntry.ID) {
        hostTerminals.removeValue(forKey: id)?.remote.detach()
        updateHostTerminals { $0.remove(id, for: $1) }
        terminals.remove(id)
        removeFromLayout(id)
    }
}

struct IPadTerminalOptionsSheet: View {
    @ObservedObject var options: TerminalOptionsModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if !options.hosts.isEmpty { TerminalOptionsFields(options) }
                } footer: {
                    TerminalOptionsDetails(options)
                }
            }
            .navigationTitle("New Terminal")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    if options.isOpening { ProgressView() } else {
                        Button(title) { options.open() }.disabled(!options.canOpen)
                    }
                }
            }
        }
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
#endif
