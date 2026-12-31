import AppKit
import EditorCore
import PreHostUI
import SwiftUI

/// Settings › Hosts: where this Mac runs work, each host's identity, Pre Server and connection.
/// Hosts belong to the device, so this always edits `execution-hosts.json`, never a workspace.
struct ExecutionHostsSections: View {
    @ObservedObject var model: HostsModel = ExecutionHostsModel.shared
    let tools: [String]
    // No `@State`: the Command Line Tools lack the SwiftUI macro plugin (see the native-editor skill).
    @StateObject private var sheet = SheetState()

    private final class SheetState: ObservableObject {
        @Published var addingManual = false
    }

    var body: some View {
        HostsSections(model: model, explanation: "Pre connects over SSH when work needs a host, and installs Pre Server there if needed. Each workspace chooses where its tasks, terminals and new chats run with the location button in its title bar.", tools: tools)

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
            AddHostSheet { model.add($0) }
        }
    }
}

/// Asks for a host's address and key or, given `aliases`, offers those from the SSH configuration first.
struct AddHostSheet: View {
    let aliases: [String]
    let add: (ExecutionHostProfile) -> Void
    @Environment(\.dismiss) private var dismiss
    @StateObject private var draft: Draft

    init(aliases: [String] = [], add: @escaping (ExecutionHostProfile) -> Void) {
        self.aliases = aliases
        self.add = add
        _draft = StateObject(wrappedValue: Draft(alias: aliases.first))
    }

    private final class Draft: ObservableObject {
        /// nil enters the address by hand.
        @Published var alias: String?
        init(alias: String?) { self.alias = alias }
        @Published var name = ""
        @Published var user = NSUserName()
        @Published var host = ""
        @Published var port = "22"
        @Published var key = NSHomeDirectory() + "/.ssh/id_ed25519"
    }

    private var address: HostAddress? {
        if let alias = draft.alias { return .alias(alias) }
        let host = draft.host.trimmingCharacters(in: .whitespaces)
        let user = draft.user.trimmingCharacters(in: .whitespaces)
        guard let port = Int(draft.port), (1...65535).contains(port), HostAddress.isSafeName(host), HostAddress.isSafeName(user),
              !draft.key.isEmpty else { return nil }
        return .manual(user: user, host: host, port: port, identityFile: (draft.key as NSString).expandingTildeInPath)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Add a Host").font(.headline)
            Form {
                if !aliases.isEmpty {
                    Picker("SSH alias", selection: $draft.alias) {
                        ForEach(aliases, id: \.self) { Text($0).tag(String?.some($0)) }
                        Divider()
                        Text("Enter Manually").tag(String?.none)
                    }
                }
                TextField("Name", text: $draft.name, prompt: Text(draft.alias ?? (draft.host.isEmpty ? "Build server" : draft.host)))
                if draft.alias == nil {
                    TextField("User", text: $draft.user)
                    TextField("Host", text: $draft.host, prompt: Text("server.example.com"))
                    TextField("Port", text: $draft.port)
                    HStack {
                        TextField("Key", text: $draft.key)
                        Button("Choose…", action: chooseKey)
                    }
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
                    add(ExecutionHostProfile(name: trimmed.isEmpty ? draft.alias ?? draft.host : trimmed, address: address))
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
