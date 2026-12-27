#if os(iOS)
import EditorCore
import PreHostClient
import PreHostUI
import PreWorkspaceUI
import SwiftUI

extension IPadModel {
    func newChat(provider: ChatProvider = .claude) {
        let chat = chats.add(provider: provider)
        open(chat.entry)
    }

    /// New Chat with File: the file's current text, unsaved edits included, is pinned to the chat.
    func newChat(with url: URL) {
        guard let path = relativePath(for: url) else { return }
        let edited = buffers[url]?.text
        Task {
            guard let text = await Task.detached(operation: { edited ?? (try? CoordinatedFiles.read(url).text) }).value else {
                message = "“\(url.lastPathComponent)” can’t be read as text."
                return
            }
            guard relativePath(for: url) == path else { return }
            let chat = chats.add(provider: .claude)
            let file = ChatAttachment(kind: .file, title: url.lastPathComponent, text: ChatAttachment.bounded(text), path: path)
            chats.update(chat.id) { $0.pinnedContext.append(PinnedChatContext(attachment: file, source: nil)) }
            open(chat.entry)
        }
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

    func chatModelScope(_ session: ChatSession) -> AgentModelCatalogScope {
        guard let host = chatHost(session) else { return .local }
        return .host(host.id, profile: chatProfileName(for: host))
    }

    func chatModel(_ session: ChatSession) -> (option: AgentModelOption, effort: String?) {
        let scope = chatModelScope(session)
        let model = AgentModelChoice.resolve(chat: session.model, setting: nil)
        let effort = AgentModelChoice.resolve(chat: session.effort, setting: nil)
        return (AgentModelChoice.option(for: model, in: AgentModelStore.shared.models(for: session.provider, scope: scope)), effort)
    }

    func refreshHostModels(for session: ChatSession, allProviders: Bool) {
        guard let host = chatHost(session), let hosts else { return }
        let providers: [ChatProvider] = allProviders ? [.claude, .codex, .antigravity] : [session.provider]
        let profile = chatProfileName(for: host)
        let workspaceID = workspace.flatMap { try? HostProjectIDs.identity(for: git?.root ?? $0.root) } ?? hosts.list.device
        AgentModelStore.shared.refreshHostCatalogs(
            providers: providers,
            hostID: host.id,
            profile: profile,
            openConnection: {
                try await hosts.backend.open(host, workspace: workspaceID, progress: { _ in })
            },
            executable: { Self.hostExecutable($0) }
        )
    }

    func sendChat(_ id: String) {
        guard let session = chats.session(id), let host = chatHost(session),
              let text = chatText[id], !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let draft = ChatDraft(text: text, attachments: session.pinnedContext.map(\.attachment), permission: session.permission)
        chatText[id] = ""
        chats.update(id) {
            if $0.place == nil { $0.place = ChatPlace(host: .remote(id: host.id, name: host.name)) }
            $0.finished = nil
            $0.queue.append(draft)
        }
        advanceChat(id)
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
                    model: AgentModelChoice.resolve(chat: session.model, setting: nil),
                    effort: AgentModelChoice.resolve(chat: session.effort, setting: nil))
                let turn = HostChatTurn(provider: provider, executable: Self.hostExecutable(provider), request: request, images: [],
                    skills: [], codexSandbox: .workspaceWrite, claudeInteractiveApprovals: true, planSession: nil)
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
    private static func hostExecutable(_ provider: AgentProvider) -> String {
        let name = provider.descriptor.defaultExecutableName ?? provider.rawValue
        // Test switch: never a real CLI.
        return UserDefaults.standard.bool(forKey: "PreAgentFixturesOnly") ? "fake-\(name)-server.sh" : name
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
                                               command: Self.hostExecutable(provider),
                                               profile: chatProfiles[saved.record.hostID]?.first { $0.name == account.profileName })
                }
                if case .modelsReported(let models) = event {
                    AgentModelStore.shared.update(models, for: session.provider,
                                                  scope: .host(saved.record.hostID, profile: account.profileName))
                }
                if case .approvalRequested(var request) = event {
                    request.account = account
                    request.sessionID = chats.session(id)?.agentSessionID
                    delivered = .approvalRequested(request)
                }
                chats.update(id) {
                    $0.hostRun?.cursor = remote.takeCursor()
                    $0.apply(delivered, isShown: area.shownEntries.contains(id))
                    if case .fileEdited(let edits) = delivered { for edit in edits { $0.hostEdits[edit.path] = Date() } }
                }
                if case .approvalRequested(let request) = delivered,
                   chats.session(id)?.sessionGrants.contains(request.sessionGrantKey) == true {
                    answer(id, request, .approveOnce)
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
            let verb = decision == .deny ? "Denied" : "Allowed"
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
#endif
