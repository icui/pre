import EditorCore
import PreCore
import PreHostClient
import PreWorkspaceUI
import SwiftUI

/// New Terminal with Options: which machine and folder a shell opens in, or
/// a shell already running on a host to come back to.
@MainActor
public final class TerminalOptionsModel: ObservableObject, Identifiable {
    public enum Folder: Hashable, Sendable {
        case current, syncedFolder, worktree(ChosenWorktree), hostHome, reattach(ProcessRunID)
    }

    public enum Choice {
        case local
        /// In the synced folder, once the files are there, or in a worktree as it is.
        case newOnHost(ExecutionHostProfile, ChosenWorktree?)
        /// Running, over a connection it can keep using.
        case attach(HostTerminalRecord, HostConnection)
    }

    /// Nil is this device.
    @Published public var hostID: UUID? { didSet { if hostID != oldValue { load() } } }
    @Published public var folder: Folder
    /// The host's synced folder, to recognize shells in it.
    private var syncedFolder: ManagedWorktreeStatus?
    /// The host's worktrees on their own branches.
    @Published public private(set) var worktrees: [ManagedWorktreeStatus] = []
    /// The workspace's choice for `preferredHost`.
    private let preferred: (host: UUID?, worktree: ChosenWorktree?)
    @Published public private(set) var running: [RunInfo] = []
    @Published public private(set) var isLoading = false
    @Published public private(set) var isOpening = false
    @Published public private(set) var problem: String?

    public let hosts: [ExecutionHostProfile]
    let runsLocally: Bool
    /// The workspace's host when it was removed, so another isn't taken for it.
    let missingHost: String?
    private let backend: any HostBackend
    private let fallbackWorkspace: Identity<Workspace>
    private let project: () throws -> Identity<Workspace>
    private let shown: Set<ProcessRunID>
    private let initialSize: (columns: Int, rows: Int)
    private let choose: (Choice) -> Void
    private var connection: HostConnection?
    private var work: Task<Void, Never>?
    private var isClosed = false

    /// `runsLocally` is false where shells run only on hosts (iPad). `shown` are the host
    /// terminals already open here. With no `hostID` where only hosts run shells, the person chooses one.
    public init(hosts: HostsModel, hostID: UUID?, worktree: ChosenWorktree? = nil, missingHost: String? = nil, runsLocally: Bool, shown: Set<ProcessRunID>,
                initialSize: (columns: Int, rows: Int) = (80, 24),
                project: @escaping () throws -> Identity<Workspace>, choose: @escaping (Choice) -> Void) {
        self.hosts = hosts.list.hosts
        backend = hosts.backend
        fallbackWorkspace = hosts.list.device
        self.shown = shown
        self.initialSize = initialSize
        self.runsLocally = runsLocally
        self.missingHost = missingHost
        self.project = project
        self.choose = choose
        preferred = (hostID, worktree)
        self.hostID = hostID
        folder = .current
        load()
    }

    public var host: ExecutionHostProfile? { hosts.first { $0.id == hostID } }

    public var canOpen: Bool {
        guard !isOpening, hostID == nil || host != nil else { return false }
        switch folder {
        case .current: return hostID == nil && runsLocally
        case .syncedFolder, .worktree: return hostID != nil
        // Opening reuses the connection being made.
        case .hostHome: return hostID != nil && !isLoading
        case .reattach: return !isLoading
        }
    }

    public func load() {
        work?.cancel()
        close()
        isClosed = false
        problem = nil
        syncedFolder = nil
        running = []
        worktrees = []
        folder = hostID == nil ? .current : hostID == preferred.host ? preferred.worktree.map(Folder.worktree) ?? .syncedFolder : .syncedFolder
        guard let host else { isLoading = false; return }
        isLoading = true
        work = Task { [weak self] in
            guard let self else { return }
            do {
                let workspaceID = (try? project()) ?? fallbackWorkspace
                let open = try await backend.open(host, workspace: workspaceID) { _ in }
                guard !Task.isCancelled, !isClosed else { return open.close() }
                connection = open
                let list = try await open.worktrees()
                guard case .runs(let runs) = try await open.call(.runs) else { throw HostConnectionError.unexpected("runs") }
                guard !Task.isCancelled else { return }
                syncedFolder = list.first(where: \.isSyncedFolder)
                worktrees = list.filter { $0.branch != nil }
                // The one chosen before may be gone.
                if case .worktree(let chosen) = folder, !worktrees.contains(where: { $0.id == chosen.id }) { folder = .syncedFolder }
                running = runs.filter { $0.terminal != nil && $0.outcome == nil && !self.shown.contains($0.run.id) }
            } catch {
                guard !Task.isCancelled else { return }
                problem = error.localizedDescription
            }
            isLoading = false
        }
    }

