#if os(iOS)
import EditorCore
import PreHostClient
import PreHostUI
import PreWorkspaceUI
import SwiftUI

/// Reviews of a run's changes by another model, on the host and branch the run worked on.
extension IPadModel {
    private func reviewAttachment(_ review: RunReview, in session: ChatSession) -> ChatAttachment {
        .runChanges(review, replies: session.finalReplies(for: review))
    }

    /// Opens a Plan chat with the chosen model and the run's changes attached, ready to send.
    func reviewRunChanges(_ review: RunReview, in id: String, provider: ChatProvider, model: String) {
        guard let session = chats.session(id) else { return }
        let chat = addChat(provider: provider, permission: .plan)
        chats.update(chat.id) {
            $0.place = session.place
            // About this branch, so a send that fails must not move it to another one.
            $0.place?.isFixed = true
            $0.model = model
        }
        chatText[chat.id] = RunReview.reviewPrompt
        pin(reviewAttachment(review, in: session), to: chat.id)
        openFromView(chat.entry)
    }

    /// Runs a read-only Plan review on the host, shown on the run's card, and sends its findings to the chat.
    func startAutoReview(_ review: RunReview, in id: String, provider: ChatProvider, model: AgentModelOption, autoApproveCommands: Bool) {
        guard let session = chats.session(id), !session.isFinished, let host = chatHost(session), let agent = provider.agentProvider,
              let root = workspace?.root, let hostBranches else { return }
        let reviewID = review.id
        stopAutoReview(reviewID, in: id)
        chats.update(id) {
            $0.setAgentReview(RunAgentReview(provider: provider, modelName: "\(provider.shortName) · \(model.displayName)"), in: reviewID)
        }
        let draft = ChatDraft(text: RunReview.reviewPrompt, attachments: [reviewAttachment(review, in: session)], permission: .plan)
        let wanted = { [weak self] in self?.reviewStarts[reviewID] != nil && !Task.isCancelled }
        reviewStarts[reviewID] = Task {
            var connection: HostConnection?
            defer { connection?.close() }
            do {
                let ready = try await hostBranches.prepare(session.place?.branch, on: host, for: .chat(session.title), hostBranchContext(), isWanted: wanted)
                connection = ready.connection
                let account = try await trustedAccount(for: agent, on: host, over: ready.connection)
                guard wanted() else { return }
                let request = ChatTurnRequest(history: [], message: draft.forHost(folder: ready.root, workspace: root, sentSkills: []),
                                              model: AgentModelChoice.resolve(chat: model.value, setting: nil))
                let turn = HostChatTurn(provider: agent, executable: Self.hostExecutable(agent, settings), request: request, images: [],
                                        skills: [], codexSandbox: settings.codexSandbox,
                                        claudeInteractiveApprovals: settings.bool(for: .agentClaudeInteractiveApprovals), planSession: nil)
                let record = try await RemoteChat.start(turn, in: ready.worktree, path: ready.path, account: account, host: host, over: ready.connection)
                guard wanted() else { return await ready.connection.abandon(record.run.id) }
                reviewStarts[reviewID] = nil
                chats.update(id) { $0.updateAgentReview(in: reviewID) { $0.hostRecord = record } }
                checkpointChats()
                followReview(reviewID, in: id, initial: ready.connection, autoApproveCommands: autoApproveCommands)
                connection = nil
            } catch {
                guard wanted() else { return }
                reviewStarts[reviewID] = nil
                chats.update(id) {
                    $0.updateAgentReview(in: reviewID) {
                        $0.status = HostBranchSync.isDeclined(error) ? .stopped : .failed
                        $0.error = error.localizedDescription
                    }
                }
                saveChats()
            }
        }
    }

    /// Picks up reviews that were running on a host when Pre quit or the project closed. Commands then ask on the card.
    func resumeReviews() {
        for session in chats.sessions {
            for review in session.reviews where review.agentReview?.hostRecord != nil && remoteReviews[review.id] == nil {
                followReview(review.id, in: session.id, autoApproveCommands: false)
            }
        }
    }

