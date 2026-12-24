import EditorCore
import PreCore
import PreHostClient
import SwiftUI

/// New Terminal with Options: which machine and which copy of the project a shell opens in, or
/// a shell already running on a host to come back to.
@MainActor
public final class TerminalOptionsModel: ObservableObject, Identifiable {
    public enum Folder: Hashable, Sendable {
        case current, syncedFolder, hostFolder, newWorktree, join(String), reattach(ProcessRunID)
    }

    public enum Choice {
        case local(Folder)
        /// In the synced folder or a new worktree, once the files are there.
        case newOnHost(ExecutionHostProfile, inNewWorktree: Bool)
        /// Running, over a connection it can keep using.
        case attach(HostTerminalRecord, HostConnection)
    }

    /// Nil is this device.
    @Published public var hostID: UUID? { didSet { if hostID != oldValue { load() } } }
    @Published public var folder: Folder
    @Published public private(set) var worktrees: [ManagedWorktreeStatus] = []
    @Published public private(set) var running: [RunInfo] = []
    @Published public private(set) var isLoading = false
    @Published public private(set) var isOpening = false
    @Published public private(set) var problem: String?

    public let hosts: [ExecutionHostProfile]
    let localWorktrees: (() async throws -> [ManagedWorktreeStatus])?
    let hasGit: Bool
    let hostFolder: (UUID) -> RemoteWorkspaceFolder?
    private let hostBranch: (RemoteWorkspaceFolder) async -> String?
    @Published private(set) var branch: String?
    private let backend: any HostBackend
    private let fallbackWorkspace: Identity<Workspace>
    private let project: () throws -> Identity<Workspace>
    private let shown: Set<ProcessRunID>
    private let choose: (Choice) -> Void
    private let preferred: String?
    private let preferredHost: UUID?
    private var connection: HostConnection?
    private var work: Task<Void, Never>?
    private var isClosed = false

    /// `localWorktrees` lists this device's copies, or is nil where nothing runs locally (iPad).
    /// `shown` are the host terminals already open here. `joining` preselects a worktree.
    public init(hosts: HostsModel, hostID: UUID?, joining: String? = nil, hasGit: Bool, shown: Set<ProcessRunID>,
                localWorktrees: (() async throws -> [ManagedWorktreeStatus])? = nil,
                hostFolder: @escaping (UUID) -> RemoteWorkspaceFolder? = { _ in nil },
                hostBranch: @escaping (RemoteWorkspaceFolder) async -> String? = { _ in nil },
                project: @escaping () throws -> Identity<Workspace>, choose: @escaping (Choice) -> Void) {
        self.hosts = hosts.list.hosts
        backend = hosts.backend
        fallbackWorkspace = hosts.list.device
        self.hasGit = hasGit
        self.shown = shown
        self.localWorktrees = localWorktrees
        self.hostFolder = hostFolder
        self.hostBranch = hostBranch
        self.project = project
        self.choose = choose
        preferred = joining
        let place = hostID ?? (localWorktrees == nil ? hosts.list.hosts.first?.id : nil)
        preferredHost = place
        self.hostID = place
        folder = .current
        load()
    }

    public var host: ExecutionHostProfile? { hosts.first { $0.id == hostID } }
    public var linkedRemotePath: String? { hostID.flatMap(hostFolder)?.path }

    public var canOpen: Bool {
        guard !isOpening, hostID == nil || host != nil else { return false }
        switch folder {
        case .current: return hostID == nil && localWorktrees != nil
        // Not while loading: a worktree to join may still be selected, and opening reuses this connection.
        case .syncedFolder: return hostID != nil
        case .hostFolder: return hostID != nil && !isLoading
        case .newWorktree: return hasGit || hostID != nil
        case .join, .reattach: return !isLoading
        }
    }

