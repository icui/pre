import AppKit
import EditorCore
import PreHostUI
import PreWorkspaceUI
import SwiftUI

/// Chats whose agent runs on an execution host, in the workspace's synced folder there (step 8).
/// Pre syncs, starts one run per message and follows it; the host's CLI, account and session do the
/// work and go on without this Mac.
extension WorkspaceWindowModel: RemoteChatCoordinator {
    var chatWorkspace: URL? { mainFolder }
    var chatRoot: URL? { syncedRoot }
    var chatHosts: HostsModel? { ExecutionHostsModel.shared }
    func checkpointChats() { saveChats() }
    func remoteStateChanged(_ id: String) { remoteChatStates[id] = remoteChats[id]?.run.state }
    func remoteEvent(_ event: AgentEvent, in id: String) {
        guard let provider = chats.session(id)?.provider else { return }
        chatVoice.handleChatEvent(event, for: id, providerName: provider.displayName)
    }
    func reportStopFailure(_ problem: String, in id: String) {
        chats.update(id) { $0.messages.append(ChatMessage(role: .notice, text: problem)) }
    }


    func hostChatTarget(_ session: ChatSession) -> HostChatTarget? {
        guard case .remote(let hostID, _) = chatPlace(session).host,
              let host = ExecutionHostsModel.shared.list.hosts.first(where: { $0.id == hostID }) else { return nil }
        return HostChatTarget(host: host, profile: chatProfileName(session), executable: try? hostExecutable(session.provider),
                              worktree: chatPlace(session).worktree)
    }

    // MARK: Where a chat runs

    /// Where the chat runs: fixed by its first message, and until then wherever Run on points.
    func chatPlace(_ session: ChatSession) -> ChatPlace {
        session.place ?? {
            guard session.provider.agentProvider != nil else { return ChatPlace(host: .thisMac) }
            let place = runDestinationPreference
            return ChatPlace(host: place.host, worktree: place.worktree)
        }()
    }

    /// The place the chat's header and VoiceOver name. Nil while there's nowhere but this Mac.
    func chatPromptHost(_ session: ChatSession) -> String? {
        let place = chatPlace(session)
        guard session.provider.agentProvider != nil,
              place.host != .thisMac || !ExecutionHostsModel.shared.list.hosts.isEmpty else { return nil }
        return place.title
    }

    /// Opens Changes at Working Changes, where the synced copy and each worktree have a section.
    func showChanges(of session: ChatSession) {
        guard let git else { return }
        UserDefaults.standard.set(ChangesListKind.working.rawValue, forKey: ChangesLayoutKeys.list)
        // Remote Changes shows one host at a time; worktrees have their own sections.
        if let place = session.place, place.worktree == nil, let host = place.host.hostID { remoteChangesState.pickedHost = host }
        openLink(git.changes(remoteCount: remoteChangeCount), from: session.id)
    }

    /// Why the chat can't go on, or nil. A chat never moves to another host or back to this Mac.
    func chatPlaceProblem(_ session: ChatSession) -> String? {
        let place = chatPlace(session)
        if let problem = runHostProblem(place.host) {
            return session.place == nil ? problem + " " + Self.chooseRunHostHint
                : problem + " This chat ran there and can’t continue elsewhere. Its messages stay here; start a new chat to go on."
        }
        return runProblem(RunDestinationPreference(host: place.host, worktree: place.worktree))
    }

    /// The account the chat's next message uses.
    func chatAccount(_ session: ChatSession) -> AgentAccountBinding {
        let host = chatPlace(session).host
        guard host != .thisMac else { return activeAgentAccount(for: session.provider) }
        let resolved = resolvedAgentAccount(for: host, provider: session.provider.agentProvider).binding
        if case .remote(let hostID, _) = host, HostAgentProfileStore.shared.profilesByHost[hostID] == nil,
           resolved.profileName != nil, resolved.configFolder == nil,
           let bound = session.accountBinding, bound.target == resolved.target,
           bound.profileName == resolved.profileName, bound.configFolder != nil {
            return bound
        }
        return resolved
    }

    func chatProfileName(_ session: ChatSession) -> String? {
        chatPlace(session).host == .thisMac ? agentProfile?.name : chatAccount(session).profileName
    }

