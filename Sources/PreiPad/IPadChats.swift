#if os(iOS)
import EditorCore
import PreHostClient
import PreHostUI
import PreWorkspaceUI
import SwiftUI

extension IPadModel: RemoteChatCoordinator {
    var chatWorkspace: URL? { workspace?.root }
    var chatRoot: URL? { git?.root ?? chatWorkspace }
    var chatHosts: HostsModel? { hosts }
    func hostChatTarget(_ session: ChatSession) -> HostChatTarget? {
        chatHost(session).map { host in
            HostChatTarget(host: host, profile: chatProfileName(for: host),
                           executable: session.provider.agentProvider.map { Self.hostExecutable($0, settings) },
                           worktree: chatWorktree(session))
        }
    }
    func checkpointChats() { saveChats(includeDrafts: true) }
    func advanceFollowUps(_ id: String) { advanceChat(id) }
    func remoteStateChanged(_ id: String) { objectWillChange.send() }
    func remoteEvent(_ event: AgentEvent, in id: String) { scheduleChatSave() }
    func reportStopFailure(_ problem: String, in id: String) { message = problem }

    func hostFailure(_ event: AgentEvent, in id: String) -> AgentEvent {
        guard case .failed = event, let session = chats.session(id), let provider = session.provider.agentProvider,
              let record = session.hostRun?.record else { return event }
        return event.advising(provider, on: record.hostName, platform: remoteChats[id]?.run.platform,
            command: Self.hostExecutable(provider, settings),
            profile: hostProfiles.profilesByHost[record.hostID]?.first { $0.name == session.accountBinding?.profileName })
    }

    func restoreToComposer(_ drafts: [ChatDraft], in id: String) {
        guard !drafts.isEmpty else { return }
        chatText[id] = (drafts.map(\.text) + [chatText[id] ?? ""]).filter { !$0.isEmpty }.joined(separator: "\n")
    }


    /// A chat with what Settings › Agents starts new ones with.
    func addChat(provider: ChatProvider? = nil, permission: AgentPermissionLevel? = nil, skills: [String] = [],
                 stepID: String? = nil) -> ChatSession {
        chats.add(provider: provider ?? settings.chatProvider, permission: permission ?? settings.chatPermission,
                  pinnedSkills: skills, stepID: stepID)
    }

    func newChat(provider: ChatProvider? = nil) { openFromView(addChat(provider: provider).entry, replacingSameKind: true) }

    /// A chat that runs in `place`, with the message written but not sent.
    func newChat(in place: ChatPlace, prompt: String) {
        let chat = addChat()
        chats.update(chat.id) { $0.place = place }
        chatText[chat.id] = prompt
        openFromView(chat.entry)
    }

    /// New Chat with File: the file's current text, unsaved edits included, is pinned to the chat.
    func newChat(with url: URL) {
        attachment(for: url) { model, file in
            let chat = model.addChat()
            model.pin(file, to: chat.id)
            model.open(chat.entry)
        }
    }

    /// Add to Context: the same for a chat that exists.
    func addToContext(_ url: URL, of id: String) {
        attachment(for: url) { model, file in
            model.pin(file, to: id)
            if let chat = model.chats.session(id), !model.area.shownEntries.contains(id) { model.open(chat.entry) }
        }
    }

    /// Pins `file` for the chat's next messages, replacing an earlier copy of it.
    func pin(_ file: ChatAttachment, to id: String) {
        chats.update(id) {
            $0.pinnedContext.removeAll { $0.attachment.path == file.path && $0.attachment.title == file.title }
            $0.pinnedContext.append(PinnedChatContext(attachment: file, source: nil))
        }
        saveChats()
    }

    private func attachment(for url: URL, then use: @escaping (IPadModel, ChatAttachment) -> Void) {
        guard let path = relativePath(for: url) else { return }
        let edited = buffers[url]?.text
        Task {
            guard let text = await Task.detached(operation: { edited ?? (try? CoordinatedFiles.read(url).text) }).value else {
                message = "“\(url.lastPathComponent)” can’t be read as text."
                return
            }
            guard relativePath(for: url) == path else { return }
            use(self, ChatAttachment(kind: .file, title: url.lastPathComponent, text: ChatAttachment.bounded(text), path: path))
        }
    }

    // MARK: Closing