    public func load() {
        work?.cancel()
        close()
        isClosed = false
        problem = nil
        worktrees = []
        running = []
        branch = nil
        folder = hostID != nil ? (hostID.flatMap(hostFolder)?.isChosen == true ? .hostFolder : .syncedFolder) : localWorktrees != nil ? .current : .newWorktree
        guard hostID != nil || hasGit else { isLoading = false; return }
        guard hostID == nil || host != nil else { isLoading = false; return }
        isLoading = true
        let host = host
        work = Task { [weak self] in
            guard let self else { return }
            do {
                if let host {
                    let workspaceID = (try? project()) ?? fallbackWorkspace
                    let open = try await backend.open(host, workspace: workspaceID) { _ in }
                    guard !Task.isCancelled, !isClosed else { return open.close() }
                    connection = open
                    let list = try await open.worktrees()
                    guard case .runs(let runs) = try await open.call(.runs) else { throw HostConnectionError.unexpected("runs") }
                    let checkedOut: String? = if let linked = hostFolder(host.id) { await hostBranch(linked) } else { nil }
                    guard !Task.isCancelled else { return }
                    branch = checkedOut
                    worktrees = list.filter { $0.problem == nil }
                    running = runs.filter { $0.terminal != nil && $0.outcome == nil && !self.shown.contains($0.run.id) }
                } else {
                    let list = try await localWorktrees?() ?? []
                    guard !Task.isCancelled else { return }
                    worktrees = list.filter { $0.problem == nil }
                }
                if let preferred, hostID == preferredHost {
                    if let status = worktrees.first(where: { $0.id == preferred }) {
                        folder = status.isSyncedFolder ? .syncedFolder : .join(preferred)
                    } else {
                        problem = "Worktree \(preferred.prefix(8)) is no longer available."
                    }
                }
            } catch {
                guard !Task.isCancelled else { return }
                problem = error.localizedDescription
            }
            isLoading = false
        }
    }

    public func open() {
        guard canOpen else { return }
        guard let host else { return choose(.local(folder)) }
        problem = nil
        switch folder {
        case .current: return
        case .hostFolder:
            let directory = linkedRemotePath ?? ""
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
                    hand(over: try await RemoteTerminal.start(inDirectory: directory, host: host, over: openConnection), openConnection)
                } catch {
                    problem = error.localizedDescription
                }
                isOpening = false
                if isClosed { close() }
            }
        case .syncedFolder, .newWorktree:
            close()
            choose(.newOnHost(host, inNewWorktree: folder == .newWorktree))
        case .reattach(let id):
            guard let info = running.first(where: { $0.run.id == id }), let connection, let instance = connection.info?.instance else { return load() }
            let tree = worktree(of: info)
            hand(over: HostTerminalRecord(hostID: host.id, hostName: host.name, instance: instance, run: info.run,
                                          path: tree?.path ?? info.terminal?.directory ?? "",
                                          place: tree.map { $0.isSyncedFolder ? .syncedFolder : .worktree } ?? .hostFolder), connection)
        case .join(let id):
            guard let status = worktrees.first(where: { $0.id == id }), let value = UUID(uuidString: id), let connection else { return load() }
            isOpening = true
            work = Task { [weak self] in
                guard let self else { return }
                do {
                    let tree = Worktree(id: Identity(value), workspace: try project(), host: Identity(host.id))
                    hand(over: try await RemoteTerminal.start(in: tree, path: status.path, place: .joinedWorktree, host: host, over: connection), connection)
                } catch {
                    problem = error.localizedDescription
                }
                isOpening = false
                if isClosed { close() }
            }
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

    func worktree(of info: RunInfo) -> ManagedWorktreeStatus? {
        worktrees.first { $0.id == info.run.worktree.id.value.uuidString.lowercased() }
    }
}

/// The sheet's fields, for a Mac form or an iPad one. Buttons belong to each app's sheet.
public struct TerminalOptionsFields: View {
    @ObservedObject var options: TerminalOptionsModel

    public init(_ options: TerminalOptionsModel) { self.options = options }

    private typealias Picks = DestinationPicker<UUID?, TerminalOptionsModel.Folder>

    public var body: some View {
        Picks("Open on", places: places, place: $options.hostID,
              "Folder", folders: folders, folder: $options.folder)
            .disabled(options.isOpening)
    }

    private var places: [Picks.Choice<UUID?>] {
        (options.localWorktrees == nil ? [] : [.init("This Mac", nil)]) + options.hosts.map { .init($0.name, $0.id) }
    }

