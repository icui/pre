import EditorCore
import Foundation
import PreHostClient
import PreWorkspaceUI

/// One coordinator per workspace. Both apps own the same session and live turn state.
/// The window supplies the composer, persistence, profile selection and UI notifications.
@MainActor
public protocol RemoteChatCoordinator: AnyObject {
    var chats: ChatSessions { get set }
    var remoteChats: [String: RemoteChat] { get set }
    var chatControls: [String: ChatTurnControl] { get set }
    var loadingHostChanges: Set<String> { get set }
    /// The plan access each chat was given, kept while Pre runs so its agent stays open between messages.
    var chatPlanTokens: [String: UUID] { get set }
    /// Inline reviews on hosts (HostRunReviews.swift), by `RunReview.id`: those being started, and those running.
    var reviewStarts: [UUID: Task<Void, Never>] { get set }
    var remoteReviews: [UUID: RemoteChat] { get set }
    var reviewControls: [UUID: ChatTurnControl] { get set }
    var reviewApprovals: [UUID: AgentApprovalRequest] { get set }
    var plan: PlanModel { get }
    var settings: ResolvedSettings { get }
    /// The skills on this device.
    var skillCatalog: SkillCatalog { get }
    var chatWorkspace: URL? { get }
    var chatRoot: URL? { get }
    var chatHosts: HostsModel? { get }
    var chatBranches: HostBranchSync? { get }
    var hostAgentProfiles: HostAgentProfileStore { get }
    func hostBranchContext() async throws -> HostBranchContext
    /// The account to use on `host`, decided from the host's profiles as they are now.
    func trustedAccount(for provider: AgentProvider, on host: ExecutionHostProfile, over connection: HostConnection) async throws -> AgentAccountBinding
    /// The command a host looks up on its own PATH.
    func hostCommand(_ provider: AgentProvider) throws -> String
    /// Sends a finished review's findings to the chat they're about, after its running reply if there is one.
    func sendAutoReviewToChat(_ reviewID: UUID, in id: String)
    /// The host the chat runs on, or will with its first message. Nil on this device.
    func hostChatTarget(_ session: ChatSession) -> HostChatTarget?
    var area: MainAreaState { get }
    var chatArchive: ChatArchiveScheduler { get }
    func chatArchiveCandidate(_ session: ChatSession) -> ChatAutoArchiveTracker.Candidate
    func checkpointChats()
    /// A reply or a revert may have changed files where `session` works on `host`.
    func hostFilesChanged(in session: ChatSession, on host: ExecutionHostProfile)
    func restoreToComposer(_ drafts: [ChatDraft], in id: String)
    func advanceFollowUps(_ id: String)
    func hostFailure(_ event: AgentEvent, in id: String) -> AgentEvent
    func remoteEvent(_ event: AgentEvent, in id: String)
    func remoteStateChanged(_ id: String)
    func finishStoppedChat(_ id: String)
    func reportStopFailure(_ problem: String, in id: String)
}

public extension RemoteChatCoordinator {
    func reconcileChatAutoArchive() {
        let candidates = chats.active.map(chatArchiveCandidate)
        let due = chatArchive.schedule(candidates, timeout: settings.chatAutoArchiveTimeout) { [weak self] in
            self?.reconcileChatAutoArchive()
        }
        for id in due { finishChat(id) }
    }

    /// Gives the chat's agent the plan tools of this workspace, answered here: nil without a plan.
    /// The same token each time, or its CLI would have to start again for every message.
    func grantPlan(to session: ChatSession, over connection: HostConnection) async -> UUID? {
        guard let root = chatWorkspace, let provider = session.provider.agentProvider,
              let access = try? RemotePlanSession(workspace: root, chatID: session.id, agent: provider.rawValue) else { return nil }
        access.onSubmit = { [weak self] in Task { @MainActor in self?.plan.reloadProposals() } }
        let token = chatPlanTokens[session.id] ?? UUID()
        guard (try? await access.grant(token, on: connection)) != nil else { return nil }
        chatPlanTokens[session.id] = token
        return token
    }