    struct ClosingChat: Equatable {
        let id: String
        let title: String
        /// Finish Chat leaves the chat open where it is; Close Chat takes it out of the main area.
        let keepsPane: Bool
    }

    private func hasDraft(_ id: String) -> Bool {
        !(chatText[id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Finish Chat from the menu. A running reply asks first.
    func confirmFinishChat(_ id: String) {
        guard let chat = chats.session(id) else { return }
        if chat.isRunning {
            closingChat = ClosingChat(id: id, title: chat.title, keepsPane: true)
        } else {
            finishChat(id)
        }
    }

    /// Moves a chat to past chats, stopping its reply. One with nothing in it is removed instead.
    func finishStoppedChat(_ id: String) {
        guard let chat = chats.session(id), !chat.isFinished else { return }
        if chatStarts[id] != nil || !chat.queue.isEmpty { stopChat(id) }
        chatPlanTokens[id] = nil
        closeRemoteSession(chat)
        if chats.session(id)?.isEmptyForFinish == true, !hasDraft(id) {
            withAnimation(reduceMotion ? nil : Motion.spring) {
                removeFromLayout(id)
                chats.remove(id)
                chatText[id] = nil
            }
        } else {
            // A saved chat changes sections. Don't carry the swipe animation into Past Chats.
            withTransaction(Transaction(animation: nil)) { chats.finish(id) }
        }
        saveChats()
    }

    /// Deletes a chat, its transcript and its panes (e.g. a past chat from History).
    func removeChat(_ id: SmartEntry.ID) {
        stopChat(id)
        if let session = chats.session(id) { closeRemoteSession(session) }
        removeFromLayout(id)
        chats.remove(id)
        chatText[id] = nil
        pins.remove(id)
        sidebarClose.remove(id)
        unreadEntries.removeAll { $0 == id }
        saveChats(includeDrafts: true)
    }

    /// Removes the chats in `ids` that left the main area with nothing in them, so dismissing,
    /// minimizing or closing an unused New Chat leaves no row behind.
    func removeEmptyChats(_ ids: [String]) {
        for id in ids where !area.shownEntries.contains(id) && isEmptyChat(id) {
            chats.remove(id)
            chatText[id] = nil
        }
    }

    func isEmptyChat(_ id: String) -> Bool {
        !pins.pinned.contains(id) && !hasDraft(id) && chats.session(id)?.isEmptyForMinimize == true
    }

    // MARK: Auto-archive

    /// Something auto-archiving depends on changed. Checks once things settle, not on every streamed word.
    func noteChatActivity() {
        chatArchive.request { [weak self] in self?.reconcileChatAutoArchive() }
    }

    func chatArchiveCandidate(_ session: ChatSession) -> ChatAutoArchiveTracker.Candidate {
        ChatAutoArchiveTracker.Candidate(id: session.id, isEligible: ChatAutoArchiveTracker.isEligible(
            session: session, isShown: area.shownEntries.contains(session.id), isPinned: pins.pinned.contains(session.id),
            hasDraft: hasDraft(session.id), hasBackgroundTasks: false, hasRunningReview: loadingHostChanges.contains(session.id)))
    }

    // Keep unsent text on this device. Draft-only chats have no transcript to reopen.
    private struct SavedDrafts: Codable {
        var text: [String: String]
        var unsaved: [Data]
    }

    private static func takeBackStart(_ session: inout ChatSession) {
        guard let sent = session.messages.last(where: { $0.role == .user }) else { return }
        session.takeBack(sent.id)
        session.queue.insert(ChatDraft(text: sent.text, displayText: sent.displayText, attachments: sent.attachments,
                                       permission: sent.permission ?? .ask, skills: sent.skills), at: 0)
    }

    private func draftText(_ session: ChatSession) -> String {
        (session.queue.map(\.text) + [chatText[session.id] ?? ""]).filter { !$0.isEmpty }.joined(separator: "\n")
    }

    func saveChats(includeDrafts: Bool = false) {
        pendingChatSave?.cancel()
        pendingChatSave = nil
        guard let root = workspace?.root else { return }
        // A start without a host record is still provisional. Snapshot it as a draft
        // without cancelling the live send when the app merely goes into the background.
        var snapshot = chats
        for id in chatStarts.keys { snapshot.update(id, Self.takeBackStart) }
        for chat in snapshot.sessions where chat.writeWait != nil && !chat.messages.contains(where: { $0.role == .user }) {
            snapshot.update(chat.id) { $0.releasePlace() }
        }
        savedChats = ChatArchive.sync(snapshot, saved: savedChats, main: root, keepOutOfGit: true)
        guard includeDrafts, let selectedProject else { return }
        let url = chatDraftsURL(selectedProject)
        do {
            var drafts = SavedDrafts(text: [:], unsaved: [])
            for session in snapshot.sessions {
                let text = draftText(session)
                guard !text.isEmpty else { continue }
                drafts.text[session.id] = text
                if savedChats[session.id] == nil { drafts.unsaved.append(try ChatArchive.encode(session)) }
            }
            if drafts.text.isEmpty {
                if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
            } else {
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try JSONEncoder().encode(drafts).write(to: url, options: .atomic)
            }
        } catch {
            message = "Couldn’t save chat drafts. \(error.localizedDescription)"
        }
    }

    // Coalesce streamed updates without postponing the replay checkpoint indefinitely.
    private func scheduleChatSave() {
        guard pendingChatSave == nil else { return }
        pendingChatSave = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(1)) } catch { return }
            self?.saveChats()
        }
    }

