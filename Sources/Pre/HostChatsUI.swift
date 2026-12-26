import AppKit
import EditorCore
import PreHostUI
import PreWorkspaceUI
import SwiftUI

/// Chats whose agent runs on an execution host, in the workspace's synced folder there (step 8).
/// Pre syncs, starts one run per message and follows it; the host's CLI, account and session do the
/// work and go on without this Mac.
extension WorkspaceWindowModel {
    // MARK: Where a chat runs

    /// Where the chat runs: fixed by its first message, and until then wherever Run on points.
    func chatPlace(_ session: ChatSession) -> ChatPlace {
        session.place ?? ChatPlace(host: session.provider.agentProvider == nil ? .thisMac : runDestinationPreference.host)
    }

    /// Why the chat can't go on, or nil. A chat never moves to another host or back to this Mac.
    func chatPlaceProblem(_ session: ChatSession) -> String? {
        let host = chatPlace(session).host
        guard let problem = runHostProblem(host) else { return nil }
        return session.place == nil ? problem + " " + Self.chooseRunHostHint
            : problem + " This chat ran there and can’t continue elsewhere. Its messages stay here; start a new chat to go on."
    }

    /// The account the chat's next message uses.
    func chatAccount(_ session: ChatSession) -> AgentAccountBinding {
        let host = chatPlace(session).host
        guard host != .thisMac else { return activeAgentAccount(for: session.provider) }
        return resolvedAgentAccount(for: host, provider: session.provider.agentProvider).binding
    }

    func chatProfileName(_ session: ChatSession) -> String? {
        chatPlace(session).host == .thisMac ? agentProfile?.name : chatAccount(session).profileName
    }

    /// Which model catalog (`local` vs. a remote host & profile) applies to `session`.
    func chatModelScope(_ session: ChatSession) -> AgentModelCatalogScope {
        guard case .remote(let hostID, _) = chatPlace(session).host else { return .local }
        return .host(hostID, profile: chatProfileName(session))
    }

    /// Queries the chat's execution host for installed CLI model catalogs.
    func refreshHostModels(for session: ChatSession, allProviders: Bool) {
        guard case .remote(let hostID, _) = chatPlace(session).host,
              let host = ExecutionHostsModel.shared.list.hosts.first(where: { $0.id == hostID }) else { return }
        let providers: [ChatProvider] = allProviders ? [.claude, .codex, .antigravity] : [session.provider]
        let profile = chatProfileName(session)
        let workspace = mainFolder.flatMap { try? HostProjectIDs.identity(for: syncedRoot ?? $0) }
            ?? ExecutionHostsModel.shared.list.device
        AgentModelStore.shared.refreshHostCatalogs(
            providers: providers,
            hostID: host.id,
            profile: profile,
            openConnection: {
                try await ExecutionHostsModel.shared.backend.open(host, workspace: workspace, progress: { _ in })
            },
            executable: { [self] agent in
                try? self.hostExecutable(agent.descriptor.provider)
            }
        )
    }

    /// The local folder a synced folder follows.
    private var syncedRoot: URL? { git?.root ?? mainFolder }

    // MARK: Sending

    /// A turn that couldn't start, for a reason that isn't an error of the connection's.
    private struct NotStarted: LocalizedError {
        let errorDescription: String?
    }

