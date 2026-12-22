import SwiftUI
import PreCore
import PreHostClient

public struct HostCloneFields: View {
    @ObservedObject var hosts: HostsModel
    @Binding var busy: Bool
    let parent: URL
    let install: (URL, URL, String) async throws -> Void
    let opened: (URL) -> Void
    @State private var hostID: UUID?
    @State private var projects = [String]()
    @State private var path = ""
    @State private var name = ""
    @State private var preview: CloneSource?
    @State private var remember = false
    @State private var error: String?

    public init(hosts: HostsModel, busy: Binding<Bool>, parent: URL,
                install: @escaping (URL, URL, String) async throws -> Void,
                opened: @escaping (URL) -> Void) {
        self.hosts = hosts
        _busy = busy
        self.parent = parent
        self.install = install
        self.opened = opened
        _hostID = State(initialValue: hosts.selected?.id ?? hosts.list.hosts.first?.id)
    }

    private var host: ExecutionHostProfile? { hosts.list.hosts.first { $0.id == hostID } }

    public var body: some View {
        Section {
            if hosts.list.hosts.isEmpty {
                Text("Add and verify a host in Settings › Hosts first.")
            } else {
                Picker("Host", selection: $hostID) {
                    ForEach(hosts.list.hosts) { Text($0.name).tag(Optional($0.id)) }
                }
                .onChange(of: hostID) {
                    projects = []
                    path = ""
                    preview = nil
                    error = nil
                }
                Menu("Registered Projects") {
                    Button("Load Projects") { run { connection in
                        guard case .cloneProjects(let paths) = try await connection.call(.cloneProjects) else {
                            throw HostConnectionError.unexpected("project list")
                        }
                        projects = paths
                        if paths.isEmpty { error = "No registered projects. Enter a full path." }
                    } }
                    ForEach(projects, id: \.self) { project in
                        Button(project) { path = project }
                    }
                }
                TextField("Absolute repository path", text: $path)
                    .autocorrectionDisabled()
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    #endif
                    .onChange(of: path) { preview = nil; error = nil }
                Button("Preview Branch") { run { connection in
                    guard case .cloneSource(let source) = try await connection.call(.previewClone(path: path)) else {
                        throw HostConnectionError.unexpected("branch")
                    }
                    preview = source
                    name = URL(fileURLWithPath: source.path).lastPathComponent
                } }.disabled(!path.hasPrefix("/"))
            }
        }
        if let preview {
            Section {
                LabeledContent("Branch", value: preview.branch)
                Text("Only this branch and its history will be copied. Uncommitted changes and remote settings stay on the host.")
                    .foregroundStyle(.secondary)
                TextField("Project name", text: $name)
                Text(parent.appendingPathComponent(name).path).font(.caption)
                Toggle("Use this execution host after cloning", isOn: $remember).toggleStyle(.switch)
                Button("Clone") { run { connection in try await clone(preview, over: connection) } }
                    .disabled(name.isEmpty || name.hasPrefix(".") || name.contains("/") || name.contains(":"))
            }
        }
        if busy { ProgressView() }
        if let error { Text(error).foregroundStyle(.red) }
    }

    private func run(_ action: @escaping @MainActor (HostConnection) async throws -> Void) {
        guard let host else { return }
        busy = true
        error = nil
        Task {
            defer { busy = false }
            do {
                let connection = try await hosts.backend.open(host, workspace: hosts.list.device) { _ in }
                defer { connection.close() }
                try await action(connection)
            } catch { self.error = error.localizedDescription }
        }
    }

    private func clone(_ source: CloneSource, over connection: HostConnection) async throws {
        let fm = FileManager.default
        let destination = parent.appendingPathComponent(name)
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
        if remember { hosts.select(hostID) }
        opened(destination)
    }
}