    func detachChats() {
        saveChats(includeDrafts: true)
        for task in chatStarts.values { task.cancel() }
        detachRemoteChats()
        chatArchive.reset()
    }

    func restoreChats() {
        guard let root = workspace?.root else { return }
        let saved = ChatArchive.load(main: root)
        chats.restore(saved)
        if let selectedProject, let data = try? Data(contentsOf: chatDraftsURL(selectedProject)),
           let drafts = try? JSONDecoder().decode(SavedDrafts.self, from: data) {
            chats.restore(drafts.unsaved.compactMap(ChatArchive.decode))
            chatText = drafts.text
        }
        savedChats = Dictionary(saved.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for session in saved where session.pendingSteer != nil { recoverSteer(session.id) }
        resumeChats()
    }

    func resumeChats() {
        for session in chats.sessions where session.hostRun != nil && remoteChats[session.id] == nil {
            followChat(session.id)
        }
    }

    /// The worktree the chat runs in, or will with its first message.
    func chatWorktree(_ session: ChatSession) -> ChosenWorktree? { session.place == nil ? runWorktree : session.place?.worktree }

    /// "nuc", or "nuc · quiet-harbor" in a worktree.
    func chatPlaceTitle(_ session: ChatSession) -> String? {
        guard let host = chatHost(session) else { return session.place?.title }
        return RunDestinationPreference(host: .remote(id: host.id, name: host.name), worktree: chatWorktree(session)).title
    }

    /// Opens Changes at Working Changes, where the synced copy and each worktree have a section.
    func showChanges(of session: ChatSession) {
        guard let git else { return }
        UserDefaults.standard.set(ChangesListKind.working.rawValue, forKey: ChangesLayoutKeys.list)
        // Remote Changes shows one host at a time; worktrees have their own sections.
        if let place = session.place, place.worktree == nil, let host = place.host.hostID { remoteChanges.pickedHost = host }
        openLink(git.changes(remoteCount: remoteChangeCount), from: session.id)
    }

    func chatHost(_ session: ChatSession) -> ExecutionHostProfile? {
        guard let place = session.place else { return runHost }
        return hosts?.list.hosts.first { $0.id == place.host.hostID }
    }

    func chatProfileName(for host: ExecutionHostProfile) -> String? {
        hostProfiles.profileName(for: workspace?.root, hostID: host.id)
    }

    /// The chat's own model, else the one in Settings › Agents, else nil for the CLI's default.
    private func chosenModel(_ session: ChatSession) -> String? {
        AgentModelChoice.resolve(chat: session.model, setting: session.provider.descriptor.modelSettingKey.map { settings.string(for: $0) })
    }

    private func chosenEffort(_ session: ChatSession) -> String? {
        AgentModelChoice.resolve(chat: session.effort, setting: session.provider.descriptor.effortSettingKey.map { settings.string(for: $0) })
    }

    /// The account `provider` uses on `host` for this project.
    func chatAccount(_ provider: AgentProvider?, on host: ExecutionHostProfile) -> AgentAccountBinding? {
        guard let root = workspace?.root else { return nil }
        let resolved = AgentAccountResolver.resolve(destination: .remote(id: host.id, name: host.name), sourceProject: root, provider: provider,
                                                    localProfiles: [], hostBindings: hostProfiles.bindings,
                                                    trustedHostProfiles: hostProfiles.profilesByHost).binding
        guard hostProfiles.profilesByHost[host.id] == nil, resolved.profileName != nil, resolved.configFolder == nil,
              let remembered = chats.sessions.last(where: {
                  $0.provider.agentProvider == provider && $0.accountBinding?.target == resolved.target
                      && $0.accountBinding?.profileName == resolved.profileName && $0.accountBinding?.configFolder != nil
              })?.accountBinding else { return resolved }
        return remembered
    }

    /// The account whose usage a chat shows: the one its last reply ran under, else the one the next will.
    func usageAccount(_ session: ChatSession) -> AgentAccountBinding? {
        session.isRunning ? session.accountBinding : chatHost(session).flatMap { chatAccount(session.provider.agentProvider, on: $0) } ?? session.accountBinding
    }

    func chatModelScope(_ session: ChatSession) -> AgentModelCatalogScope {
        guard let host = chatHost(session) else { return .local }
        return .host(host.id, profile: chatProfileName(for: host))
    }

    func chatModel(_ session: ChatSession) -> (option: AgentModelOption, effort: String?) {
        let scope = chatModelScope(session)
        let model = chosenModel(session)
        let effort = chosenEffort(session)
        return (AgentModelChoice.option(for: model, in: AgentModelStore.shared.models(for: session.provider, scope: scope)), effort)
    }

    func refreshHostModels(for session: ChatSession, allProviders: Bool) {
        guard let host = chatHost(session) else { return }
        refreshHostModels([ChatProvider](allProviders ? [.claude, .codex, .antigravity] : [session.provider]), on: host)
    }

    func refreshHostModels(_ providers: [ChatProvider], on host: ExecutionHostProfile) {
        guard let hosts else { return }
        let profile = chatProfileName(for: host)
        let workspaceID = workspace.flatMap { try? HostProjectIDs.identity(for: git?.root ?? $0.root) } ?? hosts.list.device
        AgentModelStore.shared.refreshHostCatalogs(
            providers: providers,
            hostID: host.id,
            profile: profile,
            openConnection: { [weak self] in
                let connection = try await hosts.backend.open(host, workspace: workspaceID, progress: { _ in })
                await self?.loadHostProfilesIfNeeded(on: host.id, over: connection)
                return connection
            },
            executable: { [settings] in Self.hostExecutable($0, settings) }
        )
    }

    private func loadHostProfilesIfNeeded(on hostID: UUID, over connection: HostConnection) async {
        guard hostProfiles.profilesByHost[hostID] == nil, let profiles = try? await connection.agentProfiles() else { return }
        hostProfiles.note(profiles, on: hostID)
    }

    func refreshHostUsage(for provider: ChatProvider, account: AgentAccountBinding, trigger: AgentUsageRefreshTrigger) {
        guard case .host(let hostID) = account.target, let agent = provider.agentProvider,
              let hosts, let host = hosts.list.hosts.first(where: { $0.id == hostID }) else { return }
        let workspaceID = workspace.flatMap { try? HostProjectIDs.identity(for: git?.root ?? $0.root) } ?? hosts.list.device
        let executable = Self.hostExecutable(agent, settings)
        AgentUsageStore.shared.refreshIfNeeded(for: provider, account: account, trigger: trigger) { [weak self] in
            guard let connection = try? await hosts.backend.open(host, workspace: workspaceID, progress: { _ in }) else { return nil }
            defer { connection.close() }
            return try? await connection.agentUsage(for: agent, executable: executable, account: account) { profiles in
                self?.hostProfiles.note(profiles, on: hostID)
            }
        }
    }

    func sendChat(_ id: String) {
        guard let session = chats.session(id), let host = chatHost(session),
              let text = chatText[id], !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        if let pane = area.layout.pane(containing: id) { commitProvisional(pane) }
        chatText[id] = ""
        send(ChatDraft(text: text, attachments: session.pinnedContext.map(\.attachment), permission: session.permission,
                       skills: sendableSkills(session)), in: session, on: host)
    }

    /// Asks the chat's agent to propose marking its step done, with a log entry.
    func askAgentToProposeStepDone(_ id: String) {
        guard let session = chats.session(id), let host = chatHost(session), let step = plan.stepToMarkDone(in: session) else { return }
        send(PlanModel.proposeDoneMessage(for: step, permission: session.permission, skills: sendableSkills(session)), in: session, on: host)
    }

    private func send(_ draft: ChatDraft, in session: ChatSession, on host: ExecutionHostProfile) {
        let id = session.id
        if sendRemoteFollowUp(draft, in: session, account: chatAccount(session.provider.agentProvider, on: host)) { return }
        chats.update(id) {
            if $0.place == nil { $0.place = ChatPlace(host: .remote(id: host.id, name: host.name), worktree: runWorktree) }
            $0.finished = nil
            $0.queue.append(draft)
        }
        advanceChat(id)
    }

    /// Whether a message sent now joins the running reply instead of waiting for it. A change of
    /// permission or account waits for the next turn.
    func willSteerChat(_ session: ChatSession) -> Bool {
        remoteChats[session.id]?.run.connection != nil &&
            session.canSteer(control: chatControls[session.id], account: chatHost(session).flatMap {
                chatAccount(session.provider.agentProvider, on: $0)
            }, skills: sendableSkills(session), configuredSandbox: settings.codexSandbox)
    }

    func advanceChat(_ id: String, force: Bool = false) {
        guard remoteChats[id] == nil, let session = chats.session(id), !session.isRunning, session.pendingSteer == nil,
              let draft = session.queue.first, let place = session.place, chatHost(session) != nil,
              workspace != nil, hostSync != nil, session.provider.agentProvider != nil else { return }
        if !force, draft.permission.writesWithoutAsking, let holder = chats.writeHolder(excluding: id, in: place) {
            chats.update(id) {
                $0.writeWait = ChatWriteWait(holderID: holder.id, holderTitle: holder.title, since: $0.writeWait?.since ?? .now)
            }
            return
        }
        chats.update(id) {
            $0.writeWait = nil
            $0.queue.removeFirst()
            $0.send(draft)
        }
        guard let sent = chats.session(id)?.messages.last else { return }
        startChat(id, draft: draft, sent: sent, history: session.messages, session: session)
    }

    private func startChat(_ id: String, draft: ChatDraft, sent: ChatMessage, history: [ChatMessage], session: ChatSession) {
        guard let host = chatHost(session), let root = workspace?.root, let hostSync,
              let provider = session.provider.agentProvider else { return }
        let wanted = { [weak self] in self?.chatStarts[id] != nil && !Task.isCancelled }
        chatStarts[id] = Task {
            var connection: HostConnection?
            defer { connection?.close() }
            do {
                let ready = try await hostSync.ready(for: root, on: host, worktree: session.place?.worktree, purpose: .chat(session.title),
                                                     drafts: unsavedDrafts(in: root), isWanted: wanted)
                connection = ready.connection
                let trusted = try await ready.connection.agentProfiles()
                hostProfiles.note(trusted, on: host.id)
                guard wanted() else { return }
                let account = AgentAccountResolver.resolve(destination: .remote(id: host.id, name: host.name),
                    sourceProject: root, provider: provider, localProfiles: [], hostBindings: hostProfiles.bindings,
                    trustedHostProfiles: [host.id: trusted])
                guard !account.isMissingHostProfile else {
                    throw ChatError(errorDescription: "Choose an available profile on \(host.name).")
                }
                if let bound = session.accountBinding, !bound.isSameAccount(as: account.binding) {
                    chatPlanTokens[id] = nil
                    closeRemoteSession(session)
                }
                chats.update(id) {
                    $0.prepareForTurn(under: account.binding)
                    $0.place?.folder = ready.path
                    if let notice = ready.notice { $0.messages.append(ChatMessage(role: .notice, text: notice)) }
                }
                let resuming = chats.session(id)?.agentSessionID != nil
                let skills = await skillsToSend(draft.skills, in: id, over: ready.connection)
                let planAccess = await grantPlan(to: session, over: ready.connection)
                try await launchRemoteTurn(id, draft: draft, history: history, host: host, ready: ready,
                    account: account.binding, executable: Self.hostExecutable(provider, settings),
                    skills: skills, plan: planAccess, wanted: wanted)
                chatStarts[id] = nil
                checkpointChats()
                followChat(id, initial: ready.connection, resumedDraft: resuming ? draft : nil)
                connection = nil
            } catch {
                guard wanted() else { return }
                chatStarts[id] = nil
                if case HostConnectionError.uncertain = error {
                    chats.update(id) { $0.apply(.failed(kind: .other, message: "The host didn’t confirm receipt. Pre hasn’t sent the message again.")) }
                } else {
                    chats.update(id) {
                        $0.takeBack(sent.id)
                        $0.queue.insert(draft, at: 0)
                        if !HostSync.isDeclined(error) {
                            $0.messages.append(ChatMessage(role: .notice, text: "Not sent to \(host.name). \(error.localizedDescription)"))
                        }
                    }
                }
                returnQueue(id)
                saveChats(includeDrafts: true)
                releaseChats()
            }
        }
    }

    /// The command the host looks up on its own PATH.
    private static func hostExecutable(_ provider: AgentProvider, _ settings: ResolvedSettings) -> String {
        // Test switch: never a real CLI.
        return UserDefaults.standard.bool(forKey: "PreAgentFixturesOnly")
            ? "fake-\(provider.descriptor.defaultExecutableName ?? provider.rawValue)-server.sh" : settings.hostExecutable(provider.descriptor)
    }

    private struct ChatError: LocalizedError { let errorDescription: String? }

    private func followChat(_ id: String, initial: HostConnection? = nil, resumedDraft: ChatDraft? = nil) {
        guard let hosts, let session = chats.session(id) else { return }
        chatPlanTokens[id] = session.hostRun?.planSession
        guard let remote = attachRemoteChat(session, hosts: hosts, initial: initial, onConnect: { [weak self] connection in
                  guard let self, let hostID = session.place?.host.hostID else { return }
                  Task { await self.loadHostProfilesIfNeeded(on: hostID, over: connection) }
                  // The host answers the agent's plan tools through this connection.
                  if self.chatPlanTokens[id] != nil { Task { _ = await self.grantPlan(to: session, over: connection) } }
              }) else { return }
        let startedAt = Date()
        Task { [weak self] in
            guard let self, let restart = await followRemoteChat(id, remote: remote, retryMissing: resumedDraft != nil) else { return }
            if restart, let draft = resumedDraft,
               let index = session.messages.lastIndex(where: { $0.role == .user }) {
                chats.update(id) {
                    $0.messages.append(ChatMessage(role: .notice,
                        text: "Previous session wasn’t found. Starting a new session with recent chat history."))
                }
                saveChats()
                startChat(id, draft: draft, sent: session.messages[index],
                          history: Array(session.messages[..<index]), session: session)
                return
            }
            if let host = chatHost(session) { hostFilesChanged(in: session, on: host) }
            let receivedUsage = AgentUsageStore.shared.receivedUpdate(for: session.provider, account: remote.account, since: startedAt)
            refreshHostUsage(for: session.provider, account: remote.account, trigger: .turnFinished(receivedUsageDuringTurn: receivedUsage))
            saveChats()
            // Chats already waiting to write go before this chat's own follow-ups.
            releaseChats()
            advanceChat(id)
        }
    }

    func hostFilesChanged(in session: ChatSession, on host: ExecutionHostProfile) {
        guard let root = workspace?.root else { return }
        if session.place?.worktree != nil {
            // The synced copy had no part in it.
            hostSync?.noteWorktreeWorkEnded(root: git?.root ?? root, on: host.id)
        } else {
            hostSync?.noteSaved(in: root, root: git?.root ?? root, savedPaths: [], on: host)
            scheduleRemotePrefetch()
        }
    }

    /// Retrieve Changes for the host a chat runs on.
    func retrieveChanges(of session: ChatSession) {
        guard let root = workspace?.root, let hostSync, let host = chatHost(session) else { return }
        Task { await hostSync.retrieve(root, from: host) }
    }

    // MARK: Links

    /// Opens a file a reply linked: the one here, or the host's version when it may differ.
    /// False for web links.
    func openChatLink(_ url: URL, in id: String) -> Bool {
        guard let session = chats.session(id), let folder = session.place?.folder, let root = git?.root ?? workspace?.root else { return false }
        let host = session.place?.host.displayName ?? "the host"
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
            guard let root = git?.root ?? workspace?.root else { return }
            // Anything in the terminal may just have changed it, so the host's version is checked first.
            openHostFile(ChatFileLink(fileURL: root.appending(path: path, directoryHint: .notDirectory), line: link.line), path: path,
                         on: record.hostID, name: record.hostName, editedAt: .now)
        }
    }