    public func open() {
        guard canOpen else { return }
        guard let host else { return choose(.local) }
        problem = nil
        switch folder {
        case .current: return
        case .hostHome:
            isOpening = true
            work = Task { [weak self] in
                guard let self else { return }
                do {
                    let openConnection: HostConnection
                    if let existing = connection, existing.isOpen {
                        openConnection = existing
                    } else {
                        let workspaceID = (try? project()) ?? fallbackWorkspace
                        openConnection = try await backend.open(host, workspace: workspaceID) { _ in }
                        connection = openConnection
                    }
                    hand(over: try await RemoteTerminal.start(inDirectory: "", host: host, over: openConnection,
                                                              columns: initialSize.columns, rows: initialSize.rows), openConnection)
                } catch {
                    problem = error.localizedDescription
                }
                isOpening = false
                if isClosed { close() }
            }
        case .syncedFolder:
            close()
            choose(.newOnHost(host, nil))
        case .worktree(let chosen):
            close()
            choose(.newOnHost(host, chosen))
        case .reattach(let id):
            guard let info = running.first(where: { $0.run.id == id }), let connection, let instance = connection.info?.instance else { return load() }
            let synced = isInSyncedFolder(info), worktree = worktree(of: info)
            hand(over: HostTerminalRecord(hostID: host.id, hostName: host.name, instance: instance, run: info.run,
                                          path: (synced ? syncedFolder?.path : worktree?.path) ?? info.terminal?.directory ?? "",
                                          place: synced ? .syncedFolder : .hostFolder,
                                          worktree: worktree.map(Self.chosen)), connection)
        }
    }

    private func hand(over record: HostTerminalRecord, _ connection: HostConnection) {
        self.connection = nil
        choose(.attach(record, connection))
    }

    /// The sheet went away. A shell being opened right then is still handed over.
    public func close() {
        isClosed = true
        guard !isOpening else { return }
        connection?.close()
        connection = nil
    }

    static func chosen(_ status: ManagedWorktreeStatus) -> ChosenWorktree {
        ChosenWorktree(id: status.id, branch: status.branch?.name ?? status.label)
    }

    func worktree(of info: RunInfo) -> ManagedWorktreeStatus? {
        worktrees.first { $0.id == info.run.worktree.id.value.uuidString.lowercased() }
    }

    func isInSyncedFolder(_ info: RunInfo) -> Bool {
        syncedFolder?.id == info.run.worktree.id.value.uuidString.lowercased()
    }
}

/// The sheet's fields, for a Mac form or an iPad one. Buttons belong to each app's sheet.
public struct TerminalOptionsFields: View {
    @ObservedObject var options: TerminalOptionsModel

    public init(_ options: TerminalOptionsModel) { self.options = options }

    public var body: some View {
        Group {
            Picker("Run terminal on", selection: $options.hostID) {
                if options.runsLocally { Text("This Mac").tag(UUID?.none) }
                else if options.hostID == nil { Text("Choose Host").tag(UUID?.none) }
                ForEach(options.hosts) { Text($0.name).tag(Optional($0.id)) }
            }
            if options.runsLocally || options.hostID != nil {
                Picker("Folder", selection: $options.folder) {
                    if options.hostID == nil {
                        Text("Current Workspace").tag(TerminalOptionsModel.Folder.current)
                    } else {
                        Text("Synced Copy").tag(TerminalOptionsModel.Folder.syncedFolder)
                        // Listed before the host answers when it's the workspace's choice.
                        let known = options.worktrees.map(TerminalOptionsModel.chosen)
                        if case .worktree(let chosen) = options.folder, !known.contains(chosen) {
                            Text("Worktree \(chosen.branch)").tag(TerminalOptionsModel.Folder.worktree(chosen))
                        }
                        ForEach(known, id: \.id) { Text("Worktree \($0.branch)").tag(TerminalOptionsModel.Folder.worktree($0)) }
                        Text("Host Home").tag(TerminalOptionsModel.Folder.hostHome)
                    }
                    if !options.running.isEmpty { Divider() }
                    ForEach(options.running, id: \.run.id) { info in
                        let place = options.isInSyncedFolder(info) ? "synced copy" : options.worktree(of: info)?.branch?.name ?? info.terminal?.directory ?? "host folder"
                        Text("Reattach to \(info.terminal?.foreground ?? "shell") in \(place)").tag(TerminalOptionsModel.Folder.reattach(info.run.id))
                    }
                }
            }
        }
        .disabled(options.isOpening)
    }
}

