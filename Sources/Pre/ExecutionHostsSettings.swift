import AppKit
import EditorCore
import SwiftUI

/// Settings › Hosts: where this Mac runs work, each host's identity, Pre Server and connection.
/// Hosts belong to the device, so this always edits `execution-hosts.json`, never a workspace.
struct ExecutionHostsSections: View {
    @ObservedObject var model: ExecutionHostsModel = .shared
    // No `@State`: the Command Line Tools lack the SwiftUI macro plugin (see the native-editor skill).
    @StateObject private var sheet = SheetState()

    private final class SheetState: ObservableObject {
        @Published var addingManual = false
    }

    var body: some View {
        Section {
            Picker("Run on", selection: Binding(get: { model.list.selected }, set: { model.select($0) })) {
                Text("This Mac").tag(UUID?.none)
                ForEach(model.list.hosts) { host in
                    Text(host.name).tag(UUID?.some(host.id))
                }
            }
            .accessibilityIdentifier("PreExecutionHostPicker")
            Text("Choosing a host connects to it over SSH and installs Pre Server there if needed. Tasks, terminals and chats still run on this Mac for now.")
                .font(.caption)
                .foregroundStyle(.secondary)
            if let error = model.saveError {
                Text(error).font(.caption).foregroundStyle(.red)
            }
        } header: {
            Text("Execution Host")
        }

        ForEach(model.list.hosts) { host in
            HostSection(model: model, session: model.session(host), isSelected: model.list.selected == host.id)
        }

        Section {
            HStack {
                let aliases = model.availableAliases()
                Menu("Add SSH Alias") {
                    if aliases.isEmpty {
                        Text("No other hosts in ~/.ssh/config")
                    }
                    ForEach(aliases, id: \.self) { alias in
                        Button(alias) { model.add(ExecutionHostProfile(name: alias, address: .alias(alias))) }
                    }
                }
                .fixedSize()
                .accessibilityIdentifier("PreAddSSHAliasMenu")
                Button("Add Manually…") { sheet.addingManual = true }
                    .accessibilityIdentifier("PreAddManualHostButton")
                Spacer(minLength: 0)
            }
            Text("An alias uses your SSH configuration: its host name, user, port, keys and jump hosts. A manual host reads no SSH configuration and uses only the key you choose. Pre never prompts for a password or passphrase, so use a key in the SSH agent or one without a passphrase.")
                .font(.caption)
                .foregroundStyle(.secondary)
        } header: {
            Text("Add a Host")
        }
        .sheet(isPresented: $sheet.addingManual) {
            ManualHostSheet { model.add($0) }
        }
    }
}

private struct HostSection: View {
    @ObservedObject var model: ExecutionHostsModel
    @ObservedObject var session: HostSession
    let isSelected: Bool