    /// Sends `draft` to the chat's host: sync, start the run, then follow its events. A message
    /// that never got there goes back to the composer.
    func startHostTurn(_ id: SmartEntry.ID, _ draft: ChatDraft, on host: TaskHost, retryHistory: [ChatMessage]?) {
        guard let session = chats.session(id), let provider = session.provider.agentProvider, let hostID = host.hostID else { return }
        let help = helpSelector.passage(for: draft.text)
        let history = retryHistory ?? session.messages
        var messageID: UUID?
        chats.update(id) {
            if $0.place == nil { $0.place = ChatPlace(host: host) }
            if retryHistory == nil {
                $0.send(draft, helpTopic: help.map { "\($0.topicTitle) › \($0.heading)" })
                messageID = $0.messages.last?.id
            } else {
                $0.run.isRunning = true
                $0.run.lastFailure = nil
            }
        }
        sidebarActivity.record(id)
        chatVoice.handleTurnStarted(for: id)
        // Holds the folder in this window's queue from here on; the account is known once the host answered.
        let waiting = ChatTurnControl(permission: draft.permission, skills: draft.skills,
                                      account: session.accountBinding ?? .host(hostID))
        chatControls[id] = waiting
        let startedAt = Date()
        chatTasks[id] = Task { [weak self] in
            guard let self else { return }
            let started: (chat: RemoteChat, control: ChatTurnControl)
            do {
                started = try await startHostRun(id, draft, history: history, help: help, provider: provider, hostID: hostID, for: waiting)
            } catch {
                if chatControls[id] === waiting { hostTurnDidNotStart(id, messageID, draft, error) }
                return
            }
            let end = await followChatTurn(id, started.chat.events, control: started.control,
                                           sandbox: provider == .codex ? configuredCodexSandbox : nil,
                                           startsOver: chats.session(id)?.agentSessionID != nil && retryHistory == nil, remote: started.chat)
            guard !Task.isCancelled else { return }
            await hostTurnEnded(id, end, draft: draft, history: history, account: started.control.account, startedAt: startedAt)
        }
    }

    /// Bring the synced folder up to date and start the turn there. Throws while it's certain that
    /// nothing was sent, or `HostConnectionError.uncertain` when it isn't.
    private func startHostRun(_ id: SmartEntry.ID, _ draft: ChatDraft, history: [ChatMessage], help: HelpPassage?, provider: AgentProvider,
                              hostID: UUID, for waiting: ChatTurnControl) async throws -> (RemoteChat, ChatTurnControl) {
        guard let mainFolder, let title = chats.session(id)?.title else { throw CancellationError() }
        let hosts = ExecutionHostsModel.shared
        guard let host = hosts.list.hosts.first(where: { $0.id == hostID }) else {
            throw NotStarted(errorDescription: "The host is no longer in Settings › Hosts.")
        }
        let isWanted = { [weak self] in self?.chatControls[id] === waiting }
        let ready = try await hostSync.ready(for: mainFolder, on: host, purpose: .chat(title), isWanted: isWanted)
        let connection = ready.connection
        do {
            if git == nil { refreshGit(immediate: true) }
            // Which sign-in to use is decided from the host's list as it is now.
            let store = HostAgentProfileStore.shared
            store.note(try await connection.agentProfiles(), on: hostID)
            let resolved = resolvedAgentAccount(for: .remote(id: host.id, name: host.name), provider: provider)
            guard !resolved.isMissingHostProfile else {
                throw NotStarted(errorDescription: "The agent profile “\(resolved.binding.displayName)” is no longer on \(host.name). Choose another in Settings › Agents › Profiles.")
            }
            let account = resolved.binding
            if let before = chats.session(id), let bound = before.accountBinding, !bound.isSameAccount(as: account) {
                closeHostSession(of: before, on: hostID)
            }
            guard isWanted() else { throw CancellationError() }
            chats.update(id) {
                $0.prepareForTurn(under: account)
                $0.place?.folder = ready.path
                if let notice = ready.notice { $0.messages.append(ChatMessage(role: .notice, text: notice)) }
            }
            guard let session = chats.session(id) else { throw CancellationError() }
            let images = try await RemoteChat.upload(draft, over: connection)
            let plan = await grantPlan(to: session, provider: provider, over: connection)
            let skills = skillCatalog.pinned(named: draft.skills, for: session.provider)
            let request = ChatTurnRequest(
                history: history, message: draft.forHost(folder: ready.root, workspace: mainFolder), help: help,
                resumeSessionID: session.agentSessionID,
                model: AgentModelChoice.resolve(chat: session.model, setting: modelSetting(session.provider)),
                effort: AgentModelChoice.resolve(chat: session.effort, setting: effortSetting(session.provider)))
            let turn = HostChatTurn(provider: provider, executable: try hostExecutable(session.provider), request: request, images: images,
                                    skills: skills, codexSandbox: configuredCodexSandbox,
                                    claudeInteractiveApprovals: settings.bool(for: .agentClaudeInteractiveApprovals), planSession: plan)
            guard isWanted() else { throw CancellationError() }
            let record = try await RemoteChat.start(turn, in: ready.worktree, path: ready.path, account: account, host: host, over: connection)
            guard isWanted() else {
                await connection.abandon(record.run.id)
                throw CancellationError()
            }
            let control = ChatTurnControl(permission: draft.permission, skills: draft.skills, account: account)
            chats.update(id) { $0.hostRun = HostChatRun(record: record, planSession: plan) }
            // Survives Pre being killed from here on.
            saveChats()
            return (attachHostChat(id, record, control: control, provider: provider, initial: connection), control)
        } catch {
            connection.close()
            throw error
        }
    }