    private func openOutsideHostFile(_ path: String, line: Int?, on hostID: UUID?, name: String) {
        guard git != nil else {
            message = "Pre shows a host’s files only in a project with a Git repository. Read \(path) in a terminal on \(name)."
            return
        }
        guard let hostID, hostSync?.host(hostID) != nil else {
            message = "\(name) is no longer in Settings › Hosts, so Pre can’t read \(path)."
            return
        }
        showHostFile(path, line: line, on: hostID, as: SmartEntry.RemoteDiff(host: hostID, path: path).entry)
    }

    private func openHostFile(_ link: ChatFileLink, path: String, on hostID: UUID?, name host: String, editedAt: Date?) {
        let isHere = FileManager.default.fileExists(atPath: link.fileURL.path)
        guard let root = git?.root, let hostSync, let hostID,
              hostSync.hostsWithSyncedFolder(root: root).contains(where: { $0.id == hostID }) else {
            if isHere { return openFileLink(link) }
            message = "\(path) isn’t on this iPad. It was in the synced copy on \(host), which this project no longer uses."
            return
        }
        guard isHere else { return showHostFile(path, line: link.line, on: hostID, as: SmartEntry.RemoteDiff(host: hostID, path: path).entry) }
        let entry = entry(for: link.fileURL, isDirectory: false)
        if (try? link.fileURL.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true { return openFileLink(link) }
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

    /// Opens a worktree's version of a file. The one here is on another branch.
    func openWorktreeFile(_ path: String, line: Int?, in worktree: ChosenWorktree?, on hostID: UUID?) {
        guard let root = git?.root, let worktree, let hostID, !path.isEmpty else { return }
        let ref = SmartEntry.RemoteDiff(host: hostID, path: path, worktree: worktree.id)
        remoteChanges.showFile(ref, line: line, root: root)
        hostModes[ref.entry.id] = .hostFile
        openLink(ref.entry)
    }

    private func showHostFile(_ path: String, line: Int?, on host: UUID, as entry: SmartEntry) {
        remoteChanges.showFile(path, on: host, line: line)
        hostModes[entry.id] = .hostFile
        openLink(entry)
    }

    func openFileLink(_ link: ChatFileLink) {
        var isDirectory: ObjCBool = false
        FileManager.default.fileExists(atPath: link.fileURL.path, isDirectory: &isDirectory)
        if let line = link.line, !isDirectory.boolValue {
            openProblem(link.fileURL, line: line, column: link.column)
        } else {
            let entry = entry(for: link.fileURL, isDirectory: isDirectory.boolValue)
            hostModes[entry.id] = nil
            openLink(entry)
        }
    }

    func markReviewed(_ review: UUID, in id: String) {
        chats.update(id) { $0.markReviewed(review) }
        saveChats()
    }

    func answer(_ id: String, _ request: AgentApprovalRequest, _ decision: AgentApprovalDecision) {
        guard remoteChats[id]?.run.connection != nil, let control = chatControls[id] else { return }
        chats.update(id) { _ = $0.answerApproval(request, decision: decision, control: control) }
        saveChats()
    }

    private func releaseChats() {
        for session in chats.waitingWrites { advanceChat(session.id) }
    }

    private func returnQueue(_ id: String) {
        guard let session = chats.session(id) else { return }
        chatText[id] = draftText(session)
        chats.update(id) {
            $0.queue.removeAll()
            $0.writeWait = nil
            if !$0.messages.contains(where: { $0.role == .user }) { $0.releasePlace() }
        }
    }

    func stopChat(_ id: String) {
        if let remote = remoteChats[id] {
            return stopRemoteChat(id, remote: remote)
        } else if let task = chatStarts.removeValue(forKey: id) {
            task.cancel()
            chats.update(id, Self.takeBackStart)
        }
        returnQueue(id)
        saveChats(includeDrafts: true)
        releaseChats()
    }
}
#endif