    /// Start only after the branch's worktree is ready and the host profile has been checked.
    func launchRemoteTurn(_ id: String, draft: ChatDraft, history: [ChatMessage], host: ExecutionHostProfile,
                          ready: HostBranchSync.Ready, account: AgentAccountBinding, executable: String,
                          help: HelpPassage? = nil, skills: [AgentSkill] = [], plan: UUID? = nil,
                          wanted: () -> Bool) async throws {
        guard wanted(), let root = chatWorkspace, let session = chats.session(id),
              let provider = session.provider.agentProvider else { throw CancellationError() }
        let images = try await RemoteChat.upload(draft, over: ready.connection)
        guard wanted() else { throw CancellationError() }
        let descriptor = session.provider.descriptor
        let message = draft.forHost(folder: ready.root, workspace: root, sentSkills: skills.map(\.name))
        let request = ChatTurnRequest(history: history, message: message,
            help: help, resumeSessionID: session.agentSessionID,
            model: AgentModelChoice.resolve(chat: session.model, setting: descriptor.modelSettingKey.map { settings.string(for: $0) }),
            effort: AgentModelChoice.resolve(chat: session.effort, setting: descriptor.effortSettingKey.map { settings.string(for: $0) }))
        let turn = HostChatTurn(provider: provider, executable: executable, request: request, images: images,
            skills: skills, codexSandbox: settings.codexSandbox,
            claudeInteractiveApprovals: settings.bool(for: .agentClaudeInteractiveApprovals), planSession: plan)
        let record = try await RemoteChat.start(turn, in: ready.worktree, path: ready.path,
                                                 account: account, host: host, over: ready.connection)
        guard wanted() else {
            await ready.connection.abandon(record.run.id)
            throw CancellationError()
        }
        chats.update(id) {
            $0.recordHostSkills(skills, on: host.name)
            $0.hostRun = HostChatRun(record: record, planSession: plan)
            $0.codexSandbox = provider == .codex
                ? AgentPermissionManager.codexSandbox(for: draft.permission, configured: turn.codexSandbox) : nil
        }
    }

    /// A new run and a restored run attach at their saved cursor with the same pending questions.
    func attachRemoteChat(_ session: ChatSession, hosts: HostsModel, initial: HostConnection? = nil,
                          onConnect: ((HostConnection) -> Void)? = nil) -> RemoteChat? {
        let id = session.id
        guard let saved = session.hostRun, let account = saved.record.run.account,
              remoteChats[id] == nil else { return nil }
        let sent = session.messages.last { $0.role == .user }
        let control = ChatTurnControl(permission: sent?.permission ?? session.permission, skills: sent?.skills ?? [], account: account)
        let remote = RemoteChat(hosts.remoteTask(saved.record, initial: initial, after: saved.cursor), account: account,
            session: session.agentSessionID, approvals: session.run.pendingApprovals, questions: session.run.pendingUserInputs)
        remote.attach(to: control)
        remote.onNotice = { [weak self, weak remote] text in
            guard let self, let remote, remoteChats[id] === remote else { return }
            chats.update(id) {
                $0.messages.append(ChatMessage(role: .notice, text: text))
                $0.streamingMessageID = nil
            }
        }
        remote.onStateChange = { [weak self, weak remote] in
            guard let self, let remote, remoteChats[id] === remote else { return }
            remoteStateChanged(id)
        }
        remote.onConnect = onConnect
        chatControls[id] = control
        remoteChats[id] = remote
        remote.run.attach()
        return remote
    }