    /// The command the host looks up on its own PATH. A path set here names a file on this Mac.
    func hostExecutable(_ provider: ChatProvider) throws -> String {
        let configured = (agentExecutable(provider) as NSString).lastPathComponent
        // Test switch, as in `fixtureGuarded`: never a real CLI, here or on a host.
        if UserDefaults.standard.bool(forKey: "PreAgentFixturesOnly") {
            guard configured.hasPrefix("fake-") else { throw NotStarted(errorDescription: "Fixture mode runs only fake-* agents.") }
            return configured
        }
        let binary = provider.descriptor.binarySettingKey.map { settings.string(for: $0).trimmingCharacters(in: .whitespaces) } ?? ""
        return binary.isEmpty || binary.contains("/") ? provider.descriptor.defaultExecutableName ?? provider.rawValue : binary
    }

    /// Give the chat's agent the plan tools of this workspace, answered here: nil without a plan.
    /// The same token each time, or its CLI would have to start again for every message.
    private func grantPlan(to session: ChatSession, provider: AgentProvider, over connection: HostConnection) async -> UUID? {
        guard let mainFolder,
              let plan = try? RemotePlanSession(workspace: mainFolder, chatID: session.id, agent: provider.rawValue) else { return nil }
        let token = hostChatPlanTokens[session.id] ?? UUID()
        guard (try? await plan.grant(token, on: connection)) != nil else { return nil }
        hostChatPlanTokens[session.id] = token
        return token
    }

    private func hostTurnDidNotStart(_ id: SmartEntry.ID, _ messageID: UUID?, _ draft: ChatDraft, _ error: any Error) {
        chatTasks[id] = nil
        chatControls[id] = nil
        chatVoice.handleTurnStopped(for: id)
        let host = chats.session(id)?.place?.host.displayName ?? "The host"
        if case HostConnectionError.uncertain = error {
            chats.update(id) {
                $0.apply(.failed(kind: .other, message: "The connection to \(host) closed before it confirmed this message, so Pre can’t tell whether the agent got it. It wasn’t sent again."))
            }
        } else {
            if let messageID { takeBack(messageID, draft, in: id) } else { chats.update(id) { $0.run.isRunning = false } }
            if !HostSync.isDeclined(error) {
                chats.update(id) { $0.messages.append(ChatMessage(role: .notice, text: "Not sent to \(host). \(error.localizedDescription)")) }
            }
        }
        startWaitingWrites()
    }

    /// Put a message the agent never got back in the composer, with everything queued behind it.
    private func takeBack(_ messageID: UUID, _ draft: ChatDraft, in id: SmartEntry.ID) {
        let queued = chats.session(id)?.queue ?? []
        chats.update(id) {
            $0.queue.removeAll()
            $0.takeBack(messageID)
        }
        restoreToComposer([draft] + queued, in: id)
    }

    private func hostTurnEnded(_ id: SmartEntry.ID, _ end: ChatTurnEnd, draft: ChatDraft, history: [ChatMessage],
                               account: AgentAccountBinding, startedAt: Date) async {
        let record = chats.session(id)?.hostRun?.record
        remoteChats[id] = nil
        remoteChatStates[id] = nil
        chats.update(id) { $0.hostRun = nil }
        if end == .sessionMissing { return startChatTurnOver(id, draft, history: history) }
        if let record { loadHostChanges(of: record, in: id) }
        // Updates to the folder waited for an editing turn. In any other, a command the person allowed
        // may have changed files without reporting it; syncing notes those, so links to them can say so.
        if let mainFolder, case .host(let hostID) = account.target,
           let host = ExecutionHostsModel.shared.list.hosts.first(where: { $0.id == hostID }) {
            hostSync.noteSaved(in: mainFolder, root: syncedRoot, savedPaths: [], on: host)
        }
        guard let provider = chats.session(id)?.provider else { return startWaitingWrites() }
        await chatTurnEnded(id, provider: provider, account: account, startedAt: startedAt)
    }

