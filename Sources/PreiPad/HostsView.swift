#if os(iOS)
import PreCore
import PreHostClient
import PreHostUI
import PreSSH
import PreWorkspaceUI
import SwiftUI
import UIKit

/// The iPad's way to a host: the embedded SSH client with this iPad's own key, host keys only from
/// Pre's own file. No SSH configuration, agent or jump hosts.
@MainActor
final class IPadHostBackend: HostBackend {
    let trusted = KnownHostsFile.trusted

    private func parts(_ profile: ExecutionHostProfile) throws -> (user: String, host: String, port: Int) {
        guard case .device(let user, let host, let port) = profile.address else {
            throw ServerConnectError.incompatible("This host was set up on a Mac; add it again on this iPad.")
        }
        return (user, host, port)
    }

    func reaches(_ profile: ExecutionHostProfile) async throws -> String {
        let (user, host, port) = try parts(profile)
        return "\(user)@\(host)" + (port == 22 ? "" : ":\(port)")
    }

    func knownFingerprints(_ profile: ExecutionHostProfile) async -> [String] {
        guard let (_, host, port) = try? parts(profile) else { return [] }
        return trusted.entries(for: HostAddress.keyName(host, port: port)).map(\.fingerprint)
    }

    func open(_ profile: ExecutionHostProfile, workspace: Identity<Workspace>, stopping: OwnerStatus?,
              progress: @escaping (HostConnection.Stage) -> Void) async throws -> HostConnection {
        let (user, host, port) = try parts(profile)
        let destination = EmbeddedSSHDestination(user: user, host: host, port: port, key: try DeviceSSHKey.load(), trustedKeys: trusted)
        return try await HostConnection.open(over: EmbeddedSSHTransport(destination), artifacts: try ServerArtifacts.bundled(),
                                             workspace: workspace, stopping: stopping, progress: progress)
    }

    func fetchHostKey(_ profile: ExecutionHostProfile) async throws -> HostKeyOffer {
        let (user, host, port) = try parts(profile)
        return try await EmbeddedSSHTransport.fetchHostKey(user: user, host: host, port: port)
    }

    func trust(_ offer: HostKeyOffer) throws {
        try trusted.trust(offer)
    }

    func isTrustedInPre(_ profile: ExecutionHostProfile) async -> Bool {
        !(await knownFingerprints(profile)).isEmpty
    }

    func forgetTrustedKey(_ profile: ExecutionHostProfile) async throws {
        let (_, host, port) = try parts(profile)
        try trusted.forget(HostAddress.keyName(host, port: port))
    }

    var hostKeyHint: String { "on the host: cat /etc/ssh/ssh_host_*_key.pub | ssh-keygen -lf -" }
}

/// Hosts on the iPad: this iPad's key, the shared host sections and adding a host.
struct HostsView: View {
    @ObservedObject var model: HostsModel
    /// Opens Add Host right away.
    let startsAdding: Bool
    let added: (ExecutionHostProfile) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var isAdding = false

    var body: some View {
        NavigationStack {
            Form {
                HostsSections(model: model, explanation: "Choose a project’s host with the host button in its toolbar. Pre connects over SSH with this iPad’s key and installs Pre Server there if needed.")
                    .listRowBackground(PaneColors.cardBackground)
                Section {
                    Button("Add Host…", systemImage: "plus") { isAdding = true }
                        .accessibilityIdentifier("PreAddHostButton")
                } footer: {
                    Text("Enter the host's address, user and port. The iPad reads no SSH configuration, so SSH aliases and jump hosts from a Mac don't apply; it signs in with this iPad's key only.")
                }
                .listRowBackground(PaneColors.cardBackground)
                DeviceKeySection(footer: "Add this line to ~/.ssh/authorized_keys on each host. The private key was made on this iPad and stays in its Keychain; it is never copied or synced.")
                    .listRowBackground(PaneColors.cardBackground)
            }
            .scrollContentBackground(.hidden)
            .background(PaneColors.canvasBackground)
            .navigationTitle("Hosts")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
            .sheet(isPresented: $isAdding) {
                AddHostSheet {
                    model.add($0)
                    added($0)
                }
            }
            .onAppear { if startsAdding { isAdding = true } }
        }
    }
}

/// This iPad's public key with a copy button, made first when there is none.
struct DeviceKeySection: View {
    let footer: String
    @State private var key: SSHClientKey?
    @State private var keyError: String?

    var body: some View {
        Section {
            if let key {
                LabeledContent("Fingerprint") {
                    Text(key.fingerprint).font(.caption.monospaced()).textSelection(.enabled)
                }
                Text(key.authorizedLine)
                    .font(.caption.monospaced())
                    .textSelection(.enabled)
                Button("Copy Public Key", systemImage: "doc.on.doc") {
                    UIPasteboard.general.string = key.authorizedLine
                }
            } else if let keyError {
                Text(keyError).foregroundStyle(.red)
            } else {
                ProgressView()
            }
        } header: {
            Text("This iPad's SSH Key")
        } footer: {
            Text(footer)
        }
        .task {
            do { key = try DeviceSSHKey.loadOrCreate() } catch { keyError = error.localizedDescription }
        }
    }
}

extension SSHClientKey {
    /// The public key as a server's `authorized_keys` or account settings take it.
    var authorizedLine: String { publicKeyLine + " pre-ipad" }
}

extension KnownHostsFile {
    /// Server keys trusted on this iPad, for hosts and Git remotes alike.
    static let trusted = KnownHostsFile(url: ExecutionHostList.trustedKeysURL(in: .applicationSupportDirectory))
}

private struct AddHostSheet: View {
    let add: (ExecutionHostProfile) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var user = ""
    @State private var host = ""
    @State private var port = "22"

    private var address: HostAddress? {
        let host = host.trimmingCharacters(in: .whitespaces)
        let user = user.trimmingCharacters(in: .whitespaces)
        guard let port = Int(port), (1...65535).contains(port), HostAddress.isSafeName(host), HostAddress.isSafeName(user) else { return nil }
        return .device(user: user, host: host, port: port)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Name", text: $name, prompt: Text(host.isEmpty ? "Build server" : host))
                    TextField("Host", text: $host, prompt: Text("server.example.com"))
                        .textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
                    TextField("User", text: $user)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                    TextField("Port", text: $port)
                        .keyboardType(.numberPad)
                } footer: {
                    Text("Pre checks the host's key before connecting. The first time, it shows the key for you to trust.")
                }
                .listRowBackground(PaneColors.cardBackground)
            }
            .scrollContentBackground(.hidden)
            .background(PaneColors.canvasBackground)
            .navigationTitle("Add Host")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Add") {
                        guard let address else { return }
                        let trimmed = name.trimmingCharacters(in: .whitespaces)
                        add(ExecutionHostProfile(name: trimmed.isEmpty ? host : trimmed, address: address))
                        dismiss()
                    }
                    .disabled(address == nil)
                }
            }
        }
    }
}
#endif