    var body: some View {
        Section {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Circle().fill(statusColor).frame(width: 8, height: 8)
                Text(session.statusText)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier("PreHostStatus_\(session.profile.name)")
                buttons
            }
            if let identity = session.identity {
                LabeledContent("Reaches", value: identity.summary)
            } else {
                LabeledContent("Address", value: addressText)
            }
            if !session.fingerprints.isEmpty {
                LabeledContent("Host key") {
                    VStack(alignment: .trailing, spacing: 2) {
                        ForEach(session.fingerprints, id: \.self) { Text($0).font(.caption.monospaced()) }
                    }
                    .textSelection(.enabled)
                }
            }
            if let info = session.info {
                LabeledContent("Pre Server", value: "\(info.version) on \(session.artifact?.platform.description ?? "?") · pid \(info.pid)")
                LabeledContent("Release", value: info.release)
                LabeledContent("Can run", value: info.capabilities.isEmpty ? "Nothing yet" : info.capabilities.map(\.label).joined(separator: ", "))
            }
            if session.changedKeyTrustedInPre {
                HStack {
                    Text("The old key was trusted in Pre. Forget it only if you know the host was reinstalled.")
                        .font(.caption).foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                    Button("Forget Trusted Key") { Task { await session.forgetTrustedKey() } }
                        .accessibilityIdentifier("PreForgetHostKeyButton")
                }
            }
            if session.stoppedError.map(Self.isUnknownKey) == true || session.offered != nil || session.keyProblem != nil {
                keyTrust
            }
        } header: {
            HStack {
                Text(session.profile.name)
                if isSelected { Text("· Run on").foregroundStyle(.secondary) }
                Spacer()
                Button("Remove", role: .destructive) { model.remove(session.profile.id) }
                    .buttonStyle(.borderless)
                    .controlSize(.small)
            }
        }
    }

    @ViewBuilder private var buttons: some View {
        switch session.state {
        case .connecting, .waiting:
            button("Cancel") { session.cancel() }
            if case .waiting = session.state { button("Retry Now") { session.retry() } }
        case .connected:
            button("Disconnect") { session.disconnect() }
        case .needsRetry, .stopped:
            button("Retry") { session.retry() }
        case .idle, .cancelled:
            button("Connect") { session.connect() }
        }
    }

    private func button(_ title: String, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .accessibilityIdentifier("PreHost_\(session.profile.name)_\(title)")
    }

    @ViewBuilder private var keyTrust: some View {
        if let offered = session.offered {
            VStack(alignment: .leading, spacing: 6) {
                Text("The host offered this key. Trust it only if it matches the host's own key (on the host: ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub).")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                ForEach(offered.fingerprints, id: \.self) { Text($0).font(.callout.monospaced()).textSelection(.enabled) }
                HStack {
                    Button("Trust and Connect") { session.trustOffered() }
                        .accessibilityIdentifier("PreTrustHostKeyButton")
                    Button("Don't Trust") { session.dismissOffered() }
                }
            }
        } else {
            HStack {
                if let problem = session.keyProblem {
                    Text(problem).font(.caption).foregroundStyle(.red).textSelection(.enabled)
                }
                Spacer(minLength: 0)
                Button(session.fetchingKey ? "Getting Key…" : "Show Host Key…") { Task { await session.fetchKey() } }
                    .disabled(session.fetchingKey)
                    .accessibilityIdentifier("PreShowHostKeyButton")
            }
        }
    }

    private static func isUnknownKey(_ error: ServerConnectError) -> Bool {
        if case .unknownHostKey = error { return true }
        return false
    }

    private var addressText: String {
        switch session.profile.address {
        case .alias(let alias): "SSH alias \(alias)"
        case .manual(let user, let host, let port, let key):
            "\(user)@\(host)\(port == 22 ? "" : ":\(port)") · key \((key as NSString).abbreviatingWithTildeInPath)"
        }
    }

    private var statusColor: Color {
        switch session.state {
        case .connected: .green
        case .connecting, .waiting: .orange
        case .needsRetry: .yellow
        case .stopped: .red
        case .idle, .cancelled: .secondary
        }
    }
}

private extension RunKind {
    var label: String {
        switch self {
        case .task: "tasks"
        case .terminal: "terminals"
        case .agent: "agents"
        }
    }
}

private struct ManualHostSheet: View {
    let add: (ExecutionHostProfile) -> Void
    @Environment(\.dismiss) private var dismiss
    @StateObject private var draft = Draft()

    private final class Draft: ObservableObject {
        @Published var name = ""
        @Published var user = NSUserName()
        @Published var host = ""
        @Published var port = "22"
        @Published var key = NSHomeDirectory() + "/.ssh/id_ed25519"
    }

    private var address: SSHDestination.Address? {
        let host = draft.host.trimmingCharacters(in: .whitespaces)
        let user = draft.user.trimmingCharacters(in: .whitespaces)
        guard let port = Int(draft.port), (1...65535).contains(port), SSHDestination.isSafeName(host), SSHDestination.isSafeName(user),
              !draft.key.isEmpty else { return nil }
        return .manual(user: user, host: host, port: port, identityFile: (draft.key as NSString).expandingTildeInPath)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Add a Host").font(.headline)
            Form {
                TextField("Name", text: $draft.name, prompt: Text(draft.host.isEmpty ? "Build server" : draft.host))
                TextField("User", text: $draft.user)
                TextField("Host", text: $draft.host, prompt: Text("server.example.com"))
                TextField("Port", text: $draft.port)
                HStack {
                    TextField("Key", text: $draft.key)
                    Button("Choose…", action: chooseKey)
                }
            }
            Text("Pre checks the host's key before connecting. If it isn't in your known hosts yet, Pre shows it for you to trust.")
                .font(.caption)
                .foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Add") {
                    guard let address else { return }
                    let trimmed = draft.name.trimmingCharacters(in: .whitespaces)
                    add(ExecutionHostProfile(name: trimmed.isEmpty ? draft.host : trimmed, address: address))
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(address == nil)
            }
        }
        .padding(20)
        .frame(width: 460)
    }

    private func chooseKey() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.showsHiddenFiles = true
        panel.directoryURL = URL(fileURLWithPath: NSHomeDirectory()).appending(path: ".ssh")
        panel.message = "Choose the private key for this host."
        if panel.runModal() == .OK, let url = panel.url { draft.key = url.path }
    }
}
