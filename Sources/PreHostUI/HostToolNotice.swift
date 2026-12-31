import EditorCore
import PreHostClient
import PreWorkspaceUI
import SwiftUI

/// In an empty chat: its agent's CLI isn't on the host it would run on.
public struct HostToolNotice: View {
    let session: ChatSession
    let target: HostChatTarget
    let recheck: () async -> Void
    let showHosts: () -> Void
    private final class LocalState: ObservableObject {
        @Published var isChecking = false
    }
    @StateObject private var local = LocalState()
    @ObservedObject private var store = HostToolStore.shared

    public init(session: ChatSession, target: HostChatTarget, recheck: @escaping () async -> Void, showHosts: @escaping () -> Void) {
        self.session = session
        self.target = target
        self.recheck = recheck
        self.showHosts = showHosts
    }

    public var body: some View {
        if let command = target.executable, store.isMissing(command, on: target.host.id, profile: target.profile) {
            Text(session.provider.descriptor.missingExecutableMessage(command, on: target.host.name))
                .foregroundStyle(.paneSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("PreHostToolNotice")
            HStack(spacing: 12) {
                Button("Check Again") {
                    local.isChecking = true
                    Task {
                        await recheck()
                        local.isChecking = false
                    }
                }
                .disabled(local.isChecking)
                Button("Host Settings…", action: showHosts)
                if local.isChecking { ProgressView().controlSize(.small) }
            }
        }
    }
}

public extension RemoteChatCoordinator {
    /// Looks for the chat's CLI on its host again, after the person installed it.
    func recheckHostTool(for session: ChatSession) async {
        guard let target = hostChatTarget(session), let command = target.executable, let hosts = chatHosts else { return }
        let project = chatRoot.flatMap { HostProjectIDs.known(for: $0, on: target.host.id) } ?? hosts.list.device
        guard let connection = try? await hosts.backend.open(target.host, workspace: project, progress: { _ in }) else { return }
        defer { connection.close() }
        _ = try? await HostToolStore.shared.check([command], on: target.host.id, profile: target.profile, over: connection, rereadingShell: true)
    }
}
