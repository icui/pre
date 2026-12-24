import AppKit
import EditorCore
import PreHostUI

/// This Mac's execution hosts (Settings › Hosts), shared with the iPad through `HostsModel`.
/// Connections run on their own SSH processes; losing one never touches editing.
@MainActor
enum ExecutionHostsModel {
    static let shared: HostsModel = {
        let model = HostsModel(listURL: ExecutionHostList.url(in: AppSupport.folder()), backend: MacHostBackend(), localTarget: "This Mac")
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { ExecutionHostsModel.shared.noteWake() }
        }
        return model
    }()
}

extension HostsModel {
    /// Aliases from `~/.ssh/config` not added yet.
    func availableAliases() -> [String] {
        let added = Set(list.hosts.compactMap { host -> String? in
            if case .alias(let alias) = host.address { return alias }
            return nil
        })
        return SSHConfigAliases.list().filter { !added.contains($0) }
    }
}

/// The Mac's way to a host: `/usr/bin/ssh` with the person's SSH configuration for aliases,
/// `ssh -G` for who an address reaches, and `ssh-keygen` over their known-hosts files and Pre's.
@MainActor
final class MacHostBackend: HostBackend {
    let trustedKeys = ExecutionHostList.trustedKeysURL(in: AppSupport.folder())

    private func destination(_ profile: ExecutionHostProfile) -> SSHDestination {
        SSHDestination(address: profile.address, knownHosts: .system(trusted: trustedKeys.path))
    }

    func reaches(_ profile: ExecutionHostProfile) async throws -> String {
        try await SSHHostIdentity.resolve(profile.address).summary
    }

    func knownFingerprints(_ profile: ExecutionHostProfile) async -> [String] {
        guard let identity = try? await SSHHostIdentity.resolve(profile.address) else { return [] }
        return await HostKeys.fingerprints(for: identity, trusted: trustedKeys)
    }

    func open(_ profile: ExecutionHostProfile, workspace: Identity<Workspace>, stopping: OwnerStatus?,
              progress: @escaping (HostConnection.Stage) -> Void) async throws -> HostConnection {
        try await HostConnection.open(destination(profile), artifacts: try ServerArtifacts.bundled(), workspace: workspace, stopping: stopping, progress: progress)
    }

    func fetchHostKey(_ profile: ExecutionHostProfile) async throws -> HostKeyOffer {
        try await HostKeys.fetch(destination(profile))
    }

    func trust(_ offer: HostKeyOffer) throws {
        try HostKeys.trust(offer, in: trustedKeys)
    }

    func isTrustedInPre(_ profile: ExecutionHostProfile) async -> Bool {
        guard let identity = try? await SSHHostIdentity.resolve(profile.address) else { return false }
        return await HostKeys.isTrusted(identity, in: trustedKeys)
    }

    func forgetTrustedKey(_ profile: ExecutionHostProfile) async throws {
        try await HostKeys.forget(SSHHostIdentity.resolve(profile.address), in: trustedKeys)
    }

    var hostKeyHint: String { "on the host: cat /etc/ssh/ssh_host_*_key.pub | ssh-keygen -lf -" }
}