    private var folders: [[Picks.Choice<TerminalOptionsModel.Folder>]] {
        var fresh: [Picks.Choice<TerminalOptionsModel.Folder>] = []
        if options.hostID == nil, options.localWorktrees != nil { fresh.append(.init("Current Workspace", .current)) }
        if options.hostID != nil {
            fresh.append(.init("Synced Folder", .syncedFolder))
            fresh.append(.init(options.linkedRemotePath != nil ? "Host Folder" : "Host Home", .hostFolder))
        }
        if options.hasGit || options.hostID != nil { fresh.append(.init("New Worktree", .newWorktree)) }
        return [fresh,
                options.running.map { info in
                    let whereText = options.worktree(of: info).map { $0.isSyncedFolder ? "synced folder" : String($0.id.prefix(8)) }
                        ?? info.terminal?.directory ?? "host folder"
                    return .init("Reattach to \(info.terminal?.foreground ?? "shell") in \(whereText)",
                                 .reattach(info.run.id))
                },
                options.worktrees.filter { !$0.isSyncedFolder }.map { .init("Join \($0.id.prefix(8)) · \($0.label)", .join($0.id)) }]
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
                    Text("Looking for worktrees on \(options.host?.name ?? "this Mac")…")
                }
                .foregroundStyle(.secondary)
            }
            if options.hosts.isEmpty, options.localWorktrees == nil {
                Text("Add and verify a host in Hosts first.").foregroundStyle(.secondary)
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
        case .hostFolder: options.linkedRemotePath ?? "~"
        case .join(let id): options.worktrees.first { $0.id == id }?.path
        case .reattach(let id):
            options.running.first { $0.run.id == id }.flatMap { $0.terminal?.directory ?? options.worktree(of: $0)?.path }
        default: nil
        }
    }

    private var explanation: String {
        switch options.folder {
        case .current: return "Opens in the workspace folder and can change its files."
        case .syncedFolder: return "Your files on \(options.host?.name ?? "the host"), updated before the shell opens. Tasks there use the same folder."
        case .hostFolder:
            if options.linkedRemotePath != nil {
                return "Opens in the host’s own files\(options.branch.map { ", now on \($0)" } ?? ""). Local edits here aren’t synced to it."
            }
            return "Opens a login shell in your home folder on \(options.host?.name ?? "the host"). Local edits here aren’t synced to it."
        case .newWorktree:
            return options.host.map { "A separate copy on \($0.name) of the files as they are now. It starts without build caches." }
                ?? "Copies HEAD and your changes into a separate worktree and opens a shell in it. Your files stay as they are."
        case .join(let id):
            let status = options.worktrees.first { $0.id == id }
            return "Opens in this worktree exactly as it is. " + (status.map { $0.summary + "." } ?? "")
        case .reattach: return "Continues this shell where it is."
        }
    }
}

/// Above a host terminal: which machine and folder it's in, and anything wrong with the connection.
public struct HostTerminalBar: View {
    @ObservedObject var remote: RemoteTerminal

    public init(_ remote: RemoteTerminal) { self.remote = remote }

    public var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Label(remote.record.hostName, systemImage: "server.rack").fontWeight(.medium).fixedSize()
                if let place {
                    Text(place)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background(.quaternary, in: Capsule())
                        .fixedSize()
                }
                Text(remote.terminal?.directory ?? remote.record.path)
                    .foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
                    .textSelection(.enabled)
                    .help(remote.record.path)
                Spacer(minLength: 0)
                status
            }
            if let detail { message(detail) }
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
    }

    /// Only exceptions are named: the synced folder is the default.
    private var place: String? {
        switch remote.record.place {
        case .syncedFolder: nil
        case .worktree, .joinedWorktree: "Worktree \(remote.record.worktreeID.prefix(8))"
        case .hostFolder: "Host folder"
        }
    }

    private func message(_ text: String) -> some View {
        Label(text, systemImage: "exclamationmark.triangle").foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
    }

    private var detail: String? {
        switch remote.state {
        case .waiting(let reason), .stopped(let reason), .lost(let reason): reason
        default: nil
        }
    }

    @ViewBuilder private var status: some View {
        switch remote.state {
        case .attached: Text(remote.terminal?.foreground ?? "Connected").foregroundStyle(.secondary).fixedSize()
        case .connecting:
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text("Connecting…").foregroundStyle(.secondary)
            }
            .fixedSize()
        case .waiting, .stopped: Button("Retry") { remote.attach() }.controlSize(.small)
        case .detached: Button("Attach") { remote.attach() }.controlSize(.small)
        case .ended, .lost: Text("Ended").foregroundStyle(.secondary).fixedSize()
        }
    }
}
