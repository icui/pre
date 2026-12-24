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
        case current, syncedFolder, hostHome, reattach(ProcessRunID)
    }

    public enum Choice {
        case local
        /// In the synced folder, once the files are there.
        case newOnHost(ExecutionHostProfile)
        /// Running, over a connection it can keep using.
        case attach(HostTerminalRecord, HostConnection)
    }

    /// Nil is this device.
    @Published public var hostID: UUID? { didSet { if hostID != oldValue { load() } } }
    @Published public var folder: Folder
    /// The host's synced folder, to recognize shells in it.
    private var syncedFolder: ManagedWorktreeStatus?
    @Published public private(set) var running: [RunInfo] = []
    @Published public private(set) var isLoading = false
    @Published public private(set) var isOpening = false
    @Published public private(set) var problem: String?

    public let hosts: [ExecutionHostProfile]
    let runsLocally: Bool
    private let backend: any HostBackend
    private let fallbackWorkspace: Identity<Workspace>
    private let project: () throws -> Identity<Workspace>
    private let shown: Set<ProcessRunID>
    private let choose: (Choice) -> Void
    private var connection: HostConnection?
    private var work: Task<Void, Never>?
    private var isClosed = false

    /// `runsLocally` is false where shells run only on hosts (iPad). `shown` are the host
    /// terminals already open here.
    public init(hosts: HostsModel, hostID: UUID?, runsLocally: Bool, shown: Set<ProcessRunID>,
                project: @escaping () throws -> Identity<Workspace>, choose: @escaping (Choice) -> Void) {
        self.hosts = hosts.list.hosts
        backend = hosts.backend
        fallbackWorkspace = hosts.list.device
        self.shown = shown
        self.runsLocally = runsLocally
        self.project = project
        self.choose = choose
        self.hostID = hostID ?? (runsLocally ? nil : hosts.list.hosts.first?.id)
        folder = .current
        load()
    }

    public var host: ExecutionHostProfile? { hosts.first { $0.id == hostID } }

    public var canOpen: Bool {
        guard !isOpening, hostID == nil || host != nil else { return false }
        switch folder {
        case .current: return hostID == nil && runsLocally
        case .syncedFolder: return hostID != nil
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
        folder = hostID != nil ? .syncedFolder : .current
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
                    hand(over: try await RemoteTerminal.start(inDirectory: "", host: host, over: openConnection), openConnection)
                } catch {
                    problem = error.localizedDescription
                }
                isOpening = false
                if isClosed { close() }
            }
        case .syncedFolder:
            close()
            choose(.newOnHost(host))
        case .reattach(let id):
            guard let info = running.first(where: { $0.run.id == id }), let connection, let instance = connection.info?.instance else { return load() }
            let synced = isInSyncedFolder(info)
            hand(over: HostTerminalRecord(hostID: host.id, hostName: host.name, instance: instance, run: info.run,
                                          path: (synced ? syncedFolder?.path : nil) ?? info.terminal?.directory ?? "",
                                          place: synced ? .syncedFolder : .hostFolder), connection)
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
            Picker("Open on", selection: $options.hostID) {
                if options.runsLocally { Text("This Mac").tag(UUID?.none) }
                ForEach(options.hosts) { Text($0.name).tag(Optional($0.id)) }
            }
            Picker("Folder", selection: $options.folder) {
                if options.hostID == nil {
                    Text("Current Workspace").tag(TerminalOptionsModel.Folder.current)
                } else {
                    Text("Synced Folder").tag(TerminalOptionsModel.Folder.syncedFolder)
                    Text("Host Home").tag(TerminalOptionsModel.Folder.hostHome)
                }
                if !options.running.isEmpty { Divider() }
                ForEach(options.running, id: \.run.id) { info in
                    let place = options.isInSyncedFolder(info) ? "synced folder" : info.terminal?.directory ?? "host folder"
                    Text("Reattach to \(info.terminal?.foreground ?? "shell") in \(place)").tag(TerminalOptionsModel.Folder.reattach(info.run.id))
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
            if options.hosts.isEmpty, !options.runsLocally {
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
        case .hostHome:
            return "Opens a login shell in your home folder on \(options.host?.name ?? "the host"). Local edits here aren’t synced to it."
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
                        .foregroundStyle(.paneSecondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background(.quaternary, in: Capsule())
                        .fixedSize()
                }
                Text(remote.terminal?.directory ?? remote.record.path)
                    .foregroundStyle(.paneSecondary).lineLimit(1).truncationMode(.head)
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
        case .attached: Text(remote.terminal?.foreground ?? "Connected").foregroundStyle(.paneSecondary).fixedSize()
        case .connecting:
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text("Connecting…").foregroundStyle(.paneSecondary)
            }
            .fixedSize()
        case .waiting, .stopped: Button("Retry") { remote.attach() }.controlSize(.small)
        case .detached: Button("Attach") { remote.attach() }.controlSize(.small)
        case .ended, .lost: Text("Ended").foregroundStyle(.paneSecondary).fixedSize()
        }
    }
}