    /// Drain the old run before retrying a missing session. Restored turns never retry.
    /// Nil means the workspace detached and the caller must leave the saved run alone.
    func followRemoteChat(_ id: String, remote: RemoteChat, retryMissing: Bool) async -> Bool? {
        guard let control = chatControls[id], let session = chats.session(id) else { return nil }
        var restart = false
        for await event in remote.events {
            guard !Task.isCancelled, remoteChats[id] === remote else { return nil }
            if restart { continue }
            if case .failed(kind: .sessionNotFound, _) = event {
                chats.update(id) { $0.agentSessionID = nil; $0.sessionGrants.removeAll() }
                if retryMissing { restart = true; continue }
            }
            if case .modelsReported(let models) = event {
                AgentModelStore.shared.update(models, for: session.provider,
                    scope: .host(remote.run.record.hostID, profile: control.account.profileName))
            }
            if case .rateLimitsReported(let snapshot) = event { AgentUsageStore.shared.record(snapshot, account: control.account) }
            let advised = hostFailure(event, in: id)
            let shown = area.shownEntries.contains(id)
            var delivered: AgentEvent?
            chats.update(id) {
                delivered = $0.receive(advised, control: control, isShown: shown, cursor: remote.takeCursor())
            }
            if let delivered { remoteEvent(delivered, in: id) }
            switch event {
            case .approvalRequested, .approvalResolved, .userInputRequested, .userInputResolved,
                 .turnCompleted, .failed, .cancelled:
                checkpointChats()
            default: break
            }
        }
        guard !Task.isCancelled, remoteChats[id] === remote else { return nil }
        remoteChats[id] = nil
        chatControls[id] = nil
        remoteStateChanged(id)
        let shown = area.shownEntries.contains(id)
        chats.update(id) {
            $0.hostRun = nil
            if !restart, $0.isRunning { $0.apply(.turnCompleted(summary: nil, usage: nil), isShown: shown) }
        }
        if !restart { loadHostChanges(of: remote.run.record, in: id) }
        return restart
    }

    /// Serialize follow-ups behind the current acknowledgement, including while the
    /// host is draining its last events after turnCompleted.
    func sendRemoteFollowUp(_ draft: ChatDraft, in session: ChatSession, account: AgentAccountBinding?) -> Bool {
        let id = session.id
        guard session.place?.host.hostID != nil,
              session.isRunning || session.pendingSteer != nil || remoteChats[id] != nil || session.writeWait != nil
        else { return false }
        if let remote = remoteChats[id], remote.run.connection != nil,
           session.canSteer(control: chatControls[id], account: account, skills: draft.skills, configuredSandbox: settings.codexSandbox) {
            steerHostChat(id, draft, into: remote)
        } else {
            chats.update(id) { $0.queue.append(draft) }
        }
        return true
    }

    private func steerHostChat(_ id: String, _ draft: ChatDraft, into remote: RemoteChat) {
        guard let root = chatWorkspace, let folder = chatRoot else {
            restoreToComposer([draft], in: id)
            return
        }
        let help = HelpContextSelector.bundled.passage(for: draft.text)
        chats.update(id) { $0.pendingSteer = draft }
        checkpointChats()
        Task { [weak self] in
            let outcome = await remote.steer(draft, help: help, folder: folder, workspace: root)
            guard let self, chatWorkspace == root, chats.session(id)?.pendingSteer == draft else { return }
            switch outcome {
            case .taken:
                chats.update(id) { $0.pendingSteer = nil; $0.steer(draft, helpTopic: help?.label) }
            case .refused:
                chats.update(id) { $0.pendingSteer = nil; $0.queue.insert(draft, at: 0) }
            case .unknown:
                recoverSteer(id)
            }
            advanceFollowUps(id)
            checkpointChats()
        }
    }

    func recoverSteer(_ id: String) {
        guard chats.session(id)?.pendingSteer != nil else { return }
        var draft: ChatDraft?
        chats.update(id) { draft = $0.recoverSteer() }
        if let draft { restoreToComposer([draft], in: id) }
    }

