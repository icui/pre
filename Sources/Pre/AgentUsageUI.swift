import EditorCore
import PreHostUI
import PreWorkspaceUI
import SwiftUI

/// Active usage reads on top of the shared `AgentUsageStore`: Claude's `get_usage` control request,
/// Codex's `account/rateLimits/read` and Antigravity's `agy -p "/usage" --output-format json`,
/// locally on this Mac or over a `HostConnection` for remote chats.
extension AgentUsageStore {
    func refreshIfNeeded(for provider: ChatProvider, account: AgentAccountBinding? = nil,
                         trigger: AgentUsageRefreshTrigger, using window: WorkspaceWindowModel) {
        let resolvedAccount = account ?? window.activeAgentAccount(for: provider)
        if case .host(let hostID) = resolvedAccount.target {
            guard let agent = provider.agentProvider,
                  let host = ExecutionHostsModel.shared.list.hosts.first(where: { $0.id == hostID }),
                  let executable = try? window.hostExecutable(provider) else { return }
            let workspace = window.hostWorkspaceID(on: hostID)
            refreshIfNeeded(for: provider, account: resolvedAccount, trigger: trigger) {
                guard let connection = try? await ExecutionHostsModel.shared.backend.open(host, workspace: workspace, progress: { _ in }) else {
                    return nil
                }
                defer { connection.close() }
                return try? await connection.agentUsage(for: agent, executable: executable, account: resolvedAccount) {
                    HostAgentProfileStore.shared.note($0, on: hostID)
                }
            }
            return
        }

        refreshIfNeeded(for: provider, account: resolvedAccount, trigger: trigger) { [weak window] in
            guard let window, window.activeAgentAccount(for: provider) == resolvedAccount else { return nil }
            let profile = window.agentProfile
            let folder = window.mainFolder ?? FileManager.default.homeDirectoryForCurrentUser
            let snapshot: AgentRateLimitSnapshot?
            switch provider {
            case .codex:
                snapshot = await window.fetchCodexRateLimits()
            case .antigravity:
                snapshot = await AntigravityUsageFetcher.fetch(
                    executable: window.agentExecutable(.antigravity),
                    arguments: profile?.arguments(for: .antigravity) ?? [],
                    workingDirectory: folder,
                    environment: window.agentEnvironment(for: .antigravity, profile: profile)
                )
            case .claude:
                snapshot = await ClaudeUsageFetcher.fetch(
                    executable: window.agentExecutable(.claude),
                    workingDirectory: folder,
                    environment: window.agentEnvironment(for: .claude, profile: profile),
                    onModels: { models in
                        Task { @MainActor in AgentModelStore.shared.update(models, for: .claude) }
                    }
                )
            case .fixture:
                return nil
            }
            return (resolvedAccount, snapshot)
        }
    }
}

/// The usage rings in a chat pane's header.
struct ChatUsageBadge: View {
    @ObservedObject var window: WorkspaceWindowModel
    @ObservedObject private var hostProfiles = HostAgentProfileStore.shared
    let session: ChatSession

    var body: some View {
        let _ = hostProfiles.profilesByHost
        let account = window.chatAccount(session)
        AgentUsageBadge(provider: session.provider, account: account, modelValue: window.chatModel(session).option.value,
                        refresh: { window.refreshAgentUsage(for: session.provider, account: account, trigger: $0) },
                        showAllProviders: { window.showSettings(focusKey: SettingKey.agentDefaultProvider.rawValue) })
    }
}

/// One provider's usage in Settings › Agents, for this window's account.
struct AgentProviderUsageView: View {
    @ObservedObject var window: WorkspaceWindowModel
    let provider: ChatProvider
    var showProviderTitle = false

    var body: some View {
        AgentAccountUsageView(provider: provider, account: window.activeAgentAccount(for: provider), showProviderTitle: showProviderTitle,
                              refresh: { window.refreshAgentUsage(for: provider, trigger: .manual) })
    }
}
