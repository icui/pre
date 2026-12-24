import SwiftUI
import PreCore
import PreHostClient

public struct ClonedHostWorkspace: Sendable {
    public let localURL: URL
    public let hostID: UUID
    public let hostName: String
    public let useHost: Bool

    public init(localURL: URL, hostID: UUID, hostName: String, useHost: Bool) {
        self.localURL = localURL
        self.hostID = hostID
        self.hostName = hostName
        self.useHost = useHost
    }
}

public struct HostCloneFields: View {
    @ObservedObject var hosts: HostsModel
    @Binding var busy: Bool
    let parent: URL
    let install: (URL, URL, String) async throws -> Void
    let opened: (ClonedHostWorkspace) -> Void
    private final class Fields: ObservableObject {
        @Published var hostID: UUID?
        @Published var path = ""
        @Published var name = ""
        @Published var preview: CloneSource?
        @Published var remember = true
        @Published var error: String?

        init(hostID: UUID?) { self.hostID = hostID }
    }

    @StateObject private var fields: Fields

    public init(hosts: HostsModel, busy: Binding<Bool>, parent: URL,
                install: @escaping (URL, URL, String) async throws -> Void,
                opened: @escaping (ClonedHostWorkspace) -> Void) {
        self.hosts = hosts
        _busy = busy
        self.parent = parent
        self.install = install
        self.opened = opened
        _fields = StateObject(wrappedValue: Fields(hostID: hosts.selected?.id ?? hosts.list.hosts.first?.id))
    }

    private var host: ExecutionHostProfile? { hosts.list.hosts.first { $0.id == fields.hostID } }

    public var body: some View {
        Section {
            Text("Makes a one-time copy of a repository’s current branch and its history. Uncommitted changes, other branches and remotes aren’t included, and the copy doesn’t stay connected to the original.")
                .foregroundStyle(.secondary)
            if hosts.list.hosts.isEmpty {
                Text("Add and verify a host in Settings › Hosts first.")
            } else {
                Picker("Host", selection: $fields.hostID) {
                    ForEach(hosts.list.hosts) { Text($0.name).tag(Optional($0.id)) }
                }
                .onChange(of: fields.hostID) {
                    fields.path = ""
                    fields.preview = nil
                    fields.error = nil
                }
                TextField("Absolute repository path", text: $fields.path)
                    .autocorrectionDisabled()
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    #endif
                    .onChange(of: fields.path) { fields.preview = nil; fields.error = nil }
                Button("Preview Branch") { run { connection in
                    guard case .cloneSource(let source) = try await connection.call(.previewClone(path: fields.path)) else {
                        throw HostConnectionError.unexpected("branch")
                    }
                    fields.preview = source
                    fields.name = URL(fileURLWithPath: source.path).lastPathComponent
                } }.disabled(!fields.path.hasPrefix("/"))
            }
        }
        if let preview = fields.preview {
            Section {
                LabeledContent("Branch", value: preview.branch)
                TextField("Project name", text: $fields.name)
                Text(parent.appendingPathComponent(fields.name).path).font(.caption)
                Toggle("Run tasks and terminals on this host", isOn: $fields.remember).toggleStyle(.switch)
                Button("Copy") { run { connection in try await clone(preview, over: connection) } }
                    .disabled(fields.name.isEmpty || fields.name.hasPrefix(".") || fields.name.contains("/") || fields.name.contains(":"))
            }
        }
        if busy { ProgressView() }
        if let error = fields.error { Text(error).foregroundStyle(.red) }
    }

    private func run(_ action: @escaping @MainActor (HostConnection) async throws -> Void) {
        guard let host else { return }
        busy = true
        fields.error = nil
        Task {
            defer { busy = false }
            do {
                let connection = try await hosts.backend.open(host, workspace: hosts.list.device) { _ in }
                defer { connection.close() }
                try await action(connection)
            } catch { fields.error = error.localizedDescription }
        }
    }

    private func clone(_ source: CloneSource, over connection: HostConnection) async throws {
        let fm = FileManager.default
        let destination = parent.appendingPathComponent(fields.name)
        guard !fm.fileExists(atPath: destination.path) else { throw CocoaError(.fileWriteFileExists) }
        let temp = parent.appendingPathComponent(".clone-" + UUID().uuidString)
        try fm.createDirectory(at: temp, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: temp) }
        let bundle = temp.appendingPathComponent("source.bundle")
        let staging = temp.appendingPathComponent("checkout")
        guard case .ok = try await connection.call(.beginClone(source: source)) else {
            throw HostConnectionError.unexpected("clone")
        }
        try Data().write(to: bundle)
        let file = try FileHandle(forWritingTo: bundle)
        while true {
            guard case .cloneChunk(let data) = try await connection.call(.readClone) else {
                throw HostConnectionError.unexpected("clone data")
            }
            if data.isEmpty { break }
            try file.write(contentsOf: data)
        }
        try file.close()
        try await install(bundle, staging, source.branch)
        try fm.moveItem(at: staging, to: destination)
        if fields.remember { hosts.select(fields.hostID) }
        if let host {
            opened(ClonedHostWorkspace(localURL: destination, hostID: host.id, hostName: host.name, useHost: fields.remember))
        }
    }
}