/// What the choice means, under the fields.
public struct TerminalOptionsDetails: View {
    @ObservedObject var options: TerminalOptionsModel

    public init(_ options: TerminalOptionsModel) { self.options = options }

    public var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if options.isLoading {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("Looking for shells on \(options.host?.name ?? "the host")…")
                }
                .foregroundStyle(.secondary)
            }
            if let missing = options.missingHost {
                Label("\(missing) is no longer in Settings › Hosts. Choose where to run this terminal.", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
            }
            if options.hosts.isEmpty, !options.runsLocally {
                Text("Add and verify a host in Settings › Hosts first.").foregroundStyle(.secondary)
            } else if options.hostID == nil, !options.runsLocally {
                Text("Terminals need a host. Your files stay on this iPad.").foregroundStyle(.secondary)
            } else {
                Text(explanation).foregroundStyle(.secondary)
                if let path { Text(path).font(.callout.monospaced()).textSelection(.enabled) }
                if let host = options.host {
                    Text("The shell uses your account on \(host.name) and can change any file it can. It keeps running there when you disconnect.")
                        .foregroundStyle(.secondary)
                }
            }
            if let problem = options.problem {
                HStack(alignment: .firstTextBaseline) {
                    Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(.red).textSelection(.enabled)
                    Button("Retry") { options.load() }.controlSize(.small)
                }
            }
        }
        .font(.callout)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityIdentifier("PreTerminalDestination")
    }

    private var path: String? {
        switch options.folder {
        case .hostHome: "~"
        case .reattach(let id):
            options.running.first { $0.run.id == id }?.terminal?.directory
        default: nil
        }
    }

    private var explanation: String {
        switch options.folder {
        case .current: return "Opens in the workspace folder and can change its files."
        case .syncedFolder: return "Your files on \(options.host?.name ?? "the host"), updated before the shell opens. Tasks there use the same folder."
        case .worktree(let chosen): return "The branch \(chosen.branch) on \(options.host?.name ?? "the host"). Your files here aren’t sent to it."
        case .hostHome:
            return "Opens a login shell in your home folder on \(options.host?.name ?? "the host"). Local edits here aren’t synced to it."
        case .reattach: return "Continues this shell where it is."
        }
    }
}

public extension RemoteTerminal {
    /// Short host and current-path postfix for a terminal pane header, omitting the host name
    /// when the title already starts with it, noting unsynced host folders, and showing the
    /// live remote directory once the shell leaves its starting folder.
    func headerPostfix(for title: String) -> String? {
        let host = record.hostName
        let titleNamesHost = title == host || title.hasPrefix("\(host) ")
        var parts: [String] = []
        if !titleNamesHost { parts.append(host) }
        if record.place == .hostFolder { parts.append("Host folder") }
        if let worktree = record.worktree { parts.append(worktree.branch) }
        if let path = headerPathPostfix { parts.append(path) }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private var headerPathPostfix: String? {
        guard let rawCurrent = terminal?.directory, !rawCurrent.isEmpty else { return nil }
        let current = Self.normalizedRemotePath(rawCurrent)
        let base = Self.normalizedRemotePath(record.path)
        if !base.isEmpty {
            if current == base { return nil }
            let prefix = base == "/" ? "/" : base + "/"
            if current.hasPrefix(prefix) {
                return String(current.dropFirst(prefix.count))
            }
        }
        return current
    }

    private static func normalizedRemotePath(_ path: String) -> String {
        guard path.count > 1 else { return path }
        var result = path
        while result.count > 1 && result.hasSuffix("/") { result.removeLast() }
        return result
    }

    /// Hover tooltip describing the host, current remote folder, running command, and sync note.
    var headerSummary: String {
        let path = terminal?.directory ?? record.path
        var lines = ["\(record.hostName): \(path)"]
        if let command = terminal?.foreground { lines.append("Running \(command)") }
        if record.place == .hostFolder { lines.append("Host folder: local edits aren’t synced here") }
        return lines.joined(separator: "\n")
    }
}

/// Pane header title for a host terminal: shows the entry title with a muted host postfix
/// and a tooltip with the host, remote folder, and running command.
public struct HostTerminalPaneTitle: View {
    let entry: SmartEntry
    @ObservedObject var remote: RemoteTerminal
    let provisional: Bool
    let iconColor: Color

