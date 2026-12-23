import AppKit
import EditorCore
import PreHostUI
import SwiftUI

struct CloneRepository: View {
    private final class Fields: ObservableObject {
        @Published var fromHost = false
        @Published var parent = URL.homeDirectory
        @Published var url = ""
        @Published var branch = ""
        @Published var name = ""
        @Published var busy = false
        @Published var error: String?
    }

    @StateObject private var fields = Fields()
    let finish: (URL?) -> Void

    static func present(on window: NSWindow, opened: @escaping (URL) -> Void) {
        let sheet = NSWindow()
        sheet.title = "Clone Repository"
        sheet.contentViewController = NSHostingController(rootView: CloneRepository { [weak sheet] url in
            if let sheet { window.endSheet(sheet) }
            if let url { opened(url) }
        })
        window.beginSheet(sheet)
    }

    var body: some View {
        VStack {
            Form {
                Picker("Source", selection: $fields.fromHost) {
                    Text("URL").tag(false)
                    Text("Execution Host").tag(true)
                }.pickerStyle(.segmented)
                LabeledContent("Save in") {
                    Text(fields.parent.path).lineLimit(1).truncationMode(.middle)
                    Button("Choose…") {
                        let panel = NSOpenPanel()
                        panel.canChooseFiles = false
                        panel.canChooseDirectories = true
                        if panel.runModal() == .OK, let folder = panel.url { fields.parent = folder }
                    }
                }
                if fields.fromHost {
                    HostCloneFields(hosts: ExecutionHostsModel.shared, busy: $fields.busy, parent: fields.parent) { bundle, folder, branch in
                        _ = try await git(["clone", "--branch", branch, "--", bundle.path, folder.path])
                        _ = try await git(["-C", folder.path, "remote", "remove", "origin"])
                    } opened: { cloned in
                        RunDestinations.shared.setRemoteFolder(
                            RemoteWorkspaceFolder(hostID: cloned.hostID, path: cloned.remotePath),
                            for: cloned.localURL)
                        if cloned.useHost {
                            RunDestinations.shared.set(
                                RunDestinationPreference(host: .remote(id: cloned.hostID, name: cloned.hostName),
                                                         isolation: .worktree),
                                for: cloned.localURL)
                        }
                        finish(cloned.localURL)
                    }
                } else {
                    TextField("HTTPS repository URL", text: $fields.url)
                        .onChange(of: fields.url) { fields.branch = ""; fields.error = nil }
                    Button("Preview Branch") { preview() }.disabled(fields.url.isEmpty)
                    if !fields.branch.isEmpty {
                        LabeledContent("Branch", value: fields.branch)
                        TextField("Project name", text: $fields.name)
                        Text(fields.parent.appendingPathComponent(fields.name).path).font(.caption)
                        Button("Clone") { clone() }
                            .disabled(fields.name.isEmpty || fields.name.hasPrefix(".") || fields.name.contains("/") || fields.name.contains(":"))
                    }
                    if let error = fields.error { Text(error).foregroundStyle(.red) }
                    if fields.busy { ProgressView() }
                }
            }.formStyle(.grouped)
            HStack {
                Spacer()
                Button("Cancel") { finish(nil) }.keyboardShortcut(.cancelAction)
            }.padding()
        }.disabled(fields.busy).frame(width: 520, height: 530)
    }

    private func git(_ arguments: [String]) async throws -> String {
        let request = ProcessRequest(executable: "git", arguments: arguments, workingDirectory: fields.parent,
                                     environmentAdditions: ["GIT_TERMINAL_PROMPT": "0", "GIT_ALLOW_PROTOCOL": "https:file"])
        let output = await ProcessRunner.shared.run(request, timeout: 300)
        guard output.outcome.isSuccess else {
            throw NSError(domain: "Git", code: 1, userInfo: [NSLocalizedDescriptionKey: output.stderrText.isEmpty ? "Git failed." : output.stderrText])
        }
        return output.stdoutText
    }

    private func preview() {
        guard let source = URL(string: fields.url), source.scheme == "https", source.host != nil,
              source.user == nil, source.password == nil, source.query == nil, source.fragment == nil else {
            fields.error = "Enter an HTTPS repository URL without credentials."
            return
        }
        run {
            let refs = try await git(["ls-remote", "--symref", "--", fields.url, "HEAD"])
            guard refs.hasPrefix("ref: refs/heads/"), let end = refs.firstIndex(of: "\t") else {
                throw CocoaError(.fileReadCorruptFile)
            }
            fields.branch = String(refs[..<end].dropFirst("ref: refs/heads/".count))
            fields.name = source.deletingPathExtension().lastPathComponent
        }
    }

    private func clone() {
        run {
            let destination = fields.parent.appendingPathComponent(fields.name)
            guard !FileManager.default.fileExists(atPath: destination.path) else { throw CocoaError(.fileWriteFileExists) }
            let temp = fields.parent.appendingPathComponent(".clone-" + UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: temp) }
            _ = try await git(["clone", "--branch", fields.branch, "--", fields.url, temp.path])
            try FileManager.default.moveItem(at: temp, to: destination)
            RunDestinations.shared.setRemoteFolder(nil, for: destination)
            RunDestinations.shared.set(RunDestinationPreference(), for: destination)
            finish(destination)
        }
    }

    private func run(_ action: @escaping @MainActor () async throws -> Void) {
        fields.busy = true
        fields.error = nil
        Task {
            defer { fields.busy = false }
            do { try await action() } catch { fields.error = error.localizedDescription }
        }
    }
}