    /// A close takes the pane away only once the host accepted Stop.
    func finishChat(_ id: String, then close: (() -> Void)? = nil) {
        guard let session = chats.session(id), !session.isFinished else { return }
        let finish = { [weak self] in
            guard let self else { return }
            finishStoppedChat(id)
            close?()
        }
        if session.isRunning, let remote = remoteChats[id] {
            stopRemoteChat(id, remote: remote, then: finish)
        } else {
            finish()
        }
    }

    /// Leave the chat active, including its write lock and Stop button, on a failed stop.
    func stopRemoteChat(_ id: String, remote: RemoteChat, then finish: (() -> Void)? = nil) {
        guard let session = chats.session(id) else { return }
        chats.update(id) { $0.queue.removeAll() }
        restoreToComposer(session.queue, in: id)
        recoverSteer(id)
        checkpointChats()
        Task { [weak self] in
            let problem = await remote.run.stop()
            guard let self, let current = chats.session(id), current.turnCount == session.turnCount,
                  remoteChats[id] === remote || current.hostRun == nil else { return }
            if let problem, current.isRunning {
                reportStopFailure(problem + " The reply may still be running there.", in: id)
                return
            }
            finish?()
        }
    }

    func closeRemoteSession(_ session: ChatSession) {
        guard let saved = session.agentSessionID, let hostID = session.place?.host.hostID else { return }
        closeRemoteSession(saved, on: hostID)
    }

    func closeRemoteSession(_ saved: String, on hostID: UUID) {
        guard !saved.isEmpty, let root = chatRoot, let hosts = chatHosts,
              let host = hosts.list.hosts.first(where: { $0.id == hostID }),
              let project = HostProjectIDs.known(for: root, on: host.id) else { return }
        Task {
            guard let connection = try? await hosts.backend.open(host, workspace: project, progress: { _ in }) else { return }
            defer { connection.close() }
            _ = try? await connection.call(.closeChat(session: saved))
        }
    }

    func detachRemoteChats() {
        for remote in remoteChats.values { remote.detach() }
        remoteChats.removeAll()
    }

    private func loadHostChanges(of record: HostTaskRecord, in id: String) {
        guard let hosts = chatHosts, let session = chats.session(id), let root = chatWorkspace,
              let host = hosts.list.hosts.first(where: { $0.id == record.hostID }) else { return }
        let project = record.run.worktree.workspace
        let source = HostWorktreeSource(host: host, backend: hosts.backend) { project }
        let sessions = chats.sessions
        loadingHostChanges.insert(id)
        Task { [weak self] in
            let card = await source.review(of: record, in: session, among: sessions)
            guard let self, chatWorkspace == root else { return }
            loadingHostChanges.remove(id)
            chats.update(id) { $0.addHostReview(card) }
            checkpointChats()
        }
    }
}

/// Recheck when the first eligible chat is due. Coalesce streaming updates without
/// continually postponing a deadline while another chat is busy.
@MainActor
public final class ChatArchiveScheduler {
    private var tracker = ChatAutoArchiveTracker()
    private var timer: Timer?
    private var pending: Task<Void, Never>?

    public init() {}

    public func reset() {
        pending?.cancel()
        pending = nil
        timer?.invalidate()
        timer = nil
        tracker.reset()
    }

    public func request(_ check: @escaping @MainActor () -> Void) {
        guard pending == nil else { return }
        pending = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(1)) } catch { return }
            self?.pending = nil
            check()
        }
    }

    func schedule(_ candidates: [ChatAutoArchiveTracker.Candidate], timeout: TimeInterval?,
                  check: @escaping @MainActor () -> Void) -> [String] {
        let result = tracker.reconcile(candidates: candidates, timeout: timeout)
        timer?.invalidate()
        timer = nil
        if let next = result.nextFireDate, let timeout {
            let timer = Timer(fire: next, interval: 0, repeats: false) { _ in
                Task { @MainActor in check() }
            }
            timer.tolerance = min(60, timeout * 0.05)
            RunLoop.main.add(timer, forMode: .common)
            self.timer = timer
        }
        return result.dueIDs
    }
}
