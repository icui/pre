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

    @Test func defaultProviderAndPermissionResolution() {
        #expect(AgentPermissionManager.defaultProvider(preferred: "", onDeviceAvailable: true) == .onDevice)
        #expect(AgentPermissionManager.defaultProvider(preferred: "onDevice", onDeviceAvailable: false) == .fixture)
        #expect(AgentPermissionManager.defaultProvider(preferred: "claude", onDeviceAvailable: true) == .claude)

        #expect(AgentPermissionManager.defaultPlanProvider(preferred: "") == .claude)
        #expect(AgentPermissionManager.defaultPlanProvider(preferred: "onDevice") == .claude)
        #expect(AgentPermissionManager.defaultPlanProvider(preferred: "codex") == .codex)
        #expect(AgentPermissionManager.defaultPlanProvider(preferred: "fixture") == .fixture)

        #expect(AgentPermissionManager.defaultPermission(from: "", for: .claude) == .ask)
        #expect(AgentPermissionManager.defaultPermission(from: "acceptEdits", for: .claude) == .acceptEdits)
        #expect(AgentPermissionManager.defaultPermission(from: "auto", for: .onDevice) == .readOnly)
        #expect(AgentPermissionManager.defaultPermission(from: "unknown", for: .codex) == .ask)
    }

    @Test func permissionSwitchesAnytimeProviderOnlyBeforeFirstMessage() {
        var session = ChatSession(id: "chat:1", title: "New Chat", provider: .onDevice)
        #expect(session.permission == .readOnly && session.detail == "On-device")
        // Write permissions are refused on non-editable providers (never silently switches provider).
        let refusedAsk = session.select(permission: .ask)
        #expect(!refusedAsk)
        #expect(session.provider == .onDevice && session.permission == .readOnly)

        // Switching to an editable provider adopts the default permission.
        let switchedToClaude = session.select(provider: .claude, defaultPermission: .ask)
        #expect(switchedToClaude)
        #expect(session.provider == .claude && session.permission == .ask && session.detail == "Claude")
        let switchedToAcceptEdits = session.select(permission: .acceptEdits)
        #expect(switchedToAcceptEdits)
        #expect(session.detail == "Accept Edits · Claude")

        // Moving back to on-device clamps permission to read-only and clears model.
        session.model = "opus"
        let switchedToOnDevice = session.select(provider: .onDevice, defaultPermission: .ask)
        #expect(switchedToOnDevice)
        #expect(session.provider == .onDevice && session.permission == .readOnly && session.model == nil)

        // Read-only picked on purpose survives a switch to an editable provider.
        var chosen = ChatSession(id: "chat-9", title: "Plan", provider: .onDevice)
        chosen.select(permission: .readOnly)
        chosen.select(provider: .claude, defaultPermission: .ask)
        #expect(chosen.permission == .readOnly)

        // Pinning skills works independently of permissions.
        session.pinSkill("plan")
        session.pinSkill("PLAN") // deduplicated case-insensitively
        #expect(session.pinnedSkills == ["plan"])
        session.send(ChatDraft(text: "Plan the release", permission: session.permission, skills: session.pinnedSkills))
        #expect(session.messages.last?.permission == .readOnly)
        #expect(session.messages.last?.skills == ["plan"])

        // After the first message the provider is fixed.
        let refusedProviderAfterSend = session.select(provider: .claude, defaultPermission: .ask)
        let refusedAutoAfterSend = session.select(permission: .auto)
        #expect(!refusedProviderAfterSend)
        #expect(!refusedAutoAfterSend)
        #expect(session.provider == .onDevice && session.permission == .readOnly)
        #expect(AgentPermissionLevel.ask.unavailableReason(on: .onDevice) != nil)
        #expect(AgentPermissionLevel.readOnly.unavailableReason(on: .onDevice) == nil)
        #expect(AgentPermissionLevel.auto.unavailableReason(on: .fixture) == nil)
    }

    @Test func pinnedSkillsJoinOnDeviceInstructions() {
        let withPlan = ChatTurnRequest(history: [], message: ChatDraft(text: "Plan it", permission: .readOnly, skills: ["plan"]))
        let instructions = ChatPromptBuilder.instructions(for: withPlan)
        #expect(instructions.hasPrefix(ChatPromptBuilder.instructions))
        #expect(instructions.contains("Goal: <one sentence>"))
        let plain = ChatTurnRequest(history: [], message: ChatDraft(text: "x"))
        #expect(ChatPromptBuilder.instructions(for: plain) == ChatPromptBuilder.instructions)
    }
}