    /// Adds the Changed files card for a turn that ended on a host, from the versions saved there.
    /// The next message doesn't wait for it.
    private func loadHostChanges(of record: HostTaskRecord, in id: SmartEntry.ID) {
        guard let session = chats.session(id), session.place != nil, let mainFolder,
              let host = ExecutionHostsModel.shared.list.hosts.first(where: { $0.id == record.hostID }) else { return }
        let workspace = record.run.worktree.workspace
        let source = HostWorktreeSource(host: host, backend: ExecutionHostsModel.shared.backend) { workspace }
        let sessions = chats.sessions
        let ended = Date()
        loadingHostChanges.insert(id)
        Task { [weak self] in
            let card = await source.review(of: record, in: session, among: sessions, ended: ended)
            guard let self else { return }
            loadingHostChanges.remove(id)
            guard self.mainFolder == mainFolder else { return }
            chats.update(id) { $0.addHostReview(card) }
        }
    }

    /// Retrieve Changes for the host a chat runs on.
    func retrieveHostChanges(of session: ChatSession) {
        guard let root = syncedRoot,
              let host = ExecutionHostsModel.shared.list.hosts.first(where: { $0.id == session.place?.host.hostID }) else { return NSSound.beep() }
        Task { await hostSync.retrieve(root, from: host) }
    }

    // MARK: Following

    private func attachHostChat(_ id: SmartEntry.ID, _ record: HostTaskRecord, control: ChatTurnControl, provider: AgentProvider,
                                initial: HostConnection? = nil) -> RemoteChat {
        let session = chats.session(id)
        let chat = RemoteChat(ExecutionHostsModel.shared.remoteTask(record, initial: initial, after: session?.hostRun?.cursor ?? 0),
                              account: control.account, session: session?.agentSessionID,
                              approvals: session?.run.pendingApprovals ?? [], questions: session?.run.pendingUserInputs ?? [])
        chat.attach(to: control)
        chat.onNotice = { [weak self] text in
            self?.chats.update(id) {
                $0.messages.append(ChatMessage(role: .notice, text: text))
                $0.streamingMessageID = nil
            }
        }
        chat.onStateChange = { [weak self, weak chat] in
            guard let self, let chat, remoteChats[id] === chat else { return }
            remoteChatStates[id] = chat.run.state
        }
        // Another connection needs the plan access again; the agent's helper keeps its token.
        chat.onConnect = { [weak self] connection in
            guard let self, let session = chats.session(id), hostChatPlanTokens[id] != nil else { return }
            Task { _ = await self.grantPlan(to: session, provider: provider, over: connection) }
        }
        chatControls[id] = control
        remoteChats[id] = chat
        chat.run.attach()
        return chat
    }

    /// Picks up a reply that was running on a host when Pre quit or the window closed.
    func resumeHostChat(_ id: SmartEntry.ID) {
        guard let session = chats.session(id), let hostRun = session.hostRun, let provider = session.provider.agentProvider,
              remoteChats[id] == nil, let account = hostRun.record.run.account,
              let index = session.messages.lastIndex(where: { $0.role == .user }) else { return }
        let sent = session.messages[index]
        let draft = ChatDraft(text: sent.text, displayText: sent.displayText, attachments: sent.attachments,
                              permission: sent.permission ?? session.permission, skills: sent.skills)
        let history = Array(session.messages[..<index])
        hostChatPlanTokens[id] = hostRun.planSession
        let control = ChatTurnControl(permission: draft.permission, skills: draft.skills, account: account)
        let chat = attachHostChat(id, hostRun.record, control: control, provider: provider)
        let startedAt = Date()
        chatTasks[id] = Task { [weak self] in
            guard let self else { return }
            // Starting over would send the message again, which only its own turn may do.
            let end = await followChatTurn(id, chat.events, control: control, sandbox: session.codexSandbox, startsOver: false, remote: chat)
            guard !Task.isCancelled else { return }
            await hostTurnEnded(id, end, draft: draft, history: history, account: account, startedAt: startedAt)
        }
    }

