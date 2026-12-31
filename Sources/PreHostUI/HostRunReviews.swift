import EditorCore
import Foundation
import PreHostClient
import PreWorkspaceUI

/// Inline reviews of a host chat's changes by another model, on the host and branch the run worked on. Shared by Mac and iPad.
public extension RemoteChatCoordinator {
    /// Runs a read-only Plan review on the host, shown on the run's card, and sends its findings to the chat.
    func startHostReview(_ review: RunReview, in id: String, provider: ChatProvider, model: AgentModelOption, autoApproveCommands: Bool) {
        guard let session = chats.session(id), !session.isFinished, let agent = provider.agentProvider, let root = chatWorkspace, let branches = chatBranches,
              let host = chatHosts?.list.hosts.first(where: { $0.id == session.place?.host.hostID }) else { return }
        let reviewID = review.id
        stopHostReview(reviewID, in: id)
        chats.update(id) {
            $0.setAgentReview(RunAgentReview(provider: provider, modelName: "\(provider.shortName) · \(model.displayName)"), in: reviewID)
        }
        let draft = ChatDraft(text: RunReview.reviewPrompt, attachments: [.runChanges(review, replies: session.finalReplies(for: review))], permission: .plan)
        let wanted = { [weak self] in self?.reviewStarts[reviewID] != nil && !Task.isCancelled }
        reviewStarts[reviewID] = Task {
            var connection: HostConnection?
            defer { connection?.close() }
            do {
                let ready = try await branches.prepare(session.place?.branch, on: host, for: .chat(session.title), hostBranchContext(), isWanted: wanted)
                connection = ready.connection
                let account = try await trustedAccount(for: agent, on: host, over: ready.connection)
                guard wanted() else { return }
                let request = ChatTurnRequest(history: [], message: draft.forHost(folder: ready.root, workspace: root, sentSkills: []),
                                              model: AgentModelChoice.resolve(chat: model.value, setting: nil))
                let turn = HostChatTurn(provider: agent, executable: try hostCommand(agent), request: request, images: [],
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
                checkpointChats()
            }
        }
    }

    /// Picks up reviews that were running on a host when Pre quit or the project closed. Commands then ask on the card.
    func resumeHostReviews() {
        for session in chats.sessions {
            for review in session.reviews where review.agentReview?.hostRecord != nil && remoteReviews[review.id] == nil {
                followReview(review.id, in: session.id, autoApproveCommands: false)
            }
        }
    }

    /// Reads the review from its start, so its text is complete after a relaunch too.
    private func followReview(_ reviewID: UUID, in id: String, initial: HostConnection? = nil, autoApproveCommands: Bool) {
        guard let hosts = chatHosts, let saved = chats.session(id)?.reviews.first(where: { $0.id == reviewID })?.agentReview,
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
                    command: (try? hostCommand(agent)) ?? agent.rawValue,
                    profile: hostAgentProfiles.profilesByHost[record.hostID]?.first { $0.name == account.profileName })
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
            checkpointChats()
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
    func stopHostReview(_ reviewID: UUID, in id: String) {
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
        checkpointChats()
        guard let remote else { return }
        Task { [weak self] in
            if let problem = await remote.run.stop(discardResult: true) {
                self?.reportStopFailure(problem + " The review may still be running there.", in: id)
            }
            remote.detach()
        }
    }

    /// Leaves running reviews to their hosts; they're picked up when the project opens again.
    func detachHostReviews() {
        for task in reviewStarts.values { task.cancel() }
        reviewStarts.removeAll()
        let remotes = remoteReviews.values
        remoteReviews.removeAll()
        reviewControls.removeAll()
        reviewApprovals.removeAll()
        for remote in remotes { remote.detach() }
    }
}
