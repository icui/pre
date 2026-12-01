import Foundation
import Testing
@testable import EditorCore

struct AgentPermissionsTests {
    @Test func permissionMappingsAcrossProviders() {
        // Claude Code
        #expect(AgentPermissionManager.claudeMode(for: .readOnly) == .plan)
        #expect(AgentPermissionManager.claudeMode(for: .ask) == .manual)
        #expect(AgentPermissionManager.claudeMode(for: .acceptEdits) == .acceptEdits)
        #expect(AgentPermissionManager.claudeMode(for: .auto) == .auto)
        #expect(AgentPermissionManager.claudeDisallowedTools(for: .readOnly) == ["Edit", "Write", "NotebookEdit", "Bash", "ExitPlanMode"])
        #expect(AgentPermissionManager.claudeDisallowedTools(for: .ask).isEmpty)
        #expect(AgentPermissionManager.claudeDisallowedTools(for: .acceptEdits).isEmpty)
        #expect(AgentPermissionManager.claudeDisallowedTools(for: .auto).isEmpty)

        // Codex
        #expect(AgentPermissionManager.codexSandbox(for: .readOnly, configured: .dangerFullAccess) == .readOnly)
        #expect(AgentPermissionManager.codexSandbox(for: .ask, configured: .workspaceWrite) == .workspaceWrite)
        #expect(AgentPermissionManager.codexSandbox(for: .auto, configured: .dangerFullAccess) == .dangerFullAccess)
        #expect(AgentPermissionManager.codexSandbox(for: .auto, configured: .readOnly) == .readOnly)
        #expect(AgentPermissionManager.codexApprovalPolicy(for: .readOnly) == .untrusted)
        #expect(AgentPermissionManager.codexApprovalPolicy(for: .ask) == .untrusted)
        #expect(AgentPermissionManager.codexApprovalPolicy(for: .acceptEdits) == .onRequest)
        #expect(AgentPermissionManager.codexApprovalPolicy(for: .auto) == .never)

        // Antigravity
        #expect(AgentPermissionManager.antigravityMode(for: .readOnly) == "plan")
        #expect(AgentPermissionManager.antigravityMode(for: .ask) == "default")
        #expect(AgentPermissionManager.antigravityMode(for: .acceptEdits) == "accept-edits")
        #expect(AgentPermissionManager.antigravityMode(for: .auto) == "auto")
    }

    @Test func codexAutoDescribesFullAccessInMenuAndChat() {
        let summary = AgentPermissionLevel.auto.summary(on: .codex, codexSandbox: .dangerFullAccess)
        #expect(summary.contains("outside the workspace"))
        #expect(ChatProvider.codex.descriptor.permissionsSummary(permission: .auto, codexSandbox: .dangerFullAccess)
            .contains(summary))
    }

    @Test func permissionSwitchesAnytimeProviderOnlyBeforeFirstMessage() {
        var session = ChatSession(id: "chat:1", title: "New Chat", provider: .claude)
        #expect(session.permission == .ask && session.detail == "Claude")
        session.permission = .acceptEdits
        session.model = "opus"
        session.effort = "high"

        let switchedToCodex = session.select(provider: .codex)
        #expect(switchedToCodex)
        #expect(session.permission == .acceptEdits)
        #expect(session.model == nil && session.effort == nil)
        #expect(session.detail == "Accept Edits · Codex")

        session.permission = .readOnly
        let switchedToAntigravity = session.select(provider: .antigravity)
        #expect(switchedToAntigravity)
        #expect(session.permission == .readOnly)

        session.pinSkill("plan")
        session.pinSkill("PLAN")
        #expect(session.pinnedSkills == ["plan"])
        session.send(ChatDraft(text: "Plan the release", permission: session.permission, skills: session.pinnedSkills))
        #expect(session.messages.last?.permission == .readOnly)
        #expect(session.messages.last?.skills == ["plan"])

        let switchedToClaude = session.select(provider: .claude)
        #expect(!switchedToClaude)
        session.permission = .auto
        #expect(session.provider == .antigravity && session.permission == .auto)
    }
}
