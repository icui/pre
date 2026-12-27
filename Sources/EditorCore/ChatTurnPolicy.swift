import Foundation

public extension ChatSession {
    /// Steering inherits the live turn's privileges. A different account, skill set or
    /// effective sandbox requires a new turn, even when the permission label didn't change.
    func canSteer(control: ChatTurnControl?, account: AgentAccountBinding?, skills: [String],
                  configuredSandbox: CodexSandboxMode) -> Bool {
        guard isRunning, queue.isEmpty, pendingSteer == nil,
              provider.agentProvider?.supportsSteering == true,
              let control, control.permission == permission, control.skills == skills,
              let account, control.account.isSameAccount(as: account) else { return false }
        return provider != .codex || codexSandbox == AgentPermissionManager.codexSandbox(for: permission, configured: configuredSandbox)
    }

    /// A connection closed (or the workspace was reopened) without a steering acknowledgement.
    /// Never send it again automatically.
    mutating func recoverSteer() -> ChatDraft? {
        guard let draft = pendingSteer else { return nil }
        pendingSteer = nil
        messages.append(ChatMessage(role: .notice, text: "The host didn’t confirm your follow-up. Check whether the agent got it before sending it again. It’s back in the message field."))
        streamingMessageID = nil
        return draft
    }

    /// Apply an event and checkpoint its cursor together. Nil means a session grant
    /// already answered this request, so there is no prompt to present.
    mutating func receive(_ event: AgentEvent, control: ChatTurnControl, isShown: Bool, cursor: Int?) -> AgentEvent? {
        if let cursor {
            hostRun?.cursor = cursor
            if case .fileEdited(let edits) = event { for edit in edits { hostEdits[edit.path] = Date() } }
        }
        var delivered = event
        if case .approvalRequested(var request) = event {
            request.account = control.account
            request.sessionID = agentSessionID
            if accountBinding == control.account, sessionGrants.contains(request.sessionGrantKey),
               control.answer(request, .approveOnce, expectedAccount: control.account) {
                messages.append(ChatMessage(role: .approval, text: "Allowed for session \(request.toolName): \(request.summary)"))
                streamingMessageID = nil
                return nil
            }
            delivered = .approvalRequested(request)
        }
        apply(delivered, isShown: isShown)
        return delivered
    }

    /// Validate against the running account. A profile selected mid-turn applies next turn.
    mutating func answerApproval(_ request: AgentApprovalRequest, decision: AgentApprovalDecision,
                                 control: ChatTurnControl) -> Bool {
        let sent = decision == .approveForSession && !request.allowsSessionGrant ? .approveOnce : decision
        guard isApprovalValid(request, for: control.account),
              control.answer(request, sent, expectedAccount: control.account) else { return false }
        if decision == .approveForSession, !request.allowsSessionGrant || request.kind == .command {
            sessionGrants.insert(request.sessionGrantKey)
        }
        apply(.approvalResolved(id: request.id))
        let verb = switch decision {
        case .approveOnce: "Allowed"
        case .approveForSession: "Allowed for session"
        case .deny, .cancel: "Denied"
        }
        messages.append(ChatMessage(role: .approval, text: "\(verb) \(request.toolName): \(request.summary)"))
        streamingMessageID = nil
        return true
    }
}

public extension ChatSessions {
    var waitingWrites: [ChatSession] {
        sessions.filter { $0.writeWait != nil && !$0.isRunning }.sorted { $0.writeWait!.since < $1.writeWait!.since }
    }

    func writeHolder(excluding id: String, in place: ChatPlace) -> ChatSession? {
        sessions.first { other in
            other.id != id && other.isRunning && other.place?.sharesFiles(with: place) == true
                && other.messages.last(where: { $0.role == .user })?.permission?.writesWithoutAsking == true
        }
    }
}