    public init(entry: SmartEntry, remote: RemoteTerminal, provisional: Bool,
                iconColor: Color = PaneColors.secondary) {
        self.entry = entry
        self.remote = remote
        self.provisional = provisional
        self.iconColor = iconColor
    }

    public var body: some View {
        PaneTitle(
            entry: entry,
            provisional: provisional,
            iconColor: iconColor,
            postfix: remote.headerPostfix(for: entry.title)
        )
        .help(remote.headerSummary)
        .accessibilityValue(remote.headerSummary)
        .accessibilityIdentifier("PreHostTerminalTitle")
    }
}

/// Transient connection state in a host terminal's pane header: connecting spinner, Attach
/// button when detached, or Ended. Empty during normal attached use.
public struct HostTerminalStatus: View {
    @ObservedObject var remote: RemoteTerminal

    public init(_ remote: RemoteTerminal) { self.remote = remote }

    public var body: some View {
        Group {
            switch remote.state {
            case .connecting: ProgressView().controlSize(.small).accessibilityLabel("Connecting")
            case .detached: Button("Attach") { remote.attach() }.controlSize(.small).fixedSize()
            case .ended, .lost: Text("Ended").fixedSize()
            case .attached, .waiting, .stopped: EmptyView()
            }
        }
        .font(PopupMetrics.headerDetailFont)
        .foregroundStyle(.paneSecondary)
    }
}

/// Above a host terminal, only while something is wrong: a lost connection, or output or input
/// that went missing.
public struct HostTerminalBar: View {
    @ObservedObject var remote: RemoteTerminal
    /// Kept while a retry is connecting, so the terminal doesn't resize with every attempt.
    @State private var retryReason: String?

    public init(_ remote: RemoteTerminal) { self.remote = remote }

    public var body: some View {
        VStack(spacing: 0) {
            if problem != nil || remote.notice != nil {
                VStack(alignment: .leading, spacing: 6) {
                    if let problem {
                        HStack(alignment: .firstTextBaseline) {
                            message(problem)
                            Spacer(minLength: 0)
                            if !remote.isOver {
                                Button("Retry") { remote.attach() }
                                    .controlSize(.small)
                                    .disabled(remote.state == .connecting)
                            }
                        }
                    }
                    if let notice = remote.notice {
                        HStack(alignment: .firstTextBaseline) {
                            message(notice)
                            Spacer(minLength: 0)
                            Button { remote.notice = nil } label: { Image(systemName: "xmark") }
                                .buttonStyle(.borderless)
                                .accessibilityLabel("Dismiss")
                        }
                    }
                }
                .font(.callout)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("PreHostTerminalBar")
                Divider()
            }
        }
        .onChange(of: remote.state, initial: true) { _, state in
            switch state {
            case .waiting(let reason), .stopped(let reason): retryReason = reason
            case .connecting: break
            case .attached, .detached, .ended, .lost: retryReason = nil
            }
        }
    }

    private var problem: String? {
        switch remote.state {
        case .waiting(let reason), .stopped(let reason), .lost(let reason): reason
        case .connecting: retryReason
        case .attached, .detached, .ended: nil
        }
    }

    private func message(_ text: String) -> some View {
        Label(text, systemImage: "exclamationmark.triangle").foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
    }
}

/// What a host is doing for a terminal or task that hasn't started there yet.
public struct HostStartingStatus: View {
    @ObservedObject var sync: HostSync
    let hostID: UUID
    let hostName: String

    public init(sync: HostSync, hostID: UUID, hostName: String) {
        self.sync = sync
        self.hostID = hostID
        self.hostName = hostName
    }

    public var body: some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small)
            Text(sync.activity[hostID] ?? "Connecting to \(hostName)…")
        }
        .foregroundStyle(.paneSecondary)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("PreHostStartingStatus")
    }
}

/// A host terminal's pane before its shell runs: progress, or why it couldn't be opened, with
/// `actions` to go on from there.
public struct HostTerminalStartingView<Actions: View>: View {
    let start: TerminalSession.HostStart
    let sync: HostSync
    let actions: Actions

    public init(_ start: TerminalSession.HostStart, sync: HostSync, @ViewBuilder actions: () -> Actions) {
        self.start = start
        self.sync = sync
        self.actions = actions()
    }

    public var body: some View {
        Group {
            if let failure = start.failure {
                ContentUnavailableView {
                    Label("Couldn’t Open Terminal on \(start.hostName)", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(failure).textSelection(.enabled)
                } actions: {
                    actions
                }
            } else {
                HostStartingStatus(sync: sync, hostID: start.hostID, hostName: start.hostName)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