    /// Which model catalog (`local` vs. a remote host & profile) applies to `session`.
    func chatModelScope(_ session: ChatSession) -> AgentModelCatalogScope {
        guard case .remote(let hostID, _) = chatPlace(session).host else { return .local }
        return .host(hostID, profile: chatProfileName(session))
    }

    var hostWorkspaceID: Identity<Workspace> {
        mainFolder.flatMap { try? HostProjectIDs.identity(for: syncedRoot ?? $0) }
            ?? ExecutionHostsModel.shared.list.device
    }

    /// Queries the chat's execution host for installed CLI model catalogs.
    func refreshHostModels(for session: ChatSession, allProviders: Bool) {
        guard case .remote(let hostID, _) = chatPlace(session).host,
              let host = ExecutionHostsModel.shared.list.hosts.first(where: { $0.id == hostID }) else { return }
        let providers: [ChatProvider] = allProviders ? [.claude, .codex, .antigravity] : [session.provider]
        let profile = chatProfileName(session)
        let workspace = hostWorkspaceID
        AgentModelStore.shared.refreshHostCatalogs(
            providers: providers,
            hostID: host.id,
            profile: profile,
            openConnection: {
                let connection = try await ExecutionHostsModel.shared.backend.open(host, workspace: workspace, progress: { _ in })
                await Self.loadHostProfilesIfNeeded(on: host.id, over: connection)
                return connection
            },
            executable: { [self] agent in
                try? self.hostExecutable(agent.descriptor.provider)
            }
        )
    }

    private static func loadHostProfilesIfNeeded(on hostID: UUID, over connection: HostConnection) async {
        guard HostAgentProfileStore.shared.profilesByHost[hostID] == nil,
              let profiles = try? await connection.agentProfiles() else { return }
        HostAgentProfileStore.shared.note(profiles, on: hostID)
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
        let place = chatPlace(session)
        let help = helpSelector.passage(for: draft.text)
        let history = retryHistory ?? session.messages
        var messageID: UUID?
        chats.update(id) {
            if $0.place == nil { $0.place = place }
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
            let started: RemoteChat
            do {
                started = try await startHostRun(id, draft, history: history, help: help, provider: provider, hostID: hostID, for: waiting)
            } catch {
                if chatControls[id] === waiting { hostTurnDidNotStart(id, messageID, draft, error) }
                return
            }
            let retry = chats.session(id)?.agentSessionID != nil && retryHistory == nil
            guard let restart = await followRemoteChat(id, remote: started, retryMissing: retry) else { return }
            await hostTurnEnded(id, restart: restart, draft: draft, history: history, account: started.account, startedAt: startedAt)
        }
    }

