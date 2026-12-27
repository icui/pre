import Foundation
import Testing
@testable import EditorCore

struct ChatTurnPolicyTests {
    @Test func steeringRequiresTheLiveSandboxAndAccount() {
        var chat = ChatSession(id: "chat:1", title: "Host", provider: .codex, permission: .auto)
        let account = AgentAccountBinding.host(UUID())
        let control = ChatTurnControl(permission: .auto, account: account)
        chat.send(ChatDraft(text: "Start", permission: .auto))
        chat.codexSandbox = .workspaceWrite
        #expect(chat.canSteer(control: control, account: account, skills: [], configuredSandbox: .workspaceWrite))
        #expect(!chat.canSteer(control: control, account: account, skills: [], configuredSandbox: .readOnly))
        #expect(!chat.canSteer(control: control, account: .host(UUID()), skills: [], configuredSandbox: .workspaceWrite))
        chat.pendingSteer = ChatDraft(text: "More")
        #expect(!chat.canSteer(control: control, account: account, skills: [], configuredSandbox: .workspaceWrite))
    }

    @Test func unconfirmedFollowUpSurvivesReopeningWithoutResending() throws {
        var chat = ChatSession(id: "chat:2", title: "Host", provider: .codex)
        chat.send(ChatDraft(text: "Start"))
        let draft = ChatDraft(text: "More", attachments: [.file("hi", path: "note")])
        let before = chat
        chat.pendingSteer = draft
        #expect(!ChatArchive.sameStoredContent(before, chat))
        var restored = try #require(ChatArchive.decode(ChatArchive.encode(chat)))
        #expect(restored.recoverSteer() == draft)
        #expect(restored.recoverSteer() == nil)
        #expect(restored.queue.isEmpty)
        #expect(restored.messages.last?.role == .notice)
    }

    @Test func sessionApprovalBelongsToTheRunningAccount() throws {
        var chat = ChatSession(id: "chat:3", title: "Host", provider: .claude)
        let control = ChatTurnControl(account: .host(UUID()))
        chat.accountBinding = control.account
        chat.agentSessionID = "run"
        control.onAnswer { _, decision in decision == .approveOnce }
        let request = AgentApprovalRequest(id: "a", kind: .command, toolName: "Bash", summary: "ls")
        _ = chat.receive(.approvalRequested(request), control: control, isShown: true, cursor: nil)
        let pending = try #require(chat.run.pendingApprovals.first)
        let stale = chat.answerApproval(pending, decision: .approveForSession, control: ChatTurnControl())
        #expect(!stale)
        let approved = chat.answerApproval(pending, decision: .approveForSession, control: control)
        #expect(approved)
        let next = AgentApprovalRequest(id: "b", kind: .command, toolName: "Bash", summary: "pwd")
        let event = chat.receive(.approvalRequested(next), control: control, isShown: true, cursor: nil)
        #expect(event == nil)
        #expect(chat.run.pendingApprovals.isEmpty)
    }
}