    /// `event` with advice that fits a CLI on another computer.
    func hostFailure(_ event: AgentEvent, in id: SmartEntry.ID) -> AgentEvent {
        guard case .failed = event, let session = chats.session(id), let provider = session.provider.agentProvider,
              case .remote(let hostID, let host) = session.place?.host else { return event }
        return event.advising(provider, on: host, platform: remoteChats[id]?.run.platform,
                              command: (try? hostExecutable(session.provider)) ?? provider.rawValue,
                              profile: HostAgentProfileStore.shared.profilesByHost[hostID]?.first { $0.name == session.accountBinding?.profileName })
    }

    // MARK: Answers, messages and Stop

    /// False, saying why, while the host can't be reached: the question stays open.
    func canAnswerHostChat(_ id: SmartEntry.ID) -> Bool {
        guard let chat = remoteChats[id], chat.run.connection == nil else { return true }
        NSSound.beep()
        return false
    }

    /// Sends a message into the reply that's running. One the host can't take waits in the queue.
    func steerHostChat(_ id: SmartEntry.ID, _ draft: ChatDraft, into chat: RemoteChat) {
        guard let mainFolder, let syncedRoot else { return }
        Task { [weak self] in
            let outcome = await chat.steer(draft, folder: syncedRoot, workspace: mainFolder)
            guard let self, let session = chats.session(id) else { return }
            switch outcome {
            case .taken: chats.update(id) { $0.steer(draft) }
            case .refused where session.isRunning: chats.update(id) { $0.send(draft) }
            case .refused: startChatTurn(id, draft)
            case .unknown:
                restoreToComposer([draft], in: id)
                chat.onNotice?("The connection closed before the host confirmed your message, so Pre can’t tell whether the agent got it. It’s back in the composer.")
            }
        }
    }

    /// Stop a host's reply. It's over when the host says so; one that can't be reached goes on.
    func stopHostChat(_ id: SmartEntry.ID) {
        guard let chat = remoteChats[id] else {
            // Still syncing: nothing was sent.
            chatTasks.removeValue(forKey: id)?.cancel()
            chatControls[id] = nil
            if let sent = chats.session(id)?.messages.last(where: { $0.role == .user }) {
                takeBack(sent.id, ChatDraft(text: sent.text, attachments: sent.attachments, permission: sent.permission ?? .ask, skills: sent.skills), in: id)
            }
            startWaitingWrites()
            return
        }
        chats.update(id) { $0.queue.removeAll() }
        Task { [weak self] in
            guard let problem = await chat.run.stop() else { return }
            self?.chats.update(id) { $0.messages.append(ChatMessage(role: .notice, text: problem + " The reply goes on there.")) }
        }
    }

    /// The chat is over or changed accounts: end its idle process on the host now instead of after
    /// its idle limit.
    func closeHostSession(of session: ChatSession, on hostID: UUID) {
        hostChatPlanTokens[session.id] = nil
        guard let saved = session.agentSessionID, !saved.isEmpty, let mainFolder,
              let host = ExecutionHostsModel.shared.list.hosts.first(where: { $0.id == hostID }),
              let workspace = HostProjectIDs.known(for: syncedRoot ?? mainFolder) else { return }
        let running = remoteChats[session.id]
        Task {
            _ = await running?.run.stop()
            guard let connection = try? await ExecutionHostsModel.shared.backend.open(host, workspace: workspace, progress: { _ in }) else { return }
            _ = try? await connection.call(.closeChat(session: saved))
            connection.close()
        }
    }

    // MARK: Links

    /// Opens the local copy of a file a host's agent linked, and says so when that isn't the same file.
    func openHostChatLink(_ url: URL, in session: ChatSession, host: String) -> Bool {
        guard let folder = session.place?.folder, let root = syncedRoot else { return false }
        switch ChatFileLink.fromHost(url, folder: folder, root: root) {
        case nil: return false
        case .elsewhere(let path):
            presentRunError(title: "That File Is on \(host)", message: "\(path) is outside the synced copy, so there’s no copy of it on this Mac. Open a terminal on \(host) to read it.")
        case .local(let link, let path):
            openHostFile(link, path: path, in: session, host: host)
        }
        return true
    }

