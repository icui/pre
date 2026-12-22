import AppKit
import EditorCore
import PreHostUI
import SwiftUI

struct CloneRepository: View {
    @State private var fromHost = false
    @State private var parent = URL.homeDirectory
    @State private var url = ""
    @State private var branch = ""
    @State private var name = ""
    @State private var busy = false
    @State private var error: String?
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
                Picker("Source", selection: $fromHost) {
                    Text("URL").tag(false)
                    Text("Execution Host").tag(true)
                }.pickerStyle(.segmented)
                LabeledContent("Save in") {
                    Text(parent.path).lineLimit(1).truncationMode(.middle)
                    Button("Choose…") {
                        let panel = NSOpenPanel()
                        panel.canChooseFiles = false
                        panel.canChooseDirectories = true
                        if panel.runModal() == .OK, let folder = panel.url { parent = folder }
                    }
                }
                if fromHost {
                    HostCloneFields(hosts: ExecutionHostsModel.shared, busy: $busy, parent: parent) { bundle, folder, branch in
                        _ = try await git(["clone", "--branch", branch, "--", bundle.path, folder.path])
                        _ = try await git(["-C", folder.path, "remote", "remove", "origin"])
                    } opened: { finish($0) }
                } else {
                    TextField("HTTPS repository URL", text: $url)
                        .onChange(of: url) { branch = ""; error = nil }
                    Button("Preview Branch") { preview() }.disabled(url.isEmpty)
                    if !branch.isEmpty {
                        LabeledContent("Branch", value: branch)
                        TextField("Project name", text: $name)
                        Text(parent.appendingPathComponent(name).path).font(.caption)
                        Button("Clone") { clone() }
                            .disabled(name.isEmpty || name.hasPrefix(".") || name.contains("/") || name.contains(":"))
                    }
                    if let error { Text(error).foregroundStyle(.red) }
                    if busy { ProgressView() }
                }
            }.formStyle(.grouped)
            HStack {
                Spacer()
                Button("Cancel") { finish(nil) }.keyboardShortcut(.cancelAction)
            }.padding()
        }.disabled(busy).frame(width: 520, height: 530)
    }

    private func git(_ arguments: [String]) async throws -> String {
        let request = ProcessRequest(executable: "git", arguments: arguments, workingDirectory: parent,
                                     environmentAdditions: ["GIT_TERMINAL_PROMPT": "0", "GIT_ALLOW_PROTOCOL": "https:file"])
        let output = await ProcessRunner.shared.run(request, timeout: 300)
        guard output.outcome.isSuccess else {
            throw NSError(domain: "Git", code: 1, userInfo: [NSLocalizedDescriptionKey: output.stderrText.isEmpty ? "Git failed." : output.stderrText])
        }
        return output.stdoutText
    }

    private func preview() {
        guard let source = URL(string: url), source.scheme == "https", source.host != nil,
              source.user == nil, source.password == nil, source.query == nil, source.fragment == nil else {
            error = "Enter an HTTPS repository URL without credentials."
            return
        }
        run {
            let refs = try await git(["ls-remote", "--symref", "--", url, "HEAD"])
            guard refs.hasPrefix("ref: refs/heads/"), let end = refs.firstIndex(of: "\t") else {
                throw CocoaError(.fileReadCorruptFile)
            }
            branch = String(refs[..<end].dropFirst("ref: refs/heads/".count))
            name = source.deletingPathExtension().lastPathComponent
        }
    }

    private func clone() {
        run {
            let destination = parent.appendingPathComponent(name)
            guard !FileManager.default.fileExists(atPath: destination.path) else { throw CocoaError(.fileWriteFileExists) }
            let temp = parent.appendingPathComponent(".clone-" + UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: temp) }
            _ = try await git(["clone", "--branch", branch, "--", url, temp.path])
            try FileManager.default.moveItem(at: temp, to: destination)
            finish(destination)
        }
    }

    private func run(_ action: @escaping @MainActor () async throws -> Void) {
        busy = true
        error = nil
        Task {
            defer { busy = false }
            do { try await action() } catch { self.error = error.localizedDescription }
        }
    }
}
