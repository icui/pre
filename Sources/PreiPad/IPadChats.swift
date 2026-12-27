#if os(iOS)
import EditorCore
import PreHostClient
import PreHostUI
import PreWorkspaceUI
import SwiftUI

extension IPadModel {
    /// A chat with what Settings › Agents starts new ones with.
    func addChat(provider: ChatProvider? = nil) -> ChatSession {
        chats.add(provider: provider ?? settings.chatProvider, permission: settings.chatPermission)
    }

    func newChat(provider: ChatProvider? = nil) { open(addChat(provider: provider).entry) }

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
            withAnimation(reduceMotion ? nil : Motion.spring) { finishChat(id) }
        }
    }

    /// Moves a chat to past chats, stopping its reply. One with nothing in it is removed instead.
    func finishChat(_ id: String) {
        guard let chat = chats.session(id), !chat.isFinished else { return }
        if chat.isRunning || !chat.queue.isEmpty { stopChat(id) }
        closeHostSession(of: chat)
        if chats.session(id)?.isEmptyForFinish == true, !hasDraft(id) {
            removeFromLayout(id)
            chats.remove(id)
            chatText[id] = nil
        } else {
            chats.finish(id)
        }
        saveChats()
    }

    /// Ends the chat's agent process on its host. Its saved session stays, so a later message resumes it.
    private func closeHostSession(of chat: ChatSession) {
        guard let saved = chat.agentSessionID, !saved.isEmpty, let root = workspace?.root, let hosts,
              let host = hosts.list.hosts.first(where: { $0.id == chat.place?.host.hostID }),
              let project = HostProjectIDs.known(for: git?.root ?? root) else { return }
        let running = remoteChats[chat.id]
        Task {
            _ = await running?.run.stop()
            guard let connection = try? await hosts.backend.open(host, workspace: project, progress: { _ in }) else { return }
            _ = try? await connection.call(.closeChat(session: saved))
            connection.close()
        }
    }

    /// Removes the chats in `ids` that left the main area with nothing in them, so dismissing or
    /// minimizing an unused New Chat leaves no row behind.
    @discardableResult
    func removeEmptyChats(_ ids: [String]) -> Bool {
        let empty = ids.filter { id in
            !area.shownEntries.contains(id) && !pins.pinned.contains(id) && !hasDraft(id)
                && chats.session(id)?.isEmptyForMinimize == true
        }
        for id in empty {
            chats.remove(id)
            chatText[id] = nil
        }
        return !empty.isEmpty
    }

    // MARK: Auto-archive

    /// Something auto-archiving depends on changed. Checks once things settle, not on every streamed word.
    func noteChatActivity() { checkChatArchive(after: 1) }

    private func checkChatArchive(after delay: TimeInterval) {
        chatArchiveCheck?.cancel()
        chatArchiveCheck = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            self?.archiveIdleChats()
        }
    }

    /// Moves idle minimized chats to past chats after the time chosen in Settings › Agents.
    private func archiveIdleChats() {
        let shown = area.shownEntries
        let candidates = chats.active.map { chat in
            ChatAutoArchiveTracker.Candidate(id: chat.id, isEligible: ChatAutoArchiveTracker.isEligible(
                session: chat, isShown: shown.contains(chat.id), isPinned: pins.pinned.contains(chat.id),
                hasDraft: hasDraft(chat.id), hasBackgroundTasks: false, hasRunningReview: false))
        }
        let result = chatArchiveTracker.reconcile(candidates: candidates, timeout: settings.chatAutoArchiveTimeout)
        // Finishing one changes the chats, which checks again.
        for id in result.dueIDs { finishChat(id) }
        if result.dueIDs.isEmpty, let next = result.nextFireDate { checkChatArchive(after: max(1, next.timeIntervalSinceNow)) }
    }

    // Keep unsent text on this device. Draft-only chats have no transcript to reopen.
    private struct SavedDrafts: Codable {
        var text: [String: String]
        var unsaved: [Data]
    }

    private static func takeBackStart(_ session: inout ChatSession) {
        guard let sent = session.messages.last(where: { $0.role == .user }) else { return }
        session.takeBack(sent.id)
        session.queue.insert(ChatDraft(text: sent.text, attachments: sent.attachments,
                                       permission: sent.permission ?? .ask), at: 0)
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
            snapshot.update(chat.id) { $0.place = nil }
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
        for chat in remoteChats.values { chat.run.detach() }
        chatStarts.removeAll()
        remoteChats.removeAll()
        chatControls.removeAll()
        chatText.removeAll()
        closingChat = nil
        hostFileQuestion = nil
        chatArchiveTracker = ChatAutoArchiveTracker()
        chats = ChatSessions()
        savedChats.removeAll()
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
        resumeChats()
    }

    func resumeChats() {
        for session in chats.sessions where session.hostRun != nil && remoteChats[session.id] == nil {
            followChat(session.id)
        }
    }

    func chatHost(_ session: ChatSession) -> ExecutionHostProfile? {
        guard let place = session.place else { return runHost }
        return hosts?.list.hosts.first { $0.id == place.host.hostID }
    }

    func chatProfileName(for host: ExecutionHostProfile) -> String? {
        chatBindings.profileName(for: workspace?.root, hostID: host.id)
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
        return AgentAccountResolver.resolve(destination: .remote(id: host.id, name: host.name), sourceProject: root, provider: provider,
                                            localProfiles: [], hostBindings: chatBindings, trustedHostProfiles: chatProfiles).binding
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
            openConnection: {
                try await hosts.backend.open(host, workspace: workspaceID, progress: { _ in })
            },
            executable: { [settings] in Self.hostExecutable($0, settings) }
        )
    }

    func sendChat(_ id: String) {
        guard let session = chats.session(id), let host = chatHost(session),
              let text = chatText[id], !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let draft = ChatDraft(text: text, attachments: session.pinnedContext.map(\.attachment), permission: session.permission)
        chatText[id] = ""
        if willSteerChat(session), let remote = remoteChats[id] { return steer(draft, into: remote, of: id) }
        chats.update(id) {
            if $0.place == nil { $0.place = ChatPlace(host: .remote(id: host.id, name: host.name)) }
            $0.finished = nil
            $0.queue.append(draft)
        }
        advanceChat(id)
    }

    /// Whether a message sent now joins the running reply instead of waiting for it. A change of
    /// permission or account waits for the next turn.
    func willSteerChat(_ session: ChatSession) -> Bool {
        guard session.isRunning, session.queue.isEmpty, session.provider.agentProvider?.supportsSteering == true,
              let control = chatControls[session.id], control.permission == session.permission,
              remoteChats[session.id]?.run.connection != nil, let host = chatHost(session),
              let account = chatAccount(session.provider.agentProvider, on: host) else { return false }
        return control.account.isSameAccount(as: account)
    }

    /// Sends a message into the running reply. One the host can't take waits in the queue.
    private func steer(_ draft: ChatDraft, into remote: RemoteChat, of id: String) {
        guard let root = workspace?.root else { return }
        let folder = git?.root ?? root
        Task { [weak self] in
            let outcome = await remote.steer(draft, folder: folder, workspace: root)
            guard let self, chats.session(id) != nil else { return }
            switch outcome {
            case .taken:
                chats.update(id) { $0.steer(draft) }
            case .refused:
                chats.update(id) { $0.queue.append(draft) }
                advanceChat(id)
            case .unknown:
                chatText[id] = [draft.text, chatText[id] ?? ""].filter { !$0.isEmpty }.joined(separator: "\n")
                remote.onNotice?("The connection closed before the host confirmed your message, so Pre can’t tell whether the agent got it. It’s back in the message field.")
            }
            saveChats(includeDrafts: true)
        }
    }

    func advanceChat(_ id: String, force: Bool = false) {
        guard remoteChats[id] == nil, let session = chats.session(id), !session.isRunning, let draft = session.queue.first,
              let host = chatHost(session), workspace != nil, hostSync != nil, session.provider.agentProvider != nil else { return }
        if !force, draft.permission.writesWithoutAsking,
           let holder = chats.active.first(where: {
               $0.isRunning && $0.place?.host.hostID == host.id &&
               $0.messages.last(where: { $0.role == .user })?.permission?.writesWithoutAsking == true
           }) {
            // A chat that already waits keeps its place in line.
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
                let ready = try await hostSync.ready(for: root, on: host, purpose: .chat(session.title),
                                                     drafts: unsavedDrafts(in: root), isWanted: wanted)
                connection = ready.connection
                chatProfiles[host.id] = try await ready.connection.agentProfiles()
                guard wanted() else { return }
                let account = AgentAccountResolver.resolve(destination: .remote(id: host.id, name: host.name),
                    sourceProject: root, provider: provider, localProfiles: [], hostBindings: chatBindings,
                    trustedHostProfiles: chatProfiles)
                guard !account.isMissingHostProfile else {
                    throw ChatError(errorDescription: "Choose an available profile on \(host.name).")
                }
                chats.update(id) {
                    $0.prepareForTurn(under: account.binding)
                    $0.place?.folder = ready.path
                    if let notice = ready.notice { $0.messages.append(ChatMessage(role: .notice, text: notice)) }
                }
                let request = ChatTurnRequest(
                    history: history, message: draft.forHost(folder: ready.root, workspace: root),
                    help: nil, resumeSessionID: chats.session(id)?.agentSessionID,
                    model: chosenModel(session), effort: chosenEffort(session))
                let turn = HostChatTurn(provider: provider, executable: Self.hostExecutable(provider, settings), request: request, images: [],
                    skills: [], codexSandbox: settings.codexSandbox,
                    claudeInteractiveApprovals: settings.bool(for: .agentClaudeInteractiveApprovals), planSession: nil)
                let record = try await RemoteChat.start(turn, in: ready.worktree, path: ready.path,
                    account: account.binding, host: host, over: ready.connection)
                guard wanted() else { await ready.connection.abandon(record.run.id); return }
                chatStarts[id] = nil
                chats.update(id) { $0.hostRun = HostChatRun(record: record) }
                saveChats(includeDrafts: true)
                followChat(id, initial: ready.connection, resumedDraft: request.resumeSessionID == nil ? nil : draft)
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
        guard let hosts, let session = chats.session(id), let saved = session.hostRun,
              let account = saved.record.run.account else { return }
        let control = ChatTurnControl(permission: session.messages.last(where: { $0.role == .user })?.permission ?? session.permission,
                                      skills: [], account: account)
        let remote = RemoteChat(hosts.remoteTask(saved.record, initial: initial, after: saved.cursor), account: account,
            session: session.agentSessionID, approvals: session.run.pendingApprovals, questions: session.run.pendingUserInputs)
        chatControls[id] = control
        remoteChats[id] = remote
        remote.attach(to: control)
        remote.onStateChange = { [weak self] in self?.objectWillChange.send() }
        remote.onNotice = { [weak self] text in
            self?.chats.update(id) { $0.messages.append(ChatMessage(role: .notice, text: text)) }
        }
        remote.run.attach()
        Task { [weak self, weak remote] in
            guard let events = remote?.events else { return }
            var restart = false
            for await event in events {
                guard let self, let remote, remoteChats[id] === remote else { return }
                // Drain the failed run before starting another. A restored run never resends.
                if restart { continue }
                if case .failed(kind: .sessionNotFound, _) = event {
                    chats.update(id) {
                        $0.agentSessionID = nil
                        $0.sessionGrants.removeAll()
                    }
                    if resumedDraft != nil {
                        restart = true
                        continue
                    }
                }
                var delivered = event
                if let provider = session.provider.agentProvider {
                    delivered = event.advising(provider, on: saved.record.hostName, platform: remote.run.platform,
                                               command: Self.hostExecutable(provider, settings),
                                               profile: chatProfiles[saved.record.hostID]?.first { $0.name == account.profileName })
                }
                if case .modelsReported(let models) = event {
                    AgentModelStore.shared.update(models, for: session.provider,
                                                  scope: .host(saved.record.hostID, profile: account.profileName))
                }
                if case .rateLimitsReported(let snapshot) = event { AgentUsageStore.shared.record(snapshot, account: account) }
                if case .approvalRequested(var request) = event {
                    request.account = account
                    request.sessionID = chats.session(id)?.agentSessionID
                    delivered = .approvalRequested(request)
                    if let current = chats.session(id), current.accountBinding == account,
                       current.sessionGrants.contains(request.sessionGrantKey),
                       control.answer(request, .approveOnce, expectedAccount: account) {
                        chats.update(id) {
                            $0.messages.append(ChatMessage(role: .approval,
                                                           text: "Allowed for session \(request.toolName): \(request.summary)"))
                            $0.streamingMessageID = nil
                            $0.hostRun?.cursor = remote.takeCursor()
                        }
                        saveChats()
                        continue
                    }
                }
                chats.update(id) {
                    $0.hostRun?.cursor = remote.takeCursor()
                    $0.apply(delivered, isShown: area.shownEntries.contains(id))
                    if case .fileEdited(let edits) = delivered { for edit in edits { $0.hostEdits[edit.path] = Date() } }
                }
                switch delivered {
                case .approvalRequested, .approvalResolved, .userInputRequested, .userInputResolved,
                     .turnCompleted, .failed, .cancelled:
                    saveChats()
                default:
                    scheduleChatSave()
                }
            }
            guard let self, let remote, remoteChats[id] === remote else { return }
            remoteChats[id] = nil
            chatControls[id] = nil
            chats.update(id) { $0.hostRun = nil }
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
            loadChanges(of: saved.record, in: id)
            if let root = workspace?.root, let host = chatHost(session) {
                hostSync?.noteSaved(in: root, root: git?.root ?? root, savedPaths: [], on: host)
            }
            saveChats()
            // Chats already waiting to write go before this chat's own follow-ups.
            releaseChats()
            advanceChat(id)
        }
    }

    /// Adds the Changed files card for a finished turn, from the versions saved on its host. The next
    /// message doesn't wait for it.
    private func loadChanges(of record: HostTaskRecord, in id: String) {
        guard let hosts, let session = chats.session(id), let root = workspace?.root,
              let host = hosts.list.hosts.first(where: { $0.id == record.hostID }) else { return }
        let project = record.run.worktree.workspace
        let source = HostWorktreeSource(host: host, backend: hosts.backend) { project }
        let sessions = chats.sessions
        let ended = Date()
        loadingHostChanges.insert(id)
        Task { [weak self] in
            let card = await source.review(of: record, in: session, among: sessions, ended: ended)
            guard let self else { return }
            loadingHostChanges.remove(id)
            guard workspace?.root == root else { return }
            chats.update(id) { $0.addHostReview(card) }
            saveChats()
        }
    }

    /// Retrieve Changes for the host a chat runs on.
    func retrieveChanges(of session: ChatSession) {
        guard let root = workspace?.root, let hostSync, let host = chatHost(session) else { return }
        Task { await hostSync.retrieve(root, from: host) }
    }

    // MARK: Links

    struct HostFileQuestion: Equatable {
        let title: String
        let message: String
        let chat: String
        /// This iPad's copy, when it has one.
        let local: ChatFileLink?
        let canRetrieve: Bool
    }

    /// Opens this iPad's copy of a file a reply linked, and says so when that isn't the same file.
    /// False for web links.
    func openChatLink(_ url: URL, in id: String) -> Bool {
        guard let session = chats.session(id), let folder = session.place?.folder, let root = git?.root ?? workspace?.root else { return false }
        let host = session.place?.host.displayName ?? "the host"
        switch ChatFileLink.fromHost(url, folder: folder, root: root) {
        case nil: return false
        case .elsewhere(let path):
            message = "\(path) is outside the synced copy, so there’s no copy of it on this iPad. Open a terminal on \(host) to read it."
        case .local(let link, let path):
            let canRetrieve = chatHost(session) != nil && hostSync != nil
            if !FileManager.default.fileExists(atPath: link.fileURL.path) {
                hostFileQuestion = HostFileQuestion(title: "\(path) Isn’t on This iPad",
                    message: "It’s in the synced copy on \(host). Retrieve changed files to bring it here.",
                    chat: id, local: nil, canRetrieve: canRetrieve)
            } else if let hostID = session.place?.host.hostID,
                      hostSync?.record(root: root, host: hostID).mayDiffer(path, editedAt: session.hostChangeDate(of: path)) == true {
                hostFileQuestion = HostFileQuestion(title: "\(path) Is Different on \(host)",
                    message: "The file on \(host) was changed there. This iPad has its own version, and line numbers may not match.",
                    chat: id, local: link, canRetrieve: canRetrieve)
            } else {
                openFileLink(link, in: id)
            }
        }
        return true
    }

    func openFileLink(_ link: ChatFileLink, in id: String) {
        let inPopup = area.popup?.entry == id
        var isDirectory: ObjCBool = false
        FileManager.default.fileExists(atPath: link.fileURL.path, isDirectory: &isDirectory)
        if let line = link.line, !isDirectory.boolValue {
            openProblem(link.fileURL, line: line, column: link.column, inPopup: inPopup)
        } else {
            openFromView(entry(for: link.fileURL, isDirectory: isDirectory.boolValue), inPopup: inPopup)
        }
    }

    func markReviewed(_ review: UUID, in id: String) {
        chats.update(id) { $0.markReviewed(review) }
        saveChats()
    }

    func answer(_ id: String, _ request: AgentApprovalRequest, _ decision: AgentApprovalDecision) {
        let sent = decision == .approveForSession && !request.allowsSessionGrant ? .approveOnce : decision
        guard remoteChats[id]?.run.connection != nil, let control = chatControls[id],
              chats.session(id)?.isApprovalValid(request, for: control.account) == true,
              control.answer(request, sent, expectedAccount: control.account) else { return }
        chats.update(id) {
            if decision == .approveForSession, !request.allowsSessionGrant || request.kind == .command {
                $0.sessionGrants.insert(request.sessionGrantKey)
            }
            $0.apply(.approvalResolved(id: request.id))
            let verb = switch decision {
            case .approveOnce: "Allowed"
            case .approveForSession: "Allowed for session"
            case .deny, .cancel: "Denied"
            }
            $0.messages.append(ChatMessage(role: .approval, text: "\(verb) \(request.toolName): \(request.summary)"))
        }
        saveChats()
    }

    private func releaseChats() {
        let waiting = chats.active.filter { $0.writeWait != nil }.sorted { $0.writeWait!.since < $1.writeWait!.since }
        for session in waiting { advanceChat(session.id) }
    }

    private func returnQueue(_ id: String) {
        guard let session = chats.session(id) else { return }
        chatText[id] = draftText(session)
        chats.update(id) {
            $0.queue.removeAll()
            $0.writeWait = nil
            if !$0.messages.contains(where: { $0.role == .user }) { $0.place = nil }
        }
    }

    func stopChat(_ id: String) {
        if let remote = remoteChats[id] {
            Task { if let problem = await remote.run.stop() { message = problem } }
        } else if let task = chatStarts.removeValue(forKey: id) {
            task.cancel()
            chats.update(id, Self.takeBackStart)
        }
        returnQueue(id)
        saveChats(includeDrafts: true)
        releaseChats()
    }
}

/// Says when a file a reply linked isn't on this iPad, or is different here.
struct IPadHostFileModifier: ViewModifier {
    @EnvironmentObject private var model: IPadModel

    func body(content: Content) -> some View {
        content.alert(model.hostFileQuestion?.title ?? "",
                      isPresented: Binding(get: { model.hostFileQuestion != nil }, set: { if !$0 { model.hostFileQuestion = nil } }),
                      presenting: model.hostFileQuestion) { question in
            if let local = question.local {
                Button("Open This iPad’s Version") { model.openFileLink(local, in: question.chat) }
            }
            if question.canRetrieve, let chat = model.chats.session(question.chat) {
                Button("Retrieve Changed Files…") { model.retrieveChanges(of: chat) }
            }
            Button("Cancel", role: .cancel) {}
        } message: { Text($0.message) }
    }
}
#endif