    /// Opens this Mac's copy of a file a host's agent changed, by its path in the synced folder.
    func openHostChange(_ path: String, line: Int, in session: ChatSession) {
        guard let root = syncedRoot else { return }
        openHostFile(ChatFileLink(fileURL: root.appending(path: path, directoryHint: .notDirectory), line: line), path: path,
                     in: session, host: session.place?.host.displayName ?? "the host")
    }

    private func openHostFile(_ link: ChatFileLink, path: String, in session: ChatSession, host: String) {
        guard FileManager.default.fileExists(atPath: link.fileURL.path) else {
            return askAboutHostFile("\(path) Isn’t on This Mac",
                                    "It’s in the synced copy on \(host). Retrieve changed files to bring it here.", session, link: nil)
        }
        if let root = syncedRoot, let hostID = session.place?.host.hostID,
           hostSync.record(root: root, host: hostID).mayDiffer(path, editedAt: session.hostChangeDate(of: path)) {
            askAboutHostFile("\(path) Is Different on \(host)",
                             "The file on \(host) was changed there. This Mac has its own version, and line numbers may not match.", session, link: link)
        } else {
            openFileLink(link)
        }
    }

    private func askAboutHostFile(_ title: String, _ message: String, _ session: ChatSession, link: ChatFileLink?) {
        guard let mainFolder, let host = ExecutionHostsModel.shared.list.hosts.first(where: { $0.id == session.place?.host.hostID }) else {
            if let link { openFileLink(link) } else { presentRunError(title: title, message: message) }
            return
        }
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        if link != nil { alert.addButton(withTitle: "Open This Mac’s Version") }
        alert.addButton(withTitle: "Retrieve Changed Files…")
        alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
        let answer = { [weak self] (response: NSApplication.ModalResponse) in
            guard let self else { return }
            if let link, response == .alertFirstButtonReturn { return openFileLink(link) }
            guard response == (link == nil ? .alertFirstButtonReturn : .alertSecondButtonReturn) else { return }
            Task { await self.hostSync.retrieve(self.syncedRoot ?? mainFolder, from: host) }
        }
        if let window { alert.beginSheetModal(for: window, completionHandler: answer) } else { answer(alert.runModal()) }
    }
}

// MARK: - Views

/// Under a reply running on a host: what it's doing, or why Pre can't follow it now.
struct HostChatStatus: View {
    @ObservedObject var window: WorkspaceWindowModel
    @ObservedObject var sync: HostSync
    let session: ChatSession

    var body: some View {
        let host = session.place?.host
        let name = host?.displayName ?? ""
        switch window.remoteChatStates[session.id] {
        case nil where window.remoteChats[session.id] == nil:
            ChatWorkingLabel(text: host?.hostID.flatMap { sync.activity[$0] } ?? "Sending to \(name)…")
        case .connecting, .waiting:
            ChatWorkingLabel(text: "Reconnecting to \(name)… The reply goes on there.")
        case .stopped(let reason):
            HStack(spacing: 8) {
                Label("Can’t follow the reply on \(name). \(reason)", systemImage: "exclamationmark.triangle")
                    .fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button("Retry") { window.remoteChats[session.id]?.run.retry() }
            }
            .font(.callout)
            .padding(10)
            .paneCardSurface(cornerRadius: 8)
        default:
            if session.streamingMessageID == nil { ChatWorkingLabel(text: "Working…") }
        }
    }
}

/// Where the chat runs, beside its model. Left out while there's nowhere but this Mac.
struct ChatPlaceLabel: View {
    @ObservedObject var window: WorkspaceWindowModel
    @ObservedObject private var hosts = ExecutionHostsModel.shared
    let session: ChatSession

    init(window: WorkspaceWindowModel, session: ChatSession) {
        self.window = window
        self.session = session
    }

    var body: some View {
        let host = window.chatPlace(session).host
        if session.provider.agentProvider != nil, host != .thisMac || !hosts.list.hosts.isEmpty {
            Label(host.displayName, systemImage: host == .thisMac ? "laptopcomputer" : "server.rack")
                .font(.caption)
                .foregroundStyle(.paneSecondary)
                .lineLimit(1)
                .fixedSize()
                .help(session.place == nil ? "This chat will run on \(host.displayName), as chosen under Run On. It stays there once you send a message."
                      : "This chat runs on \(host.displayName).")
                .accessibilityLabel("Runs on \(host.displayName)")
        }
    }
}
