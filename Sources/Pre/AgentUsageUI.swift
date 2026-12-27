import EditorCore
import PreWorkspaceUI
import SwiftUI

/// Active usage reads on top of the shared `AgentUsageStore`: Claude's `get_usage` control request,
/// Codex's `account/rateLimits/read` and Antigravity's `agy -p "/usage" --output-format json`.
extension AgentUsageStore {
    func refreshIfNeeded(for provider: ChatProvider, trigger: AgentUsageRefreshTrigger, using window: WorkspaceWindowModel) {
        let profile = window.agentProfile
        refreshIfNeeded(for: provider, account: window.activeAgentAccount(for: provider), trigger: trigger) { [weak window] in
            guard let window else { return nil }
            let folder = window.mainFolder ?? FileManager.default.homeDirectoryForCurrentUser
            switch provider {
            case .codex:
                return await window.fetchCodexRateLimits()
            case .antigravity:
                return await AntigravityUsageFetcher.fetch(
                    executable: window.agentExecutable(.antigravity),
                    arguments: profile?.arguments(for: .antigravity) ?? [],
                    workingDirectory: folder,
                    environment: window.agentEnvironment(for: .antigravity, profile: profile)
                )
            case .claude:
                return await ClaudeUsageFetcher.fetch(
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
        }
    }
}

/// The usage rings in a chat pane's header.
struct ChatUsageBadge: View {
    @ObservedObject var window: WorkspaceWindowModel
    let session: ChatSession

    var body: some View {
        let account = window.chatAccount(session)
        AgentUsageBadge(provider: session.provider, account: account, modelValue: window.chatModel(session).option.value,
                        refresh: account.isRemote ? nil : { window.refreshAgentUsage(for: session.provider, trigger: $0) },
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