    /// Reads the review from its start, so its text is complete after a relaunch too.
    private func followReview(_ reviewID: UUID, in id: String, initial: HostConnection? = nil, autoApproveCommands: Bool) {
        guard let hosts, let saved = chats.session(id)?.reviews.first(where: { $0.id == reviewID })?.agentReview,
              let record = saved.hostRecord, let account = record.run.account, let agent = saved.provider.agentProvider else { return }
        let provider = saved.provider
        let remote = RemoteChat(hosts.remoteTask(record, initial: initial), account: account)
        let control = ChatTurnControl(permission: .plan, skills: [], account: account)
        remote.attach(to: control)
        remote.onStateChange = { [weak self, weak remote] in
            guard let self, let remote, remoteReviews[reviewID] === remote else { return }
            let activity: String? = switch remote.run.state {
            case .waiting: "Reconnecting to \(record.hostName)…"
            case .stopped: "Can’t follow it on \(record.hostName)"
            default: nil
            }
            chats.update(id) { $0.updateAgentReview(in: reviewID) { $0.activity = activity } }
        }
        remoteReviews[reviewID] = remote
        reviewControls[reviewID] = control
        remote.run.attach()
        Task { [weak self] in
            var reducer = RunAgentReviewReducer()
            var agentSession: String?
            for await event in remote.events {
                guard let self, remoteReviews[reviewID] === remote else { return }
                switch event {
                case .sessionStarted(let session, _, _):
                    agentSession = session
                case .modelsReported(let models):
                    AgentModelStore.shared.update(models, for: provider, scope: .host(record.hostID, profile: account.profileName))
                case .rateLimitsReported(let snapshot):
                    AgentUsageStore.shared.record(snapshot, account: account)
                case .approvalRequested(let request):
                    if autoApproveCommands, request.kind == .command, control.answer(request.id, .approveOnce) {
                        chats.update(id) {
                            $0.updateAgentReview(in: reviewID) { $0.activity = "Allowed \(request.toolName): \(request.summary)" }
                        }
                        continue
                    }
                    reviewApprovals[reviewID] = request
                case .approvalResolved(let request):
                    if reviewApprovals[reviewID]?.id == request { reviewApprovals[reviewID] = nil }
                case .userInputRequested(let request):
                    _ = control.answerUserInput(request.id, .cancelled)
                default: break
                }
                let advised = event.advising(agent, on: record.hostName, platform: remote.run.platform,
                    command: Self.hostExecutable(agent, settings),
                    profile: hostProfiles.profilesByHost[record.hostID]?.first { $0.name == account.profileName })
                chats.update(id) { $0.updateAgentReview(in: reviewID) { reducer.apply(advised, to: &$0) } }
            }
            guard let self, remoteReviews[reviewID] === remote else { return }
            forgetReview(reviewID)
            var isCompleted = false
            chats.update(id) {
                $0.updateAgentReview(in: reviewID) {
                    if $0.status == .running { $0.status = .completed }
                    $0.activity = nil
                    $0.hostRecord = nil
                    isCompleted = $0.status == .completed
                }
            }
            if let agentSession { closeRemoteSession(agentSession, on: record.hostID) }
            if isCompleted { sendAutoReviewToChat(reviewID, in: id) }
            saveChats()
        }
    }

    /// Why a running review can't be followed until the person retries, or nil.
    func reviewProblem(_ reviewID: UUID) -> String? {
        guard let run = remoteReviews[reviewID]?.run, case .stopped(let problem) = run.state else { return nil }
        return "Can’t follow the review on \(run.record.hostName). \(problem)"
    }

    private func forgetReview(_ reviewID: UUID) {
        remoteReviews[reviewID] = nil
        reviewControls[reviewID] = nil
        reviewApprovals[reviewID] = nil
    }

    /// Stops a running review, on its host too, without sending what it found so far.
    func stopAutoReview(_ reviewID: UUID, in id: String) {
        let start = reviewStarts.removeValue(forKey: reviewID), remote = remoteReviews[reviewID]
        start?.cancel()
        forgetReview(reviewID)
        guard start != nil || remote != nil else { return }
        chats.update(id) {
            $0.updateAgentReview(in: reviewID) {
                if $0.status == .running { $0.status = .stopped }
                $0.activity = nil
                $0.hostRecord = nil
            }
        }
        saveChats()
        guard let remote else { return }
        Task { [weak self] in
            if let problem = await remote.run.stop(discardResult: true) {
                self?.message = problem + " The review may still be running there."
            }
            remote.detach()
        }
    }

    func stopAutoReviews(in id: String) {
        for review in chats.session(id)?.reviews ?? [] { stopAutoReview(review.id, in: id) }
    }

    /// Leaves running reviews to their hosts; they're picked up when the project opens again.
    func detachReviews() {
        for task in reviewStarts.values { task.cancel() }
        reviewStarts.removeAll()
        let remotes = remoteReviews.values
        remoteReviews.removeAll()
        reviewControls.removeAll()
        reviewApprovals.removeAll()
        for remote in remotes { remote.detach() }
    }

    func answerReviewApproval(_ reviewID: UUID, _ request: AgentApprovalRequest, _ decision: AgentApprovalDecision) {
        guard reviewControls[reviewID]?.answer(request.id, decision) == true else { return }
        if reviewApprovals[reviewID]?.id == request.id { reviewApprovals[reviewID] = nil }
    }

    /// Sends the findings to the chat they're about, after its running reply if there is one.
    func sendAutoReviewToChat(_ reviewID: UUID, in id: String) {
        guard let session = chats.session(id), !session.isFinished,
              let draft = session.reviews.first(where: { $0.id == reviewID })?.agentReview?
                .feedback(permission: session.permission, skills: sendableSkills(session)) else { return }
        chats.update(id) {
            $0.updateAgentReview(in: reviewID) { $0.sentBack = true }
            $0.queue.append(draft)
        }
        advanceChat(id)
        saveChats()
    }
}
#endif