    /// Bring the synced folder up to date and start the turn there. Throws while it's certain that
    /// nothing was sent, or `HostConnectionError.uncertain` when it isn't.
    private func startHostRun(_ id: SmartEntry.ID, _ draft: ChatDraft, history: [ChatMessage], help: HelpPassage?, provider: AgentProvider,
                              hostID: UUID, for waiting: ChatTurnControl) async throws -> RemoteChat {
        guard let mainFolder, let title = chats.session(id)?.title else { throw CancellationError() }
        let hosts = ExecutionHostsModel.shared
        guard let host = hosts.list.hosts.first(where: { $0.id == hostID }) else {
            throw NotStarted(errorDescription: "The host is no longer in Settings › Hosts.")
        }
        let isWanted = { [weak self] in self?.chatControls[id] === waiting }
        let ready = try await hostSync.ready(for: mainFolder, on: host, worktree: chats.session(id)?.place?.worktree, purpose: .chat(title), isWanted: isWanted)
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
                closeHostSession(of: before)
            }
            guard isWanted() else { throw CancellationError() }
            chats.update(id) {
                $0.prepareForTurn(under: account)
                $0.place?.folder = ready.path
                if let notice = ready.notice { $0.messages.append(ChatMessage(role: .notice, text: notice)) }
            }
            guard let session = chats.session(id) else { throw CancellationError() }
            let plan = await grantPlan(to: session, over: connection)
            let skills = await skillsToSend(draft.skills, in: id, over: connection)
            try await launchRemoteTurn(id, draft: draft, history: history, host: host, ready: ready,
                account: account, executable: try hostExecutable(session.provider), help: help,
                skills: skills, plan: plan, wanted: isWanted)
            saveChats()
            guard let current = chats.session(id), let remote = attachHostChat(current, provider: provider, initial: connection)
            else { throw CancellationError() }
            return remote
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
        return settings.hostExecutable(provider.descriptor)
    }

    private func hostTurnDidNotStart(_ id: SmartEntry.ID, _ messageID: UUID?, _ draft: ChatDraft, _ error: any Error) {
        chatTasks[id] = nil
        chatControls[id] = nil
        chatVoice.handleTurnStopped(for: id)
        let host = chats.session(id)?.place?.title ?? "The host"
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

    private func hostTurnEnded(_ id: SmartEntry.ID, restart: Bool, draft: ChatDraft, history: [ChatMessage],
                               account: AgentAccountBinding, startedAt: Date) async {
        chatTasks[id] = nil
        if restart { return startChatTurnOver(id, draft, history: history) }
        // Updates to the folder waited for an editing turn. In any other, a command the person allowed
        // may have changed files without reporting it; syncing notes those, so links to them can say so.
        if let session = chats.session(id), case .host(let hostID) = account.target,
           let host = ExecutionHostsModel.shared.list.hosts.first(where: { $0.id == hostID }) {
            hostFilesChanged(in: session, on: host)
        }
        guard let provider = chats.session(id)?.provider else { return startWaitingWrites() }
        await chatTurnEnded(id, provider: provider, account: account, startedAt: startedAt)
    }

    func hostFilesChanged(in session: ChatSession, on host: ExecutionHostProfile) {
        guard let mainFolder else { return }
        if session.place?.worktree != nil {
            // The synced copy had no part in it.
            hostSync.noteWorktreeWorkEnded(root: syncedRoot, on: host.id)
        } else {
            hostSync.noteSaved(in: mainFolder, root: syncedRoot, savedPaths: [], on: host)
            scheduleRemotePrefetch()
        }
    }

    /// Retrieve Changes for the host a chat runs on.
    func retrieveHostChanges(of session: ChatSession) {
        guard let root = syncedRoot,
              let host = ExecutionHostsModel.shared.list.hosts.first(where: { $0.id == session.place?.host.hostID }) else { return NSSound.beep() }
        Task { await hostSync.retrieve(root, from: host) }
    }

    // MARK: Following

    private func attachHostChat(_ session: ChatSession, provider: AgentProvider, initial: HostConnection? = nil) -> RemoteChat? {
        let id = session.id
        return attachRemoteChat(session, hosts: ExecutionHostsModel.shared, initial: initial) { [weak self] connection in
            guard let self, let session = chats.session(id) else { return }
            if let hostID = session.place?.host.hostID {
                Task { await Self.loadHostProfilesIfNeeded(on: hostID, over: connection) }
            }
            if chatPlanTokens[id] != nil {
                Task { _ = await self.grantPlan(to: session, over: connection) }
            }
        }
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
        chatPlanTokens[id] = hostRun.planSession
        guard let chat = attachHostChat(session, provider: provider) else { return }
        let startedAt = Date()
        chatTasks[id] = Task { [weak self] in
            guard let self else { return }
            // Starting over would send the message again, which only its own turn may do.
            guard let restart = await followRemoteChat(id, remote: chat, retryMissing: false) else { return }
            await hostTurnEnded(id, restart: restart, draft: draft, history: history, account: account, startedAt: startedAt)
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
        stopRemoteChat(id, remote: chat)
    }

    /// The chat is over or changed accounts: end its idle process on the host now instead of after
    /// its idle limit.
    func closeHostSession(of session: ChatSession) {
        chatPlanTokens[session.id] = nil
        closeRemoteSession(session)
    }

    // MARK: Links

    /// Opens a file a host's agent linked: the one here, or the host's version when it may differ.
    func openHostChatLink(_ url: URL, in session: ChatSession, host: String) -> Bool {
        guard let folder = session.place?.folder, let root = syncedRoot else { return false }
        switch ChatFileLink.fromHost(url, folder: folder, root: root) {
        case nil: return false
        case .elsewhere(let path, let line):
            openOutsideHostFile(path, line: line, on: session.place?.host.hostID, name: host)
        case .local(let link, let path) where session.place?.worktree != nil:
            openWorktreeFile(path, line: link.line, in: session.place?.worktree, on: session.place?.host.hostID)
        case .local(let link, let path):
            openHostFile(link, path: path, on: session.place?.host.hostID, name: host, editedAt: session.hostChangeDate(of: path))
        }
        return true
    }

    /// Opens a path a program printed in a terminal on a host. `directory` is the shell's current folder.
    func openHostPath(_ link: HostPathLink, directory: String, in record: HostTerminalRecord) {
        switch link.target(in: directory, syncedFolder: record.place == .hostFolder ? nil : record.path) {
        case .outside(let path):
            openOutsideHostFile(path, line: link.line, on: record.hostID, name: record.hostName)
        case .synced(let path) where record.worktree != nil:
            openWorktreeFile(path, line: link.line, in: record.worktree, on: record.hostID)
        case .synced(let path):
            guard let root = syncedRoot else { return }
            // Anything in the terminal may just have changed it, so the host's version is checked first.
            openHostFile(ChatFileLink(fileURL: root.appending(path: path, directoryHint: .notDirectory), line: link.line), path: path,
                         on: record.hostID, name: record.hostName, editedAt: .now)
        }
    }

    private func openOutsideHostFile(_ path: String, line: Int?, on hostID: UUID?, name: String) {
        guard git != nil else {
            return presentRunError(title: "That File Is on \(name)", message: "Pre shows a host’s files only in a project with a Git repository. Read \(path) in a terminal there.")
        }
        guard let hostID, hostSync.host(hostID) != nil else {
            return presentRunError(title: "That File Is on \(name)", message: "\(name) is no longer in Settings › Hosts, so Pre can’t read \(path).")
        }
        showHostFile(path, line: line, on: hostID, as: SmartEntry.RemoteDiff(host: hostID, path: path).entry)
    }

    /// Opens a worktree's version of a file. The one here is on another branch.
    func openWorktreeFile(_ path: String, line: Int?, in worktree: ChosenWorktree?, on hostID: UUID?) {
        guard let root = git?.root, let worktree, let hostID, !path.isEmpty else { return NSSound.beep() }
        let ref = SmartEntry.RemoteDiff(host: hostID, path: path, worktree: worktree.id)
        remoteChangesState.showFile(ref, line: line, root: root)
        fileModes[ref.entry.id] = .hostFile
        openLink(ref.entry)
    }

    /// Opens a file a host's agent changed, by its path in the folder it ran in.
    func openHostChange(_ path: String, line: Int, in session: ChatSession) {
        if let worktree = session.place?.worktree { return openWorktreeFile(path, line: line, in: worktree, on: session.place?.host.hostID) }
        guard let root = syncedRoot else { return }
        openHostFile(ChatFileLink(fileURL: root.appending(path: path, directoryHint: .notDirectory), line: line), path: path,
                     on: session.place?.host.hostID, name: session.place?.host.displayName ?? "the host",
                     editedAt: session.hostChangeDate(of: path))
    }

    private func openHostFile(_ link: ChatFileLink, path: String, on hostID: UUID?, name host: String, editedAt: Date?) {
        let isHere = FileManager.default.fileExists(atPath: link.fileURL.path)
        guard let root = git?.root, let hostID, hostSync.hostsWithSyncedFolder(root: root).contains(where: { $0.id == hostID }) else {
            if isHere { return openFileLink(link) }
            return presentRunError(title: "\(path) Isn’t on This Mac", message: "It was in the synced copy on \(host), which this project no longer uses.")
        }
        guard isHere else { return showHostFile(path, line: link.line, on: hostID, as: SmartEntry.RemoteDiff(host: hostID, path: path).entry) }
        let url = FileNode.canonical(link.fileURL)
        let entry = SmartEntry.file(url, relativeTo: containingFolder(of: url))
        if (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true { return openFileLink(link) }
        if hostSync.record(root: root, host: hostID).mayDiffer(path, editedAt: editedAt) {
            return showHostFile(path, line: link.line, on: hostID, as: entry)
        }
        Task {
            // Syncing never compares an ignored file, such as a build log.
            if await hostSync.isIgnored(path, root: root) {
                showHostFile(path, line: link.line, on: hostID, as: entry)
            } else {
                openFileLink(link)
            }
        }
    }

    private func showHostFile(_ path: String, line: Int?, on host: UUID, as entry: SmartEntry) {
        remoteChangesState.showFile(path, on: host, line: line)
        fileModes[entry.id] = .hostFile
        openLink(entry)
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
