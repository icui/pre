import AppKit
import EditorCore
import PreHostUI
import PreWorkspaceUI
import SwiftUI

/// What the person is typing in one chat, with the context pills attached to it.
@MainActor
final class ChatComposer: ObservableObject {
    @Published var choosingContext = false
    @Published var choosingModel = false
    @Published var text = "" {
        didSet {
            if slashIndex != 0 && text != oldValue { slashIndex = 0 }
            if slashDismissed && (!slashLine.hasPrefix("/") || text.filter(\.isNewline) != oldValue.filter(\.isNewline)) {
                slashDismissed = false
            }
        }
    }
    @Published var slashIndex = 0
    @Published var slashDismissed = false

    var slashLine: Substring {
        let draft = text
        let start = draft.lastIndex(where: { $0.isNewline }).map { draft.index(after: $0) }
        return draft[(start ?? draft.startIndex)...]
    }
    @Published var attachments: [ChatAttachment] = []
    /// Bumped to move keyboard focus into the field.
    @Published var focusRequest = 0
    /// Scroll position, collapsed tool calls and Find in Chat for this chat.
    let navigator = ChatNavigator()
}

/// Chats in a window (PLAN step 17): starting, sending, streaming, stopping and finishing.
/// A writable turn's pre-run snapshot and the paths its agent reported editing.
struct RunStart {
    let snapshot: DirectComparison
    var reported: Set<String> = []
    /// Paths another chat's overlapping run reported editing; left out of this run's review
    /// unless this run reported them too.
    var reportedElsewhere: Set<String> = []
    /// Whether this run could change files as far as Pre knows: its permission edits without
    /// asking, or the person allowed something in it or for the session.
    var canWrite: Bool
    /// Files on the cards of overlapping runs that could change files and have ended.
    var changedElsewhere: Set<String> = []
}

/// Where an Allow for Session holds: a new agent session or another permission level ends it.
struct SessionGrantScope: Hashable {
    let agentSessionID: String?
    let permission: AgentPermissionLevel
}

extension WorkspaceWindowModel {
    /// The sidebar's chat rows: chats, led by the Chat entry while none is active (with a main folder, as Terminal).
    var chatSidebarEntries: [SmartEntry] {
        guard fixture == nil else { return [] }
        let working = Set(chatsWithBackgroundTasks.map(\.id))
        let rows = (mainFolder == nil ? chats.entries : chats.sidebarEntries).map { entry in
            var entry = entry
            if entry.badge == nil, working.contains(entry.id) { entry.badge = .backgroundWork }
            return entry
        }
        return mainFolder == nil ? rows : [planEntry] + rows
    }

    func chatComposer(for id: SmartEntry.ID) -> ChatComposer {
        if let composer = chatComposers[id] { return composer }
        let composer = ChatComposer()
        chatComposers[id] = composer
        return composer
    }

    func slashMatches(for chatID: SmartEntry.ID) -> [AgentSkill] {
        let composer = chatComposer(for: chatID)
        let line = composer.slashLine
        guard !composer.slashDismissed, line.first == "/" else { return [] }
        let query = line.dropFirst()
        guard !query.contains("/"), !query.contains(where: { $0.isWhitespace }) else { return [] }
        guard let session = chats.session(chatID) else { return [] }
        let pinned = Set(session.pinnedSkills.map { $0.lowercased() })
        return AgentSkill.matching(String(query),
                                   in: skillCatalog.skills(for: session.provider).filter { !pinned.contains($0.key) })
    }

    func chooseSlashSkill(_ skill: AgentSkill, in chatID: SmartEntry.ID) {
        let composer = chatComposer(for: chatID)
        composer.text = String(composer.text.dropLast(composer.slashLine.count))
        pinChatSkill(skill.name, to: chatID)
        composer.focusRequest += 1
    }

    var defaultChatProvider: ChatProvider {
        let preferred = ChatProvider(rawValue: settings.string(for: .agentDefaultProvider))
        guard let preferred, preferred.agentProvider != nil else { return .claude }
        return preferred
    }

    var configuredCodexSandbox: CodexSandboxMode {
        CodexSandboxMode(rawValue: settings.string(for: .agentCodexSandbox)) ?? .workspaceWrite
    }

    /// Configured default permission level (`agent.permissionLevel`), defaulting to Ask.
    var defaultPermissionLevel: AgentPermissionLevel {
        AgentPermissionLevel(rawValue: settings.string(for: .agentPermissionLevel)) ?? .ask
    }

    /// `pre-mcp` in propose mode for a CLI chat, so the agent can read the plan and propose changes.
    /// For chats on this Mac; one on a host gets `pre-server mcp` instead (`startHostTurn`).
    func planServer(for session: ChatSession) -> PlanMCPLaunch? {
        guard let agent = session.provider.agentProvider, let mainFolder,
              let executable = PlanMCPExecutable.url?.path else { return nil }
        return PlanMCPLaunch(executable: executable, workspace: mainFolder, chatID: session.id, agent: agent.rawValue)
    }

    /// The folder a chat on this Mac works in.
    func chatFolder(_ session: ChatSession) -> URL? {
        session.place?.folder.map { URL(filePath: $0, directoryHint: .isDirectory) } ?? mainFolder
    }

    /// Runs `provider` on this Mac in `folder`.
    func chatAdapter(for provider: ChatProvider, in folder: URL?) -> any ChatAdapter {
        let descriptor = provider.descriptor
        switch provider {
        case .fixture: return FixtureChatAdapter()
        case .codex:
            guard let folder else {
                return UnavailableChatAdapter(provider: .codex, message: descriptor.openFolderPrompt ?? "")
            }
            let spec = AgentLaunchSpec.codex(executable: agentExecutable(.codex),
                                             configProfile: settings.string(for: .agentCodexProfile),
                                             skillFolders: skillCatalog.hostRootFolders,
                                             profile: agentProfile)
            return CodexChatAdapter(connection: agentConnection(spec, in: folder),
                                    additionalDirectories: folders.references,
                                    sandbox: configuredCodexSandbox,
                                    model: modelSetting(.codex),
                                    effort: effortSetting(.codex),
                                    skillCatalog: skillCatalog)
        case .antigravity:
            guard let folder else {
                return UnavailableChatAdapter(provider: .antigravity, message: descriptor.openFolderPrompt ?? "")
            }
            let spec = AgentLaunchSpec.antigravity(executable: agentExecutable(.antigravity),
                                                   additionalDirectories: folders.references,
                                                   profile: agentProfile)
            return AntigravityChatAdapter(connection: agentConnection(spec, in: folder),
                                          model: modelSetting(.antigravity),
                                          effort: effortSetting(.antigravity),
                                          skillCatalog: skillCatalog)
        case .claude:
            guard let folder else {
                return UnavailableChatAdapter(provider: .claude, message: descriptor.openFolderPrompt ?? "")
            }
            let executable = agentExecutable(.claude)
            return ClaudeChatAdapter(executable: executable, workingDirectory: folder,
                                     additionalDirectories: folders.references,
                                     pluginDirectories: skillCatalog.claudePluginFolders,
                                     skillCatalog: skillCatalog,
                                     model: modelSetting(.claude),
                                     effort: effortSetting(.claude),
                                     interactiveApprovals: settings.bool(for: .agentClaudeInteractiveApprovals),
                                     environment: { await AppEnvironmentStore.shared.environment() },
                                     sessions: claudeSessions(executable: executable, in: folder))
        }
    }

    /// Idle timeout in seconds for a CLI provider (nil when set to 0 / Off).
    func agentIdleTimeout(for provider: AgentProvider) -> TimeInterval? {
        guard let key = provider.descriptor.idleTimeoutSettingKey else { return nil }
        let minutes = settings.int(for: key)
        return minutes > 0 ? TimeInterval(minutes) * 60 : nil
    }

    /// Auto-archive timeout in seconds for idle minimized chats (nil when Off).
    var chatAutoArchiveTimeout: TimeInterval? {
        (ChatAutoArchiveDelay(rawValue: settings.string(for: .agentAutoArchiveMinimizedChats)) ?? .off).timeInterval
    }

    /// Reconciles idle minimized chats against the auto-archive setting, moves any due chats
    /// to past chats, and schedules a single timer for the next upcoming deadline.
    func reconcileChatAutoArchive() {
        guard fixture == nil else {
            cancelChatAutoArchiveTimer()
            return
        }
        let shown = area.shownEntries
        let pinned = Set(sidebarPins.pinned)
        let candidates = chats.active.map { session in
            let hasDraft = chatComposers[session.id].map {
                !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !$0.attachments.isEmpty
            } ?? false
            let hasRunningReview = session.reviews.contains {
                reviewTasks[$0.id] != nil || $0.agentReview?.status == .running
            }
            let eligible = ChatAutoArchiveTracker.isEligible(
                session: session,
                isShown: shown.contains(session.id),
                isPinned: pinned.contains(session.id),
                hasDraft: hasDraft,
                hasBackgroundTasks: !backgroundTasks(session).isEmpty,
                hasRunningReview: hasRunningReview
            )
            return ChatAutoArchiveTracker.Candidate(id: session.id, isEligible: eligible)
        }

        let timeout = chatAutoArchiveTimeout
        let now = Date()
        let evaluation = chatAutoArchiveTracker.reconcile(
            candidates: candidates,
            timeout: timeout,
            now: now
        )

        for id in evaluation.dueIDs {
            finishChat(id)
        }

        cancelChatAutoArchiveTimer()
        if let nextFireDate = evaluation.nextFireDate, let timeout {
            let timer = Timer(fire: nextFireDate, interval: 0, repeats: false) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.reconcileChatAutoArchive()
                }
            }
            timer.tolerance = min(60, timeout * 0.05)
            RunLoop.main.add(timer, forMode: .common)
            chatAutoArchiveTimer = timer
        }
    }

    func cancelChatAutoArchiveTimer() {
        chatAutoArchiveTimer?.invalidate()
        chatAutoArchiveTimer = nil
    }

    /// The window's process for `spec`, replaced when the binary or main folder changes. The old
    /// one stops; chats resume by session ID in the new one. A change of skill folders or reference
    /// folders alone waits until no turn is running, so it doesn't cancel another chat's reply.
    func agentConnection<Client>(_ spec: AgentLaunchSpec, in folder: URL) -> AgentConnection<Client> {
        let timeout = agentIdleTimeout(for: spec.provider)
        if let existing = agentConnections[spec.provider] as? AgentConnection<Client>,
           existing.workingDirectory == folder,
           existing.spec == spec || (existing.hasTurns && existing.spec.ignoringDynamicFolders == spec.ignoringDynamicFolders) {
            existing.updateIdleTimeout(timeout)
            return existing
        }
        agentConnections[spec.provider]?.shutdown()
        let connection = AgentConnection<Client>(spec: spec, workingDirectory: folder,
                                                 environment: { await AppEnvironmentStore.shared.environment() },
                                                 idleTimeout: timeout)
        let account = activeAgentAccount(for: spec.provider)
        connection.onRateLimits = { snapshot in
            Task { @MainActor in
                AgentUsageStore.shared.record(snapshot, account: account)
            }
        }
        agentConnections[spec.provider] = connection
        return connection
    }

    /// Reads Codex 5-hour and weekly rate limits over the shared `codex app-server` process.
    func fetchCodexRateLimits() async -> AgentRateLimitSnapshot? {
        let folder = mainFolder ?? FileManager.default.homeDirectoryForCurrentUser
        let executable = agentExecutable(.codex)
        let profile = settings.string(for: .agentCodexProfile)
        let spec = AgentLaunchSpec.codex(
            executable: executable,
            configProfile: profile.isEmpty ? nil : profile,
            skillFolders: skillCatalog.hostRootFolders,
            profile: agentProfile
        )
        let connection: CodexAgentConnection = agentConnection(spec, in: folder)
        return await connection.fetchRateLimits(timeout: 10)
    }

    /// Asks the window's Codex process for the skills Codex loads itself (`skills/list`), once per
    /// workspace folder, or again with `force` (Settings › Skills › Reload).
    func loadCodexSkillsIfNeeded(force: Bool = false) {
        guard let folder = mainFolder else { return }
        if !force, codexSkillsFolder == folder, codexNativeSkills != nil || codexSkillsTask != nil { return }
        codexSkillsTask?.cancel()
        codexSkillsFolder = folder
        let profile = settings.string(for: .agentCodexProfile)
        let spec = AgentLaunchSpec.codex(executable: agentExecutable(.codex),
                                         configProfile: profile.isEmpty ? nil : profile,
                                         skillFolders: skillCatalog.hostRootFolders,
                                         profile: agentProfile)
        let connection: CodexAgentConnection = agentConnection(spec, in: folder)
        codexSkillsTask = Task { [weak self] in
            let skills = await connection.fetchSkills(timeout: 15)
            guard let self, !Task.isCancelled, self.codexSkillsFolder == folder else { return }
            self.codexSkillsTask = nil
            guard let skills else { return }
            self.codexNativeSkills = skills
            self.reloadSkills()
        }
    }

    /// The chat's pinned skill names its provider can use; skills only another CLI loads stay
    /// pinned (shown dimmed) but aren't sent.
    func sendableSkills(_ session: ChatSession) -> [String] {
        session.pinnedSkills.filter { name in
            skillCatalog.skill(named: name, for: session.provider)?.isAvailable(for: session.provider) ?? true
        }
    }

    /// Runs an active usage refresh when `AgentUsageRefreshPolicy` permits it.
    func refreshAgentUsage(for provider: ChatProvider, trigger: AgentUsageRefreshTrigger) {
        AgentUsageStore.shared.refreshIfNeeded(for: provider, trigger: trigger, using: self)
    }

    /// The window's Claude processes (one per chat), replaced when the binary or main folder changes.
    func claudeSessions(executable: String, in folder: URL) -> ClaudeSessionPool {
        let spec = AgentLaunchSpec.claude(executable: executable, profile: agentProfile)
        let timeout = agentIdleTimeout(for: .claude)
        if let existing = agentConnections[.claude] as? ClaudeSessionPool, existing.spec == spec, existing.workingDirectory == folder {
            existing.updateIdleTimeout(timeout)
            return existing
        }
        agentConnections[.claude]?.shutdown()
        let pool = ClaudeSessionPool(spec: spec, workingDirectory: folder,
                                     environment: { await AppEnvironmentStore.shared.environment() },
                                     idleTimeout: timeout)
        pool.onSelfStartedTurn = { [weak self] sessionID in
            Task { @MainActor in
                guard let self, let chat = self.chats.active.first(where: { $0.provider == .claude && $0.agentSessionID == sessionID })
                else { return }
                self.followSelfStartedTurn(chat.id)
            }
        }
        pool.onBackgroundTasksChanged = { [weak self, weak pool] sessionID in
            Task { @MainActor in
                let tasks = pool?.backgroundTasks(session: sessionID) ?? []
                self?.claudeBackgroundTasks[sessionID] = tasks.isEmpty ? nil : tasks
                self?.reconcileChatAutoArchive()
            }
        }
        agentConnections[.claude] = pool
        return pool
    }

    /// The model and effort the next message in a chat uses, as the picker shows them:
    /// the chat's choice, else the workspace setting, else the CLI default.
    func chatModel(_ session: ChatSession) -> (option: AgentModelOption, effort: String?) {
        guard session.provider.agentProvider != nil else {
            return (AgentModelStore.shared.models(for: session.provider).first ?? AgentModelOption(value: AgentModelOption.defaultValue,
                                                                                                    displayName: session.provider.shortName), nil)
        }
        let model = AgentModelChoice.resolve(chat: session.model, setting: modelSetting(session.provider))
        let effort = AgentModelChoice.resolve(chat: session.effort, setting: effortSetting(session.provider))
        return (AgentModelChoice.option(for: model, in: AgentModelStore.shared.models(for: session.provider)), effort)
    }

    /// Launched with `-PreAgentFixturesOnly YES` (scripts/open-fixture-app.sh), chats may run only
    /// fixture scripts (`fake-*` at an absolute path); any other agent binary resolves to a missing
    /// path, so an app check can't reach a real provider. Test switch, listed in docs/TEMPORARY.md.
    static func fixtureGuarded(_ executable: String) -> String {
        guard UserDefaults.standard.bool(forKey: "PreAgentFixturesOnly") else { return executable }
        let url = URL(filePath: executable)
        if executable.hasPrefix("/"), url.lastPathComponent.hasPrefix("fake-") { return executable }
        return "/fixture-mode-blocked/" + url.lastPathComponent
    }

    /// The workspace model setting for a CLI provider.
    func modelSetting(_ provider: ChatProvider) -> String? {
        provider.descriptor.modelSettingKey.map { settings.string(for: $0) }
    }

    /// The workspace reasoning effort setting for a CLI provider.
    func effortSetting(_ provider: ChatProvider) -> String? {
        provider.descriptor.effortSettingKey.map { settings.string(for: $0) }
    }

    /// The configured binary for a CLI provider, or its default executable name from PATH.
    func agentExecutable(_ provider: ChatProvider) -> String {
        let descriptor = provider.descriptor
        let binary = descriptor.binarySettingKey.map { settings.string(for: $0).trimmingCharacters(in: .whitespaces) } ?? ""
        let resolved = binary.isEmpty ? (descriptor.defaultExecutableName ?? provider.rawValue) : binary
        return Self.fixtureGuarded(resolved)
    }

    /// The agent profile for this window's main folder (Settings › Agents › Profiles), or nil for
    /// the CLIs' default accounts. Read from global settings only.
    var agentProfile: AgentProfile? {
        AgentProfile.profile(for: mainFolder, in: AgentProfile.list(settings.resolve(key: AgentProfile.settingKey)?.value))
    }

    /// The execution account binding for local Mac runs in this window, including the provider's
    /// resolved config folder so editing a profile's folder without renaming it still resets
    /// session IDs, session approval grants, and usage isolation.
    func activeAgentAccount(for provider: AgentProvider) -> AgentAccountBinding {
        let profile = agentProfile
        return .local(profile: profile?.name, configFolder: profile?.configFolder(for: provider))
    }

    func activeAgentAccount(for provider: ChatProvider) -> AgentAccountBinding {
        if let agent = provider.agentProvider { return activeAgentAccount(for: agent) }
        return .local(profile: agentProfile?.name)
    }

    /// Resolves the trusted execution account for `destination` (This Mac or a remote host)
    /// using this window's main folder, independent of temporary worktree directory names.
    func resolvedAgentAccount(for destination: TaskHost, provider: AgentProvider? = nil) -> ResolvedAgentAccount {
        let localProfiles = AgentProfile.list(settings.resolve(key: AgentProfile.settingKey)?.value)
        return AgentAccountResolver.resolve(
            destination: destination,
            sourceProject: mainFolder,
            provider: provider,
            localProfiles: localProfiles,
            hostBindings: HostAgentProfileStore.shared.bindings,
            trustedHostProfiles: HostAgentProfileStore.shared.profilesByHost
        )
    }

    /// The login-shell environment with `profile`'s variables for `provider` on top.
    func agentEnvironment(for provider: AgentProvider, profile: AgentProfile?) -> @Sendable () async -> [String: String] {
        let extra = profile?.environment(for: provider) ?? [:]
        return { await AppEnvironmentStore.shared.environment().merging(extra) { $1 } }
    }

    /// Signed out: runs `claude auth login` in a Pre terminal, under this window's profile.
    func signInToChatProvider(_ provider: ChatProvider) {
        guard let agent = provider.agentProvider else { return }
        let profile = agentProfile
        var arguments = Array(agent.signInCommand.dropFirst())
        if let extra = profile?.arguments(for: agent), !extra.isEmpty {
            // Global flags go after the subcommand for agy (`agy acp --gemini-dir … --login`).
            arguments.insert(contentsOf: extra, at: min(1, arguments.count))
        }
        runInTerminal(executable: agentExecutable(provider), arguments: arguments,
                      environmentAdditions: profile?.environment(for: agent) ?? [:])
    }

    /// Workspace › New Chat (⌘K): opens a chat, auto-attaching only explicit focus context (active selection,
    /// or focused Find/Problems). Other open panes appear as dashed opt-in suggestions.
    /// `prompt` fills the composer; `send` sends it straight away.
    func newChat(prompt: String = "", attachments: [ChatAttachment]? = nil, permission: AgentPermissionLevel? = nil,
                 skills: [String] = [], stepID: String? = nil, send: Bool = false,
                 splitting edge: MainAreaLayout.Edge? = nil, asPopup: Bool? = nil,
                 provider chosenProvider: ChatProvider? = nil, model: String? = nil, effort: String? = nil) {
        let provider = chosenProvider ?? defaultChatProvider
        let chosenPermission = permission ?? defaultPermissionLevel
        let session = chats.add(provider: provider, permission: chosenPermission, pinnedSkills: skills, stepID: stepID)
        if model != nil || effort != nil { chats.update(session.id) { $0.model = model; $0.effort = effort } }
        let composer = chatComposer(for: session.id)
        composer.text = prompt
        let explicitContext = (attachments == nil && !send) ? explicitNewChatContext() : nil
        for attachment in attachments ?? [] { pinChatContext(attachment, to: session.id) }
        showSession(session.entry, launcher: SmartEntry.chatLauncherID, splitting: edge, asPopup: asPopup)
        if let explicitContext {
            composer.attachments.append(explicitContext)
        }
        if send { sendChat(session.id) } else { composer.focusRequest += 1 }
    }

    /// Context auto-attached on ⌘K: an active text selection (editor, terminal, or build),
    /// or the focused Find results / Problems list. Open panes without a selection stay opt-in suggestions.
    func explicitNewChatContext() -> ChatAttachment? {
        guard let active = area.activeEntry.flatMap(entry(id:)) else { return nil }
        switch active.kind {
        case .file: return activeEditorContext(wholeFileWithoutSelection: false)
        case .terminal, .build: return outputSelectionChatContext(active)
        case .find: return findChatContext()
        case .problems: return problemsChatContext()
        default: return nil
        }
    }

    /// The current Find in Files results (matched lines only), or nil with none.
    func findChatContext() -> ChatAttachment? {
        let state = findViewState
        guard !state.results.isEmpty else { return nil }
        return .findResults(state.currentQuery, results: state.results, wasTruncated: state.summary?.wasTruncated == true)
    }

    /// The window's Problems, or nil with none.
    func problemsChatContext() -> ChatAttachment? {
        guard problemCount > 0 else { return nil }
        return .problems(problems.all, configurationErrors: configurationProblems)
    }

    /// The focused editor's selection, or its whole file when nothing is selected.
    func activeEditorContext(wholeFileWithoutSelection: Bool = true) -> ChatAttachment? {
        guard let buffer = activeEditorBuffer else { return nil }
        return editorContext(buffer, wholeFileWithoutSelection: wholeFileWithoutSelection)
    }

    func editorContext(_ buffer: FileBuffer, wholeFileWithoutSelection: Bool = true) -> ChatAttachment? {
        guard buffer.failure == nil else { return nil }
        if let selection = editorSelection(in: buffer) { return selection }
        guard wholeFileWithoutSelection else { return nil }
        let path = buffer.isUntitled ? buffer.displayName : chatPath(for: buffer.url)
        return .file(buffer.storage.string, path: path)
    }

    func editorSelection(in buffer: FileBuffer, includeText: Bool = true) -> ChatAttachment? {
        let text = buffer.storage.mutableString
        guard let range = buffer.textView?.selectedRange(), range.length > 0,
              NSMaxRange(range) <= text.length else { return nil }
        let first = buffer.lineIndex.lineAndColumn(at: range.location).line
        let last = buffer.lineIndex.lineAndColumn(at: NSMaxRange(range) - 1).line
        let path = buffer.isUntitled ? buffer.displayName : chatPath(for: buffer.url)
        return .selection(includeText ? text.substring(with: range) : "",
                          path: path, firstLine: first, lastLine: last)
    }

    /// A path relative to the main folder when the file is inside it.
    func chatPath(for url: URL) -> String {
        let file = FileNode.canonical(url).path
        if let main = mainFolder.map({ FileNode.canonical($0).path + "/" }), file.hasPrefix(main) {
            return String(file.dropFirst(main.count))
        }
        return file
    }

    func isImageChatFile(_ url: URL) -> Bool {
        FilePreviewCatalog.builtIn.descriptor(for: url)?.id == "image"
    }

    func imageChatContext(_ url: URL) -> ChatAttachment? {
        guard let main = mainFolder,
              let data = try? Data(contentsOf: url),
              let attachment = try? ChatImages.save(data, title: url.lastPathComponent, main: main,
                                                    keepOutOfGit: keepsDotPreOutOfGit) else { return nil }
        return attachment
    }

    func fileChatContext(_ url: URL) -> ChatAttachment? {
        let path = chatPath(for: url)
        let canonical = FileNode.canonical(url)
        if let buffer = openBuffers.first(where: { !$0.isUntitled && $0.url == canonical && $0.failure == nil }) {
            return .file(buffer.storage.string, path: path)
        }
        if isImageChatFile(canonical) {
            if let attachment = imageChatContext(canonical) {
                return attachment
            }
            let alert = NSAlert()
            alert.messageText = "Couldn’t attach " + url.lastPathComponent
            alert.informativeText = mainFolder == nil
                ? "Open a folder before attaching images to a chat."
                : "Pre couldn’t read this file as an image."
            if let window { alert.beginSheetModal(for: window) }
            return nil
        }
        switch DiskSync.read(url) {
        case .text(let file):
            return .file(file.text, path: path)
        case .unreadable:
            // Not text (a PDF, an archive…): attach the path so the agent reads it with its own tools.
            return .file("", path: path)
        case .missing:
            let alert = NSAlert()
            alert.messageText = "Couldn’t attach " + url.lastPathComponent
            alert.informativeText = "Pre couldn’t read this file."
            if let window { alert.beginSheetModal(for: window) }
            return nil
        }
    }

    func newChat(with url: URL) {
        if let attachment = fileChatContext(url) { newChat(attachments: [attachment]) }
    }

    /// Where Add to Chat goes. Chats shown in the main area come first: one goes straight in,
    /// several offer a choice. With none shown, a chat in the background is never picked silently:
    /// choose one of the active chats or a new chat. Without any active chat, a new draft opens.
    var addToChatTarget: AddToChatTarget {
        let active = chats.active
        let shownIDs = area.shownEntries
        let shown = active.filter { shownIDs.contains($0.id) }
        if shown.count == 1 { return .chat(shown[0].id) }
        if shown.count > 1 { return .choose(shown, offerNew: false) }
        return active.isEmpty ? .chat(nil) : .choose(active, offerNew: true)
    }

    func addChatContext(_ attachment: ChatAttachment, to id: SmartEntry.ID?) {
        guard let id, let session = chats.session(id) else {
            newChat(attachments: [attachment])
            return
        }
        pinChatContext(attachment, to: id)
        let composer = chatComposer(for: id)
        sidebarClose.unhide(id)
        if area.activeEntry != id { openFromView(session.entry) }
        composer.focusRequest += 1
    }

    func pinChatContext(_ attachment: ChatAttachment, to id: SmartEntry.ID, source: SmartEntry.ID? = nil) {
        func matches(_ other: ChatAttachment) -> Bool {
            other.id == attachment.id || (other.kind == attachment.kind && other.path == attachment.path
                && other.title == attachment.title && other.text == attachment.text)
        }
        chats.update(id) { session in
            guard !session.pinnedContext.contains(where: { matches($0.attachment) }) else { return }
            session.pinnedContext.append(PinnedChatContext(attachment: attachment, source: source))
        }
        chatComposer(for: id).attachments.removeAll(where: matches)
    }

    func pinChatSkill(_ name: String, to id: SmartEntry.ID) {
        chats.update(id) { $0.pinSkill(name) }
    }

    func unpinChatSkill(_ name: String, from id: SmartEntry.ID) {
        chats.update(id) { $0.unpinSkill(name) }
    }

    /// The step a finished turn of a step-linked CLI chat could mark done, while nothing from
    /// that chat waits for an answer (step 19h's quiet post-turn action).
    func stepToMarkDone(in session: ChatSession) -> PlanStep? {
        guard let stepID = session.stepID, !session.isRunning, session.queue.isEmpty, session.provider.agentProvider != nil,
              session.messages.last(where: { $0.role.isConversation })?.role == .assistant,
              let step = projectPlan?.step(id: stepID), step.status != .done,
              pendingPlanProposals(chatID: session.id).isEmpty else { return nil }
        return step
    }

    /// Asks the chat's agent to propose, through `pre-mcp`, marking its step done with a log entry.
    func askAgentToProposeStepDone(_ id: SmartEntry.ID) {
        guard PlanMCPExecutable.url != nil, let session = chats.session(id), let step = stepToMarkDone(in: session) else { return }
        let text = """
            If step \(step.id) is finished, use the plan_submit tool to propose marking it done \
            (setStepStatus with status done) and a log entry (addLogEntry with stepIDs ["\(step.id)"]) \
            saying what changed, how it was verified, and anything a person still needs to check. \
            If it isn't finished, say what's left instead. Make no other changes.
            """
        startChatTurn(id, ChatDraft(
            text: text,
            displayText: "Asked to check step \(step.id) and propose",
            permission: session.permission,
            skills: sendableSkills(session)
        ))
    }

    /// Sends the composer's text, or queues it while a turn runs.
    func sendChat(_ id: SmartEntry.ID, stopBackgroundWork: Bool = false) {
        let composer = chatComposer(for: id)
        let text = composer.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let session = chats.session(id),
              !text.isEmpty || (session.pinnedContext.map(\.attachment) + composer.attachments).contains(where: { $0.kind == .image })
        else { return }
        guard chatPlaceProblem(session) == nil else { return NSSound.beep() }
        let attached = session.pinnedContext.map(\.attachment) + composer.attachments
        let draft = ChatDraft(text: text, attachments: attached,
                              permission: session.permission, skills: sendableSkills(session))
        guard stopBackgroundWork || !asksBeforeSending(draft, in: session) else { return }
        composer.text = ""
        composer.attachments = []
        if session.writeWait != nil {
            // Held until another chat's writing run ends; this goes after the held message.
            chats.update(id) { $0.queue.append(draft) }
        } else if let running = chats.session(id), running.isRunning {
            // A turn that takes messages mid-reply gets it now unless permissions, pinned skills
            // or the account changed or earlier follow-ups are already queued; otherwise it waits in the queue.
            if let remote = remoteChats[id], willSteerChat(running) {
                steerHostChat(id, draft, into: remote)
            } else if running.queue.isEmpty,
               chatControls[id]?.permission == draft.permission,
               chatControls[id]?.skills == draft.skills,
               chatControls[id]?.account.isSameAccount(as: chatAccount(running)) == true,
               chatControls[id]?.steer(draft) == true {
                chats.update(id) { $0.steer(draft) }
            } else {
                chats.update(id) { $0.send(draft) }
            }
        } else {
            startChatTurn(id, draft)
        }
    }

    /// Asks when sending would restart Claude and so end the chat's background work (for example
    /// after switching to Full Access). True when it asked; Send and Stop Work then sends.
    private func asksBeforeSending(_ draft: ChatDraft, in session: ChatSession) -> Bool {
        guard !backgroundTasks(session).isEmpty, let adapter = chatAdapter(for: session.provider, in: chatFolder(session)) as? ClaudeChatAdapter,
              adapter.needsRelaunch(ChatTurnRequest(history: [], message: draft, permission: draft.permission,
                                                    resumeSessionID: session.agentSessionID, model: session.model,
                                                    effort: session.effort, planServer: planServer(for: session)))
        else { return false }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Stop the background work in “\(session.title)”?"
        alert.informativeText = "Claude has to restart to use this chat’s new settings, which stops this work:\n"
            + Self.taskList(backgroundTasks(session))
        alert.addButton(withTitle: "Send and Stop Work").hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
        let id = session.id
        if let window {
            alert.beginSheetModal(for: window) { [weak self] in
                if $0 == .alertFirstButtonReturn { self?.sendChat(id, stopBackgroundWork: true) }
            }
        } else if alert.runModal() == .alertFirstButtonReturn {
            return false
        }
        return true
    }

    /// Background work as bullets, for an alert.
    private static func taskList(_ tasks: [String]) -> String {
        tasks.prefix(5).map { "• \(ChatSession.title(for: $0, limit: 80))" }.joined(separator: "\n")
            + (tasks.count > 5 ? "\n…and \(tasks.count - 5) more" : "")
    }

    /// Whether sending a message right now steers the running turn instead of queueing it.
    func willSteerChat(_ session: ChatSession) -> Bool {
        session.isRunning
            && session.queue.isEmpty
            && session.provider.agentProvider?.supportsSteering == true
            && chatControls[session.id]?.permission == session.permission
            && chatControls[session.id]?.skills == sendableSkills(session)
            && chatControls[session.id]?.account.isSameAccount(as: chatAccount(session)) == true
            && (session.hostRun == nil || remoteChats[session.id]?.run.connection != nil)
    }

    /// Whether any chat in this workspace is currently running a turn that can edit files without asking.
    var hasRunningWriteChat: Bool {
        chats.sessions.contains { session in
            session.isRunning && chatControls[session.id]?.permission.writesWithoutAsking == true
        }
    }

    /// The other chat whose running turn edits `place`'s files without asking, if any.
    private func writeHolder(excluding id: SmartEntry.ID, in place: ChatPlace) -> ChatSession? {
        chats.sessions.first { other in
            other.id != id && other.isRunning && chatControls[other.id]?.permission.writesWithoutAsking == true
                && other.place?.sharesFiles(with: place) == true
        }
    }

    /// Starts the longest-waiting held writing run in each folder no other chat is writing in, and
    /// points the rest at whichever chat now holds theirs. Runs whenever a turn ends.
    func startWaitingWrites() {
        let waiting = chats.sessions.filter { $0.writeWait != nil && !$0.isRunning }
            .sorted { $0.writeWait!.since < $1.writeWait!.since }
        for session in waiting {
            if let holder = writeHolder(excluding: session.id, in: chatPlace(session)) {
                chats.update(session.id) {
                    $0.writeWait?.holderID = holder.id
                    $0.writeWait?.holderTitle = holder.title
                }
            } else {
                startHeldWrite(session.id)
            }
        }
    }

    /// Sends a held message now, without waiting for the other chat (Send Now).
    func startHeldWrite(_ id: SmartEntry.ID) {
        guard let next = dequeueChatDraft(id, releasingWait: true) else { return }
        startChatTurn(id, next, waitForWrites: false)
    }

    private func dequeueChatDraft(_ id: SmartEntry.ID, releasingWait: Bool = false) -> ChatDraft? {
        // Avoid publishing a change at the end of every turn with no follow-up.
        guard chats.session(id)?.queue.isEmpty == false else { return nil }
        var next: ChatDraft?
        chats.update(id) { next = $0.dequeue(releasingWait: releasingWait) }
        return next
    }

    /// Shows the turn Claude started by itself in an idle chat (a background command finished) as
    /// a new reply. In a running chat, it's picked up when the reply ends or by the next message.
    private func followSelfStartedTurn(_ id: SmartEntry.ID) {
        guard let session = chats.session(id), !session.isFinished, !session.isRunning, chatTasks[id] == nil,
              session.queue.isEmpty || session.writeWait != nil,
              let sessionID = session.agentSessionID,
              let pool = agentConnections[.claude] as? ClaudeSessionPool, pool.hasUnclaimedTurn(session: sessionID) else { return }
        // Claude runs it with the last message's permission, whatever the composer shows now.
        let last = session.messages.last { $0.role == .user }
        startChatTurn(id, ChatDraft(text: "", permission: last?.permission ?? session.permission, skills: last?.skills ?? []),
                      waitForWrites: false, selfStarted: sessionID)
    }

    /// `selfStarted` is the session of a turn Claude started by itself: no message is sent.
    func startChatTurn(_ id: SmartEntry.ID, _ draft: ChatDraft, retryHistory: [ChatMessage]? = nil,
                               waitForWrites: Bool = true, selfStarted: String? = nil) {
        guard let session = chats.session(id) else { return }
        let place = chatPlace(session)
        // One run that edits without asking per folder (step 20e): a second waits, with its reason.
        if waitForWrites, retryHistory == nil, draft.permission.writesWithoutAsking,
           let holder = writeHolder(excluding: id, in: place) {
            chats.update(id) {
                if $0.messages.isEmpty, $0.queue.isEmpty { $0.title = ChatSession.title(for: draft.visibleText) }
                $0.finished = nil
                $0.place = place
                $0.queue.insert(draft, at: 0)
                $0.writeWait = ChatWriteWait(holderID: holder.id, holderTitle: holder.title)
            }
            return
        }
        if place.host != .thisMac { return startHostTurn(id, draft, on: place.host, retryHistory: retryHistory) }
        chats.update(id) { $0.place = place }
        let help = helpSelector.passage(for: draft.text)
        let account = activeAgentAccount(for: session.provider)
        if let bound = session.accountBinding, !bound.isSameAccount(as: account) {
            closeAgentSession(for: session)
        }
        var profileChanged = false
        chats.update(id) { profileChanged = $0.prepareForTurn(under: account) }
        let updatedSession = chats.session(id) ?? session
        let history = retryHistory ?? updatedSession.messages
        if selfStarted != nil {
            chats.update(id) {
                $0.streamingMessageID = nil
                $0.run.apply(.turnStarted(turnID: nil))
            }
        } else if retryHistory == nil {
            chats.update(id) { $0.send(draft, helpTopic: help.map { "\($0.topicTitle) › \($0.heading)" }) }
        } else {
            chats.update(id) {
                $0.run.isRunning = true
                $0.run.lastFailure = nil
            }
        }
        if draft.permission.writesWithoutAsking {
            pendingAutoCommitMessageAfterAgentEdit = false
            cancelAutoCommitMessageGeneration()
        }
        if selfStarted == nil { sidebarActivity.record(id) }
        let adapter = chatAdapter(for: updatedSession.provider, in: chatFolder(updatedSession))
        let sandbox = (adapter as? CodexChatAdapter)?.sandbox(for: draft.permission)
        let resumeID = (retryHistory == nil && !profileChanged) ? updatedSession.agentSessionID : nil
        let pinnedSkills = skillCatalog.pinned(named: draft.skills, for: updatedSession.provider)
        var request = ChatTurnRequest(history: history, message: draft, help: help,
                                      permission: draft.permission,
                                      pinnedSkills: pinnedSkills,
                                      resumeSessionID: resumeID, model: updatedSession.model, effort: updatedSession.effort,
                                      planServer: planServer(for: updatedSession))
        let provider = updatedSession.provider
        let turnStartedAt = Date()
        let control = ChatTurnControl(permission: draft.permission, skills: draft.skills, account: account)
        chatControls[id] = control
        chatVoice.handleTurnStarted(for: id)
        let selfStartedStream = selfStarted.flatMap { (adapter as? ClaudeChatAdapter)?.selfStartedStream(session: $0, control: control) }
        // Every turn snapshots the folder before the prompt goes out (step 20b); even Plan can
        // write once you click Allow. A turn that changes nothing adds no review card.
        let snapshotRoot = chatFolder(updatedSession)
        chatTasks[id] = Task { [weak self] in
            if let root = snapshotRoot, let self, self.runStarts[id] == nil {
                let start = await DirectComparison.begin(root: root)
                guard !Task.isCancelled else { return }
                self.runStarts[id] = RunStart(
                    snapshot: start,
                    canWrite: draft.permission.writesWithoutAsking || self.sessionGrantScopes.contains(
                        SessionGrantScope(agentSessionID: updatedSession.agentSessionID, permission: draft.permission)))
            }
            // A pinned Codex skill resolves only once Codex has listed its skills (for example the
            // first message after reopening the workspace), so wait for that list before sending.
            if provider == .codex, let self, pinnedSkills.count < draft.skills.count {
                self.loadCodexSkillsIfNeeded()
                if let pending = self.codexSkillsTask { await pending.value }
                guard !Task.isCancelled else { return }
                request.pinnedSkills = self.skillCatalog.pinned(named: draft.skills, for: provider)
                let found = Set((request.pinnedSkills ?? []).map(\.key))
                let missing = draft.skills.filter { !found.contains($0.lowercased()) }
                if !missing.isEmpty {
                    self.chats.update(id) {
                        $0.messages.append(ChatMessage(role: .notice, text: "Couldn’t load skill \(missing.joined(separator: ", ")); sent without it."))
                    }
                }
            }
            let stream = selfStartedStream ?? adapter.stream(request, control: control)
            let end = await self?.followChatTurn(id, stream, control: control, sandbox: sandbox, startsOver: resumeID != nil && retryHistory == nil)
            guard let self, let end, !Task.isCancelled else { return }
            if end == .sessionMissing {
                self.startChatTurnOver(id, draft, history: history)
            } else {
                await self.chatTurnEnded(id, provider: provider, account: account, startedAt: turnStartedAt)
            }
        }
    }

    enum ChatTurnEnd { case ended, sessionMissing }

    /// Shows a turn's events until it ends. With `startsOver`, a resumed session its CLI no longer
    /// has ends with `sessionMissing` instead of a failure.
    func followChatTurn(_ id: SmartEntry.ID, _ stream: AsyncStream<AgentEvent>, control: ChatTurnControl, sandbox: CodexSandboxMode?,
                        startsOver: Bool, remote: RemoteChat? = nil) async -> ChatTurnEnd {
        guard let provider = chats.session(id)?.provider else { return .ended }
        let account = control.account
        var isMissing = false
        for await event in stream {
            guard !Task.isCancelled else { return .ended }
            let cursor = remote?.takeCursor()
            // The host's run ends by itself; what else it says doesn't matter.
            if isMissing { continue }
            if case .failed(kind: .sessionNotFound, _) = event, startsOver {
                isMissing = true
                if remote == nil { break }
                continue
            }
            // Another computer's CLI may offer other models than the one here.
            if remote == nil, case let .modelsReported(models) = event { AgentModelStore.shared.update(models, for: provider) }
            if case let .rateLimitsReported(snapshot) = event { AgentUsageStore.shared.record(snapshot, account: account) }
            if case let .fileEdited(edits) = event { runStarts[id]?.reported.formUnion(edits.map(\.path)) }
            var deliveredEvent = remote == nil ? event : hostFailure(event, in: id)
            if case var .approvalRequested(approval) = event {
                approval.account = account
                approval.sessionID = chats.session(id)?.agentSessionID
                deliveredEvent = .approvalRequested(approval)
                if let session = chats.session(id),
                   session.accountBinding == account,
                   session.sessionGrants.contains(approval.sessionGrantKey),
                   control.answer(approval, .approveOnce, expectedAccount: account) {
                    runStarts[id]?.canWrite = true
                    chats.update(id) {
                        $0.messages.append(ChatMessage(role: .notice,
                            text: "Allowed for session \(approval.toolName): \(approval.summary)"))
                        $0.streamingMessageID = nil
                        if let cursor { $0.hostRun?.cursor = cursor }
                    }
                    continue
                }
            }
            chats.update(id) {
                if case .sessionStarted = deliveredEvent { $0.codexSandbox = sandbox }
                $0.apply(deliveredEvent, isShown: area.shownEntries.contains(id))
                if remote != nil, case let .fileEdited(edits) = event { for edit in edits { $0.hostEdits[edit.path] = Date() } }
                if let cursor { $0.hostRun?.cursor = cursor }
            }
            chatVoice.handleChatEvent(deliveredEvent, for: id, providerName: provider.displayName)
        }
        guard !Task.isCancelled else { return .ended }
        chatTasks[id] = nil
        if chatControls[id] === control { chatControls[id] = nil }
        return isMissing ? .sessionMissing : .ended
    }

    /// The CLI no longer has the chat's session: sends the same message in a new one, with recent history.
    func startChatTurnOver(_ id: SmartEntry.ID, _ draft: ChatDraft, history: [ChatMessage]) {
        if let current = chats.session(id) { closeAgentSession(for: current) }
        chats.update(id) {
            $0.agentSessionID = nil
            $0.messages.append(ChatMessage(role: .notice,
                text: "Previous session wasn’t found; starting a new session with recent chat history."))
        }
        startChatTurn(id, draft, retryHistory: history)
    }

    /// Finishes a turn whose stream ended, then starts whatever waited for it.
    func chatTurnEnded(_ id: SmartEntry.ID, provider: ChatProvider, account: AgentAccountBinding, startedAt: Date) async {
        if chats.session(id)?.isRunning == true {
            // The stream ended without saying how; treat it as finished.
            let shown = area.shownEntries.contains(id)
            chats.update(id) { $0.apply(.turnCompleted(summary: nil, usage: nil), isShown: shown) }
        }
        // Compare before the next queued message runs, so its edits aren't counted here.
        let edited = await finishRun(id)
        nameChatAfterFirstTurn(id)
        chatVoice.handleTurnFinished(for: id)
        if !account.isRemote {
            let receivedUsage = AgentUsageStore.shared.receivedUpdate(for: provider, account: account, since: startedAt)
            refreshAgentUsage(for: provider, trigger: .turnFinished(receivedUsageDuringTurn: receivedUsage))
        }
        // Chats already waiting to write go before this chat's own follow-ups.
        startWaitingWrites()
        if let next = dequeueChatDraft(id) {
            startChatTurn(id, next)
        } else {
            followSelfStartedTurn(id)
        }
        if edited {
            scheduleAutoCommitMessageAfterAgentEdit()
        }
    }

    /// Once a chat's first turn ends, asks AFM for a short title in place of the first-line one.
    /// Never waits: the first-line title stays until AFM answers, and a chat whose title changed
    /// in the meantime keeps it. The new title waits while the sidebar is held.
    func nameChatAfterFirstTurn(_ id: SmartEntry.ID) {
        guard settings.bool(for: .intelligenceEnabled), intelligenceAvailability.isAvailable,
              let request = chats.session(id)?.titleRequest else { return }
        let provider = intelligenceProvider
        Task { [weak self] in
            let title = await Task.detached(priority: .utility) { await provider.generateChatTitle(request) }.value
            guard let self, let title, self.chats.session(id)?.hasFirstLineTitle == true else { return }
            if self.heldSidebarOrder != nil {
                self.pendingChatTitles[id] = title
            } else {
                self.chats.update(id) { $0.title = title }
            }
        }
    }

    func applyPendingChatTitles() {
        let pending = pendingChatTitles
        pendingChatTitles = [:]
        for (id, title) in pending where chats.session(id)?.hasFirstLineTitle == true {
            chats.update(id) { $0.title = title }
        }
    }

    /// Compares the folder with the turn's pre-run snapshot and adds the changed files to the
    /// chat for review. Runs when a turn ends, fails or is stopped. Returns whether the turn edited files.
    /// Leaves out changes this run didn't report when another overlapping run reported them, or when
    /// this run couldn't write and they're on the card of an overlapping run that could.
    @discardableResult
    func finishRun(_ id: SmartEntry.ID) async -> Bool {
        guard let start = runStarts.removeValue(forKey: id) else { return false }
        let canWrite = start.canWrite || !start.reported.isEmpty
        for other in runStarts.keys { runStarts[other]?.reportedElsewhere.formUnion(start.reported) }
        // Runs that overlap this one; a chat can start another run while this one is compared.
        let overlapping = runStarts.mapValues(\.snapshot)
        // Look at the other runs' edits before and after comparing: one can end meanwhile.
        var elsewhere = runStarts.values.reduce(start.reportedElsewhere) { $0.union($1.reported) }
        let review = await start.snapshot.review(reported: start.reported)
        if !canWrite, review.changes.contains(where: { !$0.isReported }) {
            elsewhere.formUnion(start.changedElsewhere)
            // A file changed before the other run began isn't in its comparison, so it stays here.
            for writer in runStarts.values where writer.canWrite || !writer.reported.isEmpty {
                elsewhere.formUnion(await writer.snapshot.review().changes.map(\.path))
            }
        }
        elsewhere = runStarts.values.reduce(elsewhere) { $0.union($1.reported) }
        let changes = review.changes.filter { $0.isReported || !elsewhere.contains($0.path) }
        if canWrite {
            for (other, snapshot) in overlapping where runStarts[other]?.snapshot === snapshot {
                runStarts[other]?.changedElsewhere.formUnion(changes.map(\.path))
            }
        }
        chats.update(id) { $0.addReview(changes: changes, isTruncated: review.isTruncated, changesUnavailable: review.changesUnavailable) }
        return !changes.isEmpty
    }

    /// Opens a changed passage in its file, recording where you were so Back (⌃⌘←) returns there.
    func openRunChange(_ path: String, line: Int, placement: LinkPlacement = .popup) {
        guard let mainFolder else { return }
        openProblemLocation(mainFolder.appending(path: path, directoryHint: .notDirectory), line: line, placement: placement)
    }

    /// Resolves a `run-diff/` smart entry ID if its chat, review, and changed file still exist.
    func runDiffEntry(_ id: SmartEntry.ID) -> SmartEntry? {
        guard let ref = SmartEntry.parseRunDiff(id),
              let review = chats.session(ref.chatID)?.reviews.first(where: { $0.id == ref.reviewID }),
              review.changes.contains(where: { $0.path == ref.path }) else { return nil }
        return SmartEntry.runDiff(chatID: ref.chatID, reviewID: ref.reviewID, path: ref.path)
    }

    /// Switches an open run-change diff popup or pane to another file in the same run in place.
    func showRunChangeDiff(replacing currentID: SmartEntry.ID, with next: SmartEntry) {
        if area.popup?.entry == currentID {
            area.replaceTopPopup(next)
            renamePopupEntry(currentID, next)
            syncSelection()
        } else if let pane = area.layout.pane(containing: currentID) {
            if let existing = area.layout.pane(containing: next.id) {
                area.focus(existing)
            } else {
                area.open(next, at: .replace(pane))
            }
            syncSelection()
            saveArea()
        } else {
            openLink(next)
        }
    }

    /// Plans reverting some of a run's files against the folder as it is now (step 20c). A file
    /// with unsaved edits in Pre is left out, so the revert can't race the editor's text.
    func planRevert(_ review: RunReview, paths: Set<String>) -> [RunRevertPlan] {
        guard let mainFolder else { return [] }
        return review.changes.filter { paths.contains($0.path) }.map { change in
            let url = mainFolder.appending(path: change.path, directoryHint: .notDirectory)
            if let buffer = loadedBuffer(for: url), buffer.isDirty, buffer.diskState != .deleted {
                return RunRevertPlan(path: change.path,
                                     unavailable: "It has unsaved changes in Pre. Save or discard them, then revert again.")
            }
            return .make(for: change, root: mainFolder)
        }
    }

    /// Writes the planned reverts with the chosen side per overlap, marks the files reverted on
    /// the card and notes the result in the chat. Open editors reload through disk sync.
    func applyRevert(_ plans: [RunRevertPlan], choices: [String: [MergeSide]], reviewID: UUID, chatID: SmartEntry.ID) {
        guard let mainFolder else { return }
        var reverted: [String] = []
        var failures: [String] = []
        for plan in plans {
            switch plan.status {
            case .unavailable: continue
            case .alreadyReverted: reverted.append(plan.path)
            default:
                do {
                    // Keeping your version everywhere writes nothing; the file stays revertible.
                    if try plan.apply(choosing: choices[plan.path] ?? [], root: mainFolder) {
                        reverted.append(plan.path)
                    }
                } catch RunRevertPlan.ApplyError.changedSincePlanned {
                    failures.append("\(plan.path) changed again before the revert; nothing was written")
                } catch {
                    failures.append("\(plan.path): \(error.localizedDescription)")
                }
            }
        }
        chats.update(chatID) { session in
            session.markReverted(reverted, in: reviewID)
            if !reverted.isEmpty {
                let names = reverted.count == 1 ? reverted[0] : "\(reverted.count) files"
                session.messages.append(ChatMessage(role: .notice, text: "Reverted \(names) to before the run."))
            }
            for failure in failures {
                session.messages.append(ChatMessage(role: .notice, text: "Couldn’t revert \(failure)."))
            }
        }
    }

    /// Merges the run card before `reviewID`'s into it, so both runs' changes are reviewed,
    /// reverted and marked reviewed together. Not while either card's inline review runs.
    func stackPreviousRun(_ reviewID: UUID, chatID: SmartEntry.ID) {
        guard let session = chats.session(chatID),
              let later = session.reviews.first(where: { $0.id == reviewID }),
              let earlier = session.review(before: reviewID),
              reviewTasks[later.id] == nil, reviewTasks[earlier.id] == nil else { return }
        let conflicts = RunReview.stackConflicts(earlier, under: later)
        guard conflicts.isEmpty else {
            let names = conflicts.count == 1 ? conflicts[0] : "\(conflicts.count) files (\(conflicts.joined(separator: ", ")))"
            chats.update(chatID) {
                $0.messages.append(ChatMessage(role: .notice, text: "Couldn’t stack the runs: \(names) changed between them or was reverted on one card, so a stacked revert could undo the wrong edits. Review these runs separately."))
            }
            return
        }
        Task { [weak self] in
            let stacked = await Task.detached(priority: .userInitiated) {
                RunReview.stacking(earlier, under: later)
            }.value
            self?.chats.update(chatID) { $0.applyStack(stacked, earlier: earlier, later: later) }
        }
    }

    /// A card's changes with the author's final reply from each of its runs, for a reviewer chat.
    private func reviewAttachment(_ review: RunReview, chatID: SmartEntry.ID) -> ChatAttachment {
        .runChanges(review, replies: chats.session(chatID)?.finalReplies(for: review) ?? [])
    }

    private static let reviewPrompt = "Review changes. If you disagree with a decision the author’s reply states, name that decision and give a concrete reason. Don’t modify files or run commands that change the workspace; report findings only."

    /// Opens a Plan chat with the chosen model and a run's changed files attached for review.
    func reviewRunChanges(_ review: RunReview, chatID: SmartEntry.ID, provider: ChatProvider, model: String?) {
        newChat(
            prompt: Self.reviewPrompt,
            attachments: [reviewAttachment(review, chatID: chatID)],
            permission: .plan,
            provider: provider,
            model: model
        )
    }

    /// Runs an isolated read-only Plan review inline on the run's card and automatically sends the
    /// findings back to `chatID` when the review finishes.
    func startAutoReview(_ review: RunReview, chatID: SmartEntry.ID, provider: ChatProvider,
                         model: String?, modelDisplayName: String, autoApproveCommands: Bool) {
        guard chats.session(chatID)?.isFinished != true else { return }
        stopAutoReview(review.id, chatID: chatID)
        let modelLabel = "\(provider.shortName) · \(modelDisplayName)"
        let initial = RunAgentReview(provider: provider, modelName: modelLabel)
        chats.update(chatID) { $0.setAgentReview(initial, in: review.id) }

        let adapter = chatAdapter(for: provider, in: mainFolder)
        let draft = ChatDraft(text: Self.reviewPrompt, attachments: [reviewAttachment(review, chatID: chatID)],
                              permission: .plan)
        let request = ChatTurnRequest(history: [], message: draft, permission: .plan,
                                      resumeSessionID: nil, model: model, effort: nil, planServer: nil)
        let account = activeAgentAccount(for: provider)
        let control = ChatTurnControl(permission: .plan, skills: [], account: account)
        reviewControls[review.id] = control
        let reviewID = review.id

        reviewTasks[reviewID] = Task { [weak self] in
            var reducer = RunAgentReviewReducer()
            var reviewerSessionID: String?
            let stream = adapter.stream(request, control: control)
            for await event in stream {
                guard let self, !Task.isCancelled, self.reviewControls[reviewID] === control else { break }
                switch event {
                case let .sessionStarted(sessionID, _, _):
                    reviewerSessionID = sessionID
                case let .modelsReported(models):
                    AgentModelStore.shared.update(models, for: provider)
                case let .rateLimitsReported(snapshot):
                    AgentUsageStore.shared.record(snapshot, account: account)
                case let .approvalRequested(approval):
                    if autoApproveCommands, approval.kind == .command, control.answer(approval.id, .approveOnce) {
                        self.chats.update(chatID) { session in
                            session.updateAgentReview(in: reviewID) {
                                $0.activity = "Allowed \(approval.toolName): \(approval.summary)"
                            }
                        }
                        continue
                    }
                    self.reviewApprovals[reviewID] = approval
                case let .approvalResolved(requestID):
                    if self.reviewApprovals[reviewID]?.id == requestID {
                        self.reviewApprovals.removeValue(forKey: reviewID)
                    }
                case let .userInputRequested(userInput):
                    _ = control.answerUserInput(userInput.id, .cancelled)
                default:
                    break
                }
                self.chats.update(chatID) { session in
                    session.updateAgentReview(in: reviewID) { current in
                        reducer.apply(event, to: &current)
                    }
                }
            }
            guard let self else { return }
            if let agent = provider.agentProvider, let sid = reviewerSessionID, !sid.isEmpty {
                self.agentConnections[agent]?.close(session: sid)
            }
            guard self.reviewControls[reviewID] === control else { return }
            self.reviewTasks.removeValue(forKey: reviewID)
            self.reviewControls.removeValue(forKey: reviewID)
            self.reviewApprovals.removeValue(forKey: reviewID)
            guard !Task.isCancelled else { return }
            self.chats.update(chatID) { session in
                session.updateAgentReview(in: reviewID) { current in
                    if current.status == .running {
                        current.status = .completed
                        current.activity = nil
                    }
                }
            }
            if let agentReview = self.chats.session(chatID)?.reviews.first(where: { $0.id == reviewID })?.agentReview,
               agentReview.status == .completed, !agentReview.sentBack,
               !agentReview.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                self.sendAutoReviewToChat(reviewID, chatID: chatID)
            }
        }
    }

    /// Stops a running inline auto-review without sending partial output back to the chat.
    func stopAutoReview(_ reviewID: UUID, chatID: SmartEntry.ID) {
        let task = reviewTasks.removeValue(forKey: reviewID)
        task?.cancel()
        reviewControls.removeValue(forKey: reviewID)
        reviewApprovals.removeValue(forKey: reviewID)
        guard task != nil else { return }
        chats.update(chatID) { session in
            session.updateAgentReview(in: reviewID) { current in
                if current.status == .running {
                    current.status = .stopped
                    current.activity = nil
                }
            }
        }
    }

    /// Answers a pending tool approval from an inline auto-review.
    func answerReviewApproval(_ reviewID: UUID, request: AgentApprovalRequest, decision: AgentApprovalDecision) {
        let sent = decision == .approveForSession && !request.allowsSessionGrant ? AgentApprovalDecision.approveOnce : decision
        guard reviewControls[reviewID]?.answer(request.id, sent) == true else {
            NSSound.beep()
            return
        }
        if reviewApprovals[reviewID]?.id == request.id {
            reviewApprovals.removeValue(forKey: reviewID)
        }
    }

    /// Sends (or queues) a finished inline auto-review's output back to its origin chat so the
    /// chat's agent can evaluate the findings and decide what to change.
    func sendAutoReviewToChat(_ reviewID: UUID, chatID: SmartEntry.ID) {
        guard let session = chats.session(chatID), !session.isFinished,
              let agentReview = session.reviews.first(where: { $0.id == reviewID })?.agentReview else { return }
        let trimmed = agentReview.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let draft = ChatDraft(
            text: "Review feedback from \(agentReview.modelName). Evaluate each finding and fix what matters. Where you disagree with a finding, don’t settle it yourself: ask the person with your interactive question tool, giving the finding, your reason, and the choice to fix it or keep it as is.",
            displayText: "Sent review from \(agentReview.modelName)",
            attachments: [.agentReview(trimmed, reviewer: agentReview.modelName)],
            permission: session.permission,
            skills: session.pinnedSkills
        )
        chats.update(chatID) { session in
            session.updateAgentReview(in: reviewID) { $0.sentBack = true }
            if session.isRunning || session.writeWait != nil {
                session.queue.append(draft)
            }
        }
        if let updated = chats.session(chatID), !updated.isRunning, updated.writeWait == nil {
            startChatTurn(chatID, draft)
        }
    }

    private func stopAutoReviews(for chatID: SmartEntry.ID) {
        guard let session = chats.session(chatID) else { return }
        for review in session.reviews where reviewTasks[review.id] != nil {
            stopAutoReview(review.id, chatID: chatID)
        }
    }

    /// Answers a pending approval in a running chat; the reply continues (or explains the denial).
    /// Allow for Session uses the provider's own session grant when it offers one; otherwise Pre
    /// allows this request once and answers matching requests in this chat itself.
    func answerChatApproval(_ id: SmartEntry.ID, request: AgentApprovalRequest, decision: AgentApprovalDecision) {
        let sent = decision == .approveForSession && !request.allowsSessionGrant ? AgentApprovalDecision.approveOnce : decision
        // Validate against the live turn's bound account, not `activeAgentAccount`: changing profile
        // settings mid-turn takes effect on the next turn and must not strand a live approval or block Deny.
        guard canAnswerHostChat(id) else { return }
        guard let control = chatControls[id],
              let session = chats.session(id),
              session.isApprovalValid(request, for: control.account),
              control.answer(request, sent, expectedAccount: control.account) else {
            chats.update(id) { session in
                session.apply(.approvalResolved(id: request.id))
                session.messages.append(ChatMessage(role: .notice, text: "Ignored stale approval from a previous session or profile."))
                session.streamingMessageID = nil
            }
            NSSound.beep()
            return
        }
        let verb = switch decision {
        case .approveOnce: "Allowed"
        case .approveForSession: "Allowed for session"
        case .deny, .cancel: "Denied"
        }
        if decision == .approveOnce || decision == .approveForSession { runStarts[id]?.canWrite = true }
        if sent == .approveForSession {
            // The provider won't ask again. Grants Pre remembers itself mark each run as they're used.
            sessionGrantScopes.insert(SessionGrantScope(agentSessionID: session.agentSessionID, permission: control.permission))
        }
        chats.update(id) { session in
            if decision == .approveForSession, !request.allowsSessionGrant || request.kind == .command {
                session.sessionGrants.insert(request.sessionGrantKey)
            }
            session.apply(.approvalResolved(id: request.id))
            session.messages.append(ChatMessage(role: .notice, text: "\(verb) \(request.toolName): \(request.summary)"))
            session.streamingMessageID = nil
        }
    }

    /// Answers a pending user-input question prompt in a running chat.
    func answerChatUserInput(_ id: SmartEntry.ID, request: AgentUserInputRequest, response: AgentUserInputResponse) {
        guard canAnswerHostChat(id) else { return }
        guard chatControls[id]?.answerUserInput(request.id, response) == true else {
            NSSound.beep()
            return
        }
        let noticeText: String
        switch response {
        case .cancelled:
            noticeText = "Cancelled question."
        case let .submitted(answers):
            let parts = request.questions.compactMap { question -> String? in
                guard let values = answers[question.id], !values.isEmpty else { return nil }
                let display = question.isSecret ? "••••" : values.map { value in
                    question.options.first(where: { $0.value == value })?.label ?? value
                }.joined(separator: ", ")
                let label = question.header ?? question.question
                return "\(label): \(display)"
            }
            noticeText = parts.isEmpty ? "Submitted answer." : "Answered — " + parts.joined(separator: "; ")
        }
        chats.update(id) { session in
            session.apply(.userInputResolved(id: request.id))
            session.messages.append(ChatMessage(role: .notice, text: noticeText))
            session.streamingMessageID = nil
        }
    }

    func closeAgentSession(for session: ChatSession) {
        if case .remote(let hostID, _) = session.place?.host { return closeHostSession(of: session, on: hostID) }
        guard let agent = session.provider.agentProvider, let saved = session.agentSessionID, !saved.isEmpty else { return }
        agentConnections[agent]?.close(session: saved)
    }

    /// Stops the running turn. The transcript so far stays; queued follow-ups return to the composer.
    /// A chat waiting to write stops waiting the same way.
    func stopChat(_ id: SmartEntry.ID) {
        guard let session = chats.session(id), session.isRunning || session.writeWait != nil else { return }
        chatVoice.handleTurnStopped(for: id)
        let queued = session.queue
        if session.isRunning, session.place?.host.hostID != nil {
            stopHostChat(id)
        } else if session.isRunning {
            chatTasks.removeValue(forKey: id)?.cancel()
            chatControls[id] = nil
            chats.update(id) { session in
                session.queue.removeAll()
                session.apply(.cancelled(message: nil))
            }
            Task {
                let edited = await finishRun(id)
                nameChatAfterFirstTurn(id)
                startWaitingWrites()
                if edited {
                    scheduleAutoCommitMessageAfterAgentEdit()
                }
            }
        } else {
            chats.update(id) {
                $0.queue.removeAll()
                $0.writeWait = nil
                // Nothing was sent yet, so it follows Run on again.
                if $0.messages.isEmpty { $0.place = nil }
            }
        }
        // A message a host never got went back already, with what was queued behind it.
        if session.hostRun != nil || session.place?.host.hostID == nil || !session.isRunning { restoreToComposer(queued, in: id) }
    }

    /// Puts messages that weren't sent back in the composer, before what's typed there.
    func restoreToComposer(_ drafts: [ChatDraft], in id: SmartEntry.ID) {
        guard !drafts.isEmpty, let session = chats.session(id) else { return }
        let composer = chatComposer(for: id)
        let restored = drafts.map(\.text) + (composer.text.isEmpty ? [] : [composer.text])
        composer.text = restored.joined(separator: "\n\n")
        var included = Set(session.pinnedContext.map(\.id))
        composer.attachments = (drafts.flatMap(\.attachments) + composer.attachments)
            .filter { included.insert($0.id).inserted }
    }

    /// Whether minimizing or dismissing `id` should remove the chat directly instead of leaving
    /// an empty "New Chat" row in the sidebar.
    func shouldCloseChatOnMinimize(_ id: SmartEntry.ID) -> Bool {
        guard let session = chats.session(id),
              session.isEmptyForMinimize,
              !sidebarPins.pinned.contains(id),
              backgroundTasks(session).isEmpty
        else { return false }
        return chatComposers[id].map {
            $0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && $0.attachments.isEmpty
        } ?? true
    }

    /// Finish: an active chat becomes a past chat (stopping it first); its transcript stays.
    /// A chat with nothing in it (no messages, pinned context, draft or attachments) is removed
    /// instead, so it never shows up in history.
    func finishChat(_ id: SmartEntry.ID) {
        if let session = chats.session(id), session.isEmptyForFinish,
           chatComposers[id].map({ $0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && $0.attachments.isEmpty }) ?? true {
            return withAnimation(Motion.spring) { removeChat(id) }
        }
        chatVoice.handleChatClosed(id)
        stopAutoReviews(for: id)
        stopChat(id)
        if let session = chats.session(id) { closeAgentSession(for: session) }
        withAnimation(Motion.spring) { chats.finish(id) }
    }

    /// Descriptions of the background commands and agents Claude is running for this chat.
    func backgroundTasks(_ session: ChatSession) -> [String] {
        session.agentSessionID.flatMap { claudeBackgroundTasks[$0] } ?? []
    }

    /// Chats whose background work ends when the window closes.
    var chatsWithBackgroundTasks: [ChatSession] {
        chats.active.filter { !backgroundTasks($0).isEmpty }
    }

    /// Runs `stop` now if the chat is idle; while a reply or background work is running, asks first.
    func confirmStopChat(_ id: SmartEntry.ID, stop: @escaping () -> Void) {
        guard let session = chats.session(id) else { return stop() }
        let tasks = backgroundTasks(session)
        guard session.isRunning || !tasks.isEmpty else { return stop() }
        let alert = NSAlert()
        alert.alertStyle = .warning
        if tasks.isEmpty {
            alert.messageText = "Stop the reply in “\(session.title)”?"
            alert.informativeText = "Closing the chat stops the running reply. The chat moves to past chats."
        } else {
            alert.messageText = "Stop the background work in “\(session.title)”?"
            alert.informativeText = "Closing the chat stops \(session.isRunning ? "the running reply and " : "")this work:\n\(Self.taskList(tasks))"
        }
        alert.addButton(withTitle: "Stop").hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
        if let window {
            alert.beginSheetModal(for: window) { if $0 == .alertFirstButtonReturn { stop() } }
        } else if alert.runModal() == .alertFirstButtonReturn {
            stop()
        }
    }

    /// Closing a past chat removes it and its panes.
    func removeChat(_ id: SmartEntry.ID) {
        chatVoice.handleChatClosed(id)
        stopAutoReviews(for: id)
        stopChat(id)
        if let session = chats.session(id) { closeAgentSession(for: session) }
        chatComposers.removeValue(forKey: id)
        clearClosingRow(id)
        clearDismissedSlots(for: id)
        var area = self.area
        area.remove(id)
        chats.remove(id)
        self.area = area
        syncSelection()
    }

    /// Reads the folder's saved chats (`.pre/chats/`) into the sidebar.
    func restoreChats(main: URL) {
        let saved = ChatArchive.load(main: main)
        chats.restore(saved)
        for session in saved where session.hostRun != nil { resumeHostChat(session.id) }
        savedChats = Dictionary(saved.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
    }

    /// Writes changed chats to `.pre/chats/` and deletes removed ones. Needs a main folder.
    func saveChats() {
        guard fixture == nil, let mainFolder else { return }
        savedChats = ChatArchive.sync(chats, saved: savedChats, main: mainFolder, keepOutOfGit: keepsDotPreOutOfGit)
    }

    func closeAllChats() {
        cancelChatAutoArchiveTimer()
        chatAutoArchiveTracker.reset()
        chatVoice.stop()
        for task in reviewTasks.values { task.cancel() }
        reviewTasks.removeAll()
        reviewControls.removeAll()
        reviewApprovals.removeAll()
        for task in chatTasks.values { task.cancel() }
        chatTasks.removeAll()
        chatControls.removeAll()
        // Replies on hosts go on without this window and are picked up when it opens again.
        for remote in remoteChats.values { remote.run.detach() }
        remoteChats.removeAll()
        for connection in agentConnections.values { connection.shutdown() }
        agentConnections.removeAll()
    }
}

// MARK: - View

/// A chat in a pane or popup: the streamed transcript, then the composer with context pills.
struct ChatView: View {
    let chatID: SmartEntry.ID
    @ObservedObject var window: WorkspaceWindowModel
    @ObservedObject var composer: ChatComposer
    @ObservedObject var navigator: ChatNavigator
    @ObservedObject private var environment = AppEnvironmentStore.shared
    @StateObject private var transcriptScroll = TranscriptScrollState()
    @FocusState private var composerFocused: Bool
    @StateObject private var modelAnchor = ModelAnchorState()
    @Environment(\.isCardOpenerClone) private var isCardOpenerClone

    private static let composerSpace = "chatComposer"

    private struct ModelPopoverAnchor: Equatable {
        var trailingInset: CGFloat = 0
        var bottomInset: CGFloat = 0
        var size: CGSize = .zero
    }

    @MainActor
    private final class TranscriptScrollState: ObservableObject {
        @Published var position = ScrollPosition(idType: UUID.self)
    }

    /// Tracks the model button's frame inside `composerBar` without redrawing while closed;
    /// `freeze()` snapshots it on open so model, profile or Stop changes never shift the popover.
    @MainActor
    private final class ModelAnchorState: ObservableObject {
        var composerSize: CGSize = .zero
        var buttonFrame: CGRect = .zero
        @Published var frozen = ModelPopoverAnchor()

        func freeze() {
            guard buttonFrame.width > 0, composerSize.width > 0 else { return }
            frozen = ModelPopoverAnchor(
                trailingInset: max(0, composerSize.width - buttonFrame.maxX),
                bottomInset: max(0, composerSize.height - buttonFrame.maxY),
                size: buttonFrame.size
            )
        }
    }

    private var session: ChatSession? { window.chats.session(chatID) }

    var body: some View {
        VStack(spacing: 0) {
            if navigator.findState.isPresented {
                EditorFindBar(buffer: navigator, state: navigator.findState, title: "Find in Chat")
                Divider()
            }
            transcript
            ChatVoiceBar(voice: window.chatVoice, chatID: chatID)
            Divider()
            composerBar
        }
        .onChange(of: navigator.findState.isPresented) { _, shown in if !shown { focusComposer() } }
        .onAppear {
            guard !isCardOpenerClone else { return }
            navigator.messages = { [weak model = window, chatID] in model?.chats.session(chatID)?.messages ?? [] }
            if session?.messages.isEmpty == true { focusComposer() }
        }
        .task(id: session?.provider) {
            // Codex reports its own skills only through its process; ask once a Codex chat is shown.
            if !isCardOpenerClone, session?.provider == .codex, session.map(window.chatPlace)?.host == .thisMac { window.loadCodexSkillsIfNeeded() }
        }
        .onExitCommand { window.escape() }
        .onChange(of: composer.focusRequest) { if !isCardOpenerClone { focusComposer() } }
        .onChange(of: composerFocused) { _, focused in
            guard !isCardOpenerClone else { return }
            if focused {
                window.imagePasteChat = chatID
            } else if window.imagePasteChat == chatID {
                window.imagePasteChat = nil
            }
        }
        .onDisappear {
            guard !isCardOpenerClone else { return }
            if window.imagePasteChat == chatID { window.imagePasteChat = nil }
        }
    }

    private func focusComposer() {
        DispatchQueue.main.async { composerFocused = true }
    }

    private var pendingPromptCount: Int {
        guard let session else { return 0 }
        return session.run.pendingApprovals.count + session.run.pendingUserInputs.count
    }

    private var transcript: some View {
        ScrollViewReader { proxy in
            transcriptScrollView(proxy)
                .onChange(of: session?.messages.last?.text.count) {
                    followOutput(proxy)
                    refreshFind()
                }
                .onChange(of: session?.messages.count) {
                    if session?.messages.last?.role == .user { navigator.following = true }
                    followOutput(proxy)
                    refreshFind()
                }
                .onChange(of: session?.queue.count) { old, new in
                    if (new ?? 0) > (old ?? 0) { navigator.following = true }
                    followOutput(proxy)
                }
                .onChange(of: session?.writeWait != nil) { _, waiting in
                    if waiting { followOutput(proxy) }
                }
                .onChange(of: pendingPromptCount) { followOutput(proxy) }
                .onChange(of: window.pendingPlanProposals(chatID: chatID).count) { followOutput(proxy) }
                .onChange(of: navigator.promptJumpRequest) { jumpToPrompt(proxy) }
                .onChange(of: navigator.findScrollRequest) { scrollToFindMatch(proxy) }
                .overlay(alignment: .bottom) {
                    if !navigator.following, let session {
                        jumpToLatestButton(session, proxy)
                    }
                }
        }
    }

    private func transcriptScrollView(_ proxy: ScrollViewProxy) -> some View {
        ScrollView {
            // Not lazy: a lazy stack guesses the height of rows it hasn't laid out (prose text views,
            // equations), so scrolling made the view jump as the guesses were corrected and left rows
            // blank while they were rebuilt. Transcripts are a few hundred rows at most.
            VStack(alignment: .leading, spacing: 14) {
                if let session {
                    transcriptBody(session)
                }
            }
            .scrollTargetLayout()
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .environment(\.chatFindHighlight, navigator.highlight)
            .environment(\.chatSyntax, ChatSyntax(registry: window.registry, settings: window.settings))
            .environment(\.openURL, OpenURLAction { url in
                window.openChatLink(url, in: chatID) ? .handled : .systemAction
            })
        }
        // Observe the visible row without feeding its ID back as a top-aligned scroll
        // request when clicking or selecting text changes focus partway through a long reply.
        .scrollPosition($transcriptScroll.position)
        .onChange(of: transcriptScroll.position.viewID(type: UUID.self)) { _, id in
            if !isCardOpenerClone, let id { navigator.topItemID = id }
        }
        .defaultScrollAnchor(navigator.following ? .bottom : nil, for: .initialOffset)
        // While following, keep the end in view as rows arrive or the pane resizes.
        .defaultScrollAnchor(navigator.following ? .bottom : nil, for: .sizeChanges)
        .onScrollGeometryChange(for: ScrollMetrics.self) { geometry in
            ScrollMetrics(offset: geometry.contentOffset.y,
                          toBottom: geometry.contentSize.height - geometry.visibleRect.maxY)
        } action: { old, new in
            guard !isCardOpenerClone else { return }
            // Growing content leaves the offset alone; only scrolling up moves it back. A scroll
            // up by the person stops following even near the end (the bounce back from
            // overscrolling past the end, where `toBottom` is negative, doesn't count).
            let movedUp = new.offset < old.offset - 1 && new.toBottom > 1
            if movedUp, navigator.userScrolling || new.toBottom >= 24 {
                if navigator.following {
                    navigator.following = false
                    navigator.seenCount = conversationCount
                }
            } else if new.toBottom < 24 {
                if !navigator.following { navigator.following = true }
            }
        }
        .onScrollPhaseChange { _, phase in
            guard !isCardOpenerClone else { return }
            navigator.userScrolling = phase == .interacting || phase == .decelerating || phase == .tracking
        }
        .onDisappear {
            guard !isCardOpenerClone else { return }
            if navigator.following {
                clearTranscriptPosition()
                navigator.topItemID = nil
            }
        }
        .onAppear {
            // Back to where this chat was left, unless it was following the newest output.
            guard !navigator.following, let top = navigator.topItemID else { return }
            clearTranscriptPosition()
            proxy.scrollTo(top, anchor: .top)
        }
    }

    private struct ScrollMetrics: Equatable {
        var offset: CGFloat
        var toBottom: CGFloat
    }

    private var conversationCount: Int {
        session?.messages.count { $0.role.isConversation } ?? 0
    }

    /// Proxy jumps can leave the previous visible row in ScrollPosition. Release it
    /// before a jump so later layout changes cannot pull the transcript back there.
    private func clearTranscriptPosition() {
        if transcriptScroll.position.viewID(type: UUID.self) != nil {
            transcriptScroll.position = ScrollPosition(idType: UUID.self)
        }
    }

    private func followOutput(_ proxy: ScrollViewProxy) {
        // A programmatic scroll mid-gesture would cut the gesture off.
        guard navigator.following, !navigator.userScrolling else { return }
        clearTranscriptPosition()
        proxy.scrollTo("bottom", anchor: .bottom)
    }

    private func scrollToLatest(_ proxy: ScrollViewProxy) {
        navigator.following = true
        navigator.topItemID = nil
        clearTranscriptPosition()
        withAnimation(.snappy) { proxy.scrollTo("bottom", anchor: .bottom) }
    }

    /// A round glass button floating over the end of the transcript. A dot marks new messages
    /// (accent) or a request waiting for you (orange); the tooltip says which.
    private func jumpToLatestButton(_ session: ChatSession, _ proxy: ScrollViewProxy) -> some View {
        let waiting = pendingPromptCount > 0
        let hasNew = conversationCount > navigator.seenCount
        let title = waiting ? "Jump to Latest – Waiting for You" : hasNew ? "Jump to Latest – New Messages" : "Jump to Latest"
        return Button {
            scrollToLatest(proxy)
        } label: {
            Image(systemName: "arrow.down")
                .font(.system(size: 13, weight: .semibold))
                .frame(width: 20, height: 20)
        }
        .buttonStyle(.glass)
        .buttonBorderShape(.circle)
        .controlSize(.large)
        .overlay(alignment: .topTrailing) {
            if waiting || hasNew {
                Circle()
                    .fill(waiting ? Color.orange : Color.accentColor)
                    .frame(width: 8, height: 8)
                    .offset(x: 1, y: -1)
                    .allowsHitTesting(false)
            }
        }
        .help(title)
        .accessibilityLabel(title)
        .padding(.bottom, 12)
    }

    private func transcriptItems(_ session: ChatSession) -> [ChatTranscriptItem] {
        ChatTranscript.items(session.messages)
    }

    private func jumpToPrompt(_ proxy: ScrollViewProxy) {
        guard let session else { return }
        switch navigator.promptJump {
        case .step(let forward):
            if let target = ChatTranscript.prompt(from: navigator.topItemID, forward: forward, in: transcriptItems(session)) {
                scrollToPrompt(target, proxy)
            } else if forward {
                scrollToLatest(proxy)
            } else {
                NSSound.beep()
            }
        case .message(let target):
            guard session.messages.contains(where: { $0.id == target }) else { return }
            scrollToPrompt(target, proxy)
        case .review(let id):
            navigator.topItemID = nil
            scrollFar(to: "review:\(id.uuidString)", proxy)
        case .proposal(let id):
            navigator.topItemID = nil
            scrollFar(to: "proposal:\(id)", proxy)
        case .approval(let id):
            navigator.topItemID = nil
            scrollFar(to: "approval:\(id)", proxy)
        case .userInput(let id):
            navigator.topItemID = nil
            scrollFar(to: "userInput:\(id)", proxy)
        case .top:
            if let first = transcriptItems(session).first?.id {
                scrollToPrompt(first, proxy)
            }
        case .latest:
            scrollToLatest(proxy)
        }
    }

    private func scrollToPrompt(_ target: UUID, _ proxy: ScrollViewProxy) {
        // A programmatic scroll doesn't update `scrollPosition`, so record where it went.
        navigator.topItemID = target
        scrollFar(to: target, proxy)
    }

    /// Keeps Find in Chat's matches current while a reply streams, without moving the view.
    private func refreshFind() {
        guard navigator.findState.isPresented else { return }
        navigator.updateFindMatches(jumpToNearest: false)
    }

    /// Scrolls a possibly distant row to the top. A lazy stack estimates the height of rows it
    /// hasn't laid out, so the first jump can land short; repeating it once they're laid out lands it.
    private func scrollFar<ID: Hashable>(to target: ID, _ proxy: ScrollViewProxy) {
        clearTranscriptPosition()
        DispatchQueue.main.async {
            proxy.scrollTo(target, anchor: .top)
            DispatchQueue.main.async { proxy.scrollTo(target, anchor: .top) }
        }
    }

    private func scrollToFindMatch(_ proxy: ScrollViewProxy) {
        guard let session, let target = navigator.activeMatchMessage else { return }
        let item = transcriptItems(session).first { $0.messageIDs.contains(target) }
        // Remember the destination for prompt navigation and restoration.
        navigator.topItemID = item?.id
        // A match inside collapsed tool calls opens the group first.
        if case .activity = item, let group = item, !navigator.expandedGroups.contains(group.id) {
            navigator.expandedGroups.insert(group.id)
        }
        // Align the match's point in its message with the same point in the view: the match is
        // then on screen even in a reply taller than the pane. Lines in a group carry their own id.
        let anchor = UnitPoint(x: 0, y: navigator.activeMatchFraction)
        clearTranscriptPosition()
        DispatchQueue.main.async {
            proxy.scrollTo(target, anchor: anchor)
            DispatchQueue.main.async { proxy.scrollTo(target, anchor: anchor) }
        }
    }

    @ViewBuilder
    private func transcriptBody(_ session: ChatSession) -> some View {
        if session.messages.isEmpty {
            emptyState(session)
        }
        let items = transcriptItems(session)
        ForEach(items) { item in
            switch item {
            case .message(let message):
                ChatMessageView(message: message) { window.addChatContext($0, to: chatID) }
                    .id(message.id)
            case .activity(let lines):
                ChatActivityGroup(lines: lines, isLive: session.isRunning && item.id == items.last?.id,
                                  isExpanded: Binding(
                                    get: { navigator.expandedGroups.contains(item.id) },
                                    set: { if $0 { navigator.expandedGroups.insert(item.id) } else { navigator.expandedGroups.remove(item.id) } }))
                    .id(item.id)
            }
            ForEach(session.reviews.filter { review in item.messageIDs.contains { $0 == review.afterMessageID } }) { review in
                RunReviewCard(review: review, chatID: chatID, isLatest: review.id == session.reviews.last?.id, window: window)
                    .id("review:\(review.id.uuidString)")
            }
            ForEach(chatProposals.filter { proposal in item.messageIDs.contains { $0 == proposal.afterMessageID } }) { proposal in
                PlanProposalCard(window: window, proposal: proposal)
                    .id("proposal:\(proposal.id)")
            }
        }
        if session.isRunning, session.place?.host.hostID != nil {
            HostChatStatus(window: window, sync: window.hostSync, session: session)
        } else if session.isRunning, session.streamingMessageID == nil {
            ChatWorkingLabel(text: "Working…")
        }
        pendingCards(session)
        failureActions(session)
        if let wait = session.writeWait {
            HStack(spacing: 8) {
                Label(wait.reason, systemImage: "hourglass")
                    .font(.callout)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button("Send Now") { window.startHeldWrite(chatID) }
                    .help("Start this run now, while “\(wait.holderTitle)” is still editing")
                Button("Cancel") { window.stopChat(chatID) }
                    .help("Stop waiting and put the message back in the composer")
            }
            .padding(10)
            .paneCardSurface(cornerRadius: 8)
            let held = "“\(ChatSession.title(for: session.queue.first?.visibleText ?? "", limit: 60))”"
            Text(session.queue.count == 1 ? "\(held) sends when it finishes."
                                          : "\(held) and \(session.queue.count - 1) more send when it finishes.")
                .font(.callout)
                .foregroundStyle(.paneSecondary)
        } else if !session.queue.isEmpty {
            Label(session.queue.count == 1 ? "1 follow-up queued" : "\(session.queue.count) follow-ups queued",
                  systemImage: "text.badge.plus")
                .font(.callout)
                .foregroundStyle(.paneSecondary)
        }
        if session.run.badge == .review, session.reviews.allSatisfy(\.isReviewed) {
            HStack {
                Label("Edited \(session.run.touchedFiles.joined(separator: ", "))", systemImage: "plus.forwardslash.minus")
                    .font(.callout)
                Spacer()
                Button("Mark as Reviewed") {
                    window.chats.update(chatID) { $0.markReviewed() }
                }
            }
            .padding(10)
            .paneCardSurface(cornerRadius: 8)
        }
        if let step = window.stepToMarkDone(in: session),
           let reply = session.messages.last(where: { $0.role == .assistant }) {
            StepDoneButton(window: window, step: step, session: session, reply: reply)
        }
        Color.clear.frame(height: 1).id("bottom")
    }

    private func emptyState(_ session: ChatSession) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("\(session.provider.displayName) · \(session.permission.displayName)").font(.headline)
            Text(Self.providerDescription(session.provider,
                                          permission: session.permission,
                                          interactiveApprovals: window.settings.bool(for: .agentClaudeInteractiveApprovals),
                                          codexSandbox: window.configuredCodexSandbox,
                                          host: window.chatPlace(session).host == .thisMac ? nil : window.chatPlace(session).host.displayName))
                .foregroundStyle(.paneSecondary)
                .fixedSize(horizontal: false, vertical: true)
            if window.mainFolder == nil, let prompt = session.provider.descriptor.openFolderPrompt {
                Text(prompt).foregroundStyle(.paneSecondary)
            } else if case .remote(_, let host) = window.chatPlace(session).host {
                if window.chatPlaceProblem(session) == nil {
                    Text("It uses the CLI and account set up on \(host). Your saved files are sent before each message.")
                        .foregroundStyle(.paneSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else if session.provider.agentProvider != nil, let folder = window.mainFolder,
               environment.shellEnvironment != nil {
                let executable = window.agentExecutable(session.provider)
                if ShellEnvironment.resolveExecutable(named: executable, in: environment.effectiveEnvironment,
                                                      workingDirectory: folder) == nil {
                    Text(session.provider.descriptor.missingExecutableMessage(executable))
                        .foregroundStyle(.paneSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Button("Agent Settings…") { window.showSettings(focusKey: Self.binarySetting(session.provider)) }
                }
            }
        }
    }

    /// The setting that names a CLI provider's executable.
    static func binarySetting(_ provider: ChatProvider) -> String {
        provider.descriptor.binarySettingKey?.rawValue ?? SettingKey.agentClaudeBinary.rawValue
    }

    /// What the provider sees and may do, in ordinary language, shown before the first message.
    static func providerDescription(_ provider: ChatProvider, permission: AgentPermissionLevel,
                                    interactiveApprovals: Bool, codexSandbox: CodexSandboxMode, host: String?) -> String {
        provider.descriptor.permissionsSummary(permission: permission,
                                               claudeInteractiveApprovals: interactiveApprovals,
                                               codexSandbox: codexSandbox, host: host)
    }

    private var chatProposals: [PlanProposal] {
        window.planProposals.filter { $0.chatID == chatID }
    }

    @ViewBuilder
    private func pendingCards(_ session: ChatSession) -> some View {
        ForEach(session.run.pendingApprovals, id: \.id) { request in
            approvalCard(request)
                .id("approval:\(request.id)")
        }
        ForEach(session.run.pendingUserInputs) { request in
            UserInputCard(request: request) { response in
                window.answerChatUserInput(chatID, request: request, response: response)
            }
            .id("userInput:\(request.id)")
        }
        // Proposals without an anchor in this transcript (it arrived before the first message).
        ForEach(chatProposals.filter { proposal in !session.messages.contains { $0.id == proposal.afterMessageID } }) { proposal in
            PlanProposalCard(window: window, proposal: proposal)
                .id("proposal:\(proposal.id)")
        }
    }

    /// A question from the agent: what it wants to do, and Allow / Deny.
    private func approvalCard(_ request: AgentApprovalRequest) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(Self.approvalTitle(request), systemImage: "hand.raised")
                .font(.callout.weight(.semibold))
            Text(request.summary)
                .font(.system(.callout, design: .monospaced))
                .textSelection(.enabled)
                .lineLimit(6)
            if let detail = request.detail, !detail.isEmpty {
                Text(detail).font(.caption).foregroundStyle(.paneSecondary)
            }
            HStack {
                Spacer()
                Button("Deny") { window.answerChatApproval(chatID, request: request, decision: .deny) }
                Button("Allow for Session") { window.answerChatApproval(chatID, request: request, decision: .approveForSession) }
                    .help(Self.sessionGrantHelp(request))
                Button("Allow") { window.answerChatApproval(chatID, request: request, decision: .approveOnce) }
            }
        }
        .padding(10)
        .paneCardSurface(cornerRadius: 8)
    }

    static func sessionGrantHelp(_ request: AgentApprovalRequest) -> String {
        if request.kind == .command {
            return "Allow this, and every command in this chat until you change permissions or Pre quits."
        }
        if request.allowsSessionGrant { return "Allow this and let the agent's session skip asking again." }
        return "Allow this, and every \(request.toolName) request in this chat until you change permissions or Pre quits."
    }

    static func approvalTitle(_ request: AgentApprovalRequest) -> String {
        switch request.kind {
        case .command: "Run this command?"
        case .fileEdit: "Edit this file?"
        case .tool: "Use \(request.toolName)?"
        }
    }

    /// Under a failed Claude turn: sign in from a terminal, or where to install the CLI.
    @ViewBuilder
    private func failureActions(_ session: ChatSession) -> some View {
        if case .remote(let hostID, let host) = session.place?.host {
            if session.run.lastFailure?.kind == .missingLogin, !session.isRunning, window.chatPlaceProblem(session) == nil {
                HStack(spacing: 8) {
                    Label("Not signed in to \(session.provider.displayName) on \(host)", systemImage: "person.crop.circle.badge.exclamationmark")
                    Spacer()
                    Button("Open Terminal") { window.newRemoteTerminal(on: hostID, hostName: host) }
                        .help("Sign in there, then send your message again.")
                }
                .font(.callout)
                .padding(10)
                .paneCardSurface(cornerRadius: 8)
            }
        } else if session.provider.agentProvider != nil, let failure = session.run.lastFailure, !session.isRunning {
            switch failure.kind {
            case .missingLogin:
                HStack(spacing: 8) {
                    Label("Not signed in to \(session.provider.displayName)", systemImage: "person.crop.circle.badge.exclamationmark")
                    Spacer()
                    Button("Sign In…") { window.signInToChatProvider(session.provider) }
                        .help("Starts sign-in in a terminal. Send your message again once you're signed in.")
                }
                .font(.callout)
                .padding(10)
                .paneCardSurface(cornerRadius: 8)
            case .missingExecutable:
                HStack(spacing: 8) {
                    Label("\(session.provider.displayName) not found", systemImage: "questionmark.app.dashed")
                    Spacer()
                    Button("Agent Settings…") { window.showSettings(focusKey: Self.binarySetting(session.provider)) }
                }
                .font(.callout)
                .padding(10)
                .paneCardSurface(cornerRadius: 8)
            default:
                EmptyView()
            }
        }
    }

    /// The composer row's height: the Send button's, so one line of text centers beside it.
    private static let rowHeight: CGFloat = 28

    @ViewBuilder
    private var contextBar: some View {
        let pinnedSkills = session?.pinnedSkills ?? []
        let pinned = session?.pinnedContext ?? []
        let suggestions = window.chatSuggestions(for: chatID, composer: composer, pinned: pinned)
        if !pinnedSkills.isEmpty || !pinned.isEmpty || !composer.attachments.isEmpty || !suggestions.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(pinnedSkills, id: \.self) { skillName in
                        let provider = session?.provider ?? .claude
                        let skill = window.skillCatalog.skill(named: skillName, for: provider)
                        let owner = skill.flatMap { $0.isAvailable(for: provider) ? nil : $0.provider }
                        ChatSkillPill(name: skillName, description: skill?.description, unavailableOwner: owner) {
                            window.unpinChatSkill(skillName, from: chatID)
                        }
                    }
                    ForEach(pinned) { pin in
                        ChatAttachmentPill(attachment: pin.attachment, style: .pinned(fromOpenPane: pin.source != nil), action: {
                            removePin(pin)
                            if pin.source == nil { composer.attachments.append(pin.attachment) }
                        }, remove: {
                            removePin(pin)
                        })
                    }
                    ForEach(composer.attachments) { attachment in
                        ChatAttachmentPill(attachment: attachment, style: .included, action: {
                            window.pinChatContext(attachment, to: chatID)
                        }, remove: {
                            composer.attachments.removeAll { $0.id == attachment.id }
                        })
                    }
                    ForEach(suggestions) { suggestion in
                        ChatAttachmentPill(attachment: suggestion.label, style: .suggested, action: {
                            Task { @MainActor in
                                let attachment = await suggestion.capture()
                                window.pinChatContext(attachment, to: chatID, source: suggestion.id)
                            }
                        })
                    }
                }
            }
        }
    }

    private func removePin(_ pin: PinnedChatContext) {
        window.chats.update(chatID) { $0.pinnedContext.removeAll { $0.id == pin.id } }
    }

    private var composerBar: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let problem = session.flatMap(window.chatPlaceProblem) {
                Label(problem, systemImage: "exclamationmark.triangle")
                    .font(.callout)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            contextBar
            let matches = window.slashMatches(for: chatID)
            let selected = matches.isEmpty ? nil : matches[min(composer.slashIndex, matches.count - 1)]
            if let selected {
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 0) {
                            ForEach(matches) { skill in
                                let highlighted = skill.id == selected.id
                                Button { window.chooseSlashSkill(skill, in: chatID) } label: {
                                    Label(skill.name, systemImage: "sparkles")
                                        .padding(.horizontal, 6)
                                        .frame(maxWidth: .infinity, minHeight: 24, alignment: .leading)
                                        .background(highlighted ? Color.accentColor.opacity(0.25) : .clear,
                                                    in: RoundedRectangle(cornerRadius: 4))
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .accessibilityAddTraits(highlighted ? .isSelected : [])
                                .help(skill.description)
                                .id(skill.id)
                            }
                        }
                    }
                    .onChange(of: selected.id) { _, id in proxy.scrollTo(id) }
                }
                .frame(height: min(CGFloat(matches.count) * 24, 144))
            }
            ChatComposerLayout(geometry: ChatComposerGeometry(rowHeight: Self.rowHeight)) {
                addContextButton
                let willSteer = session.map(window.willSteerChat) == true
                TextField(session?.isRunning == true
                          ? (willSteer ? "Add to the reply" : "Queue a follow-up") : "Message", text: $composer.text, axis: .vertical)
                    .textFieldStyle(.plain)
                    .lineLimit(1...8)
                    // One line centers in the row; longer messages grow and keep the buttons at the bottom.
                    .frame(minHeight: Self.rowHeight)
                    .focused($composerFocused)
                    .onSubmit {
                        if let selected { window.chooseSlashSkill(selected, in: chatID) }
                        else { window.sendChat(chatID) }
                    }
                    .accessibilityLabel("Chat message")
                composerPickers
                composerSendActions
            }
        }
        .padding(12)
        .task(id: composer.text) {
            let trimmed = composer.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.count >= 6, window.mainFolder != nil, window.intelligenceAvailability.isAvailable else { return }
            try? await Task.sleep(for: .milliseconds(450))
            guard !Task.isCancelled else { return }
            let roots = window.searchRoots
            let env = await AppEnvironmentStore.shared.environment()
            let gitPath = ShellEnvironment.resolveExecutable(named: "git", in: env)?.path ?? "/usr/bin/git"
            _ = await WorkspaceNameIndex.shared.rankedFiles(
                for: trimmed,
                roots: roots,
                gitExecutable: gitPath,
                environment: env
            )
        }
        .coordinateSpace(name: Self.composerSpace)
        .onGeometryChange(for: CGSize.self) { $0.size } action: { modelAnchor.composerSize = $0 }
        .overlay(alignment: .bottomTrailing) {
            Color.clear
                .frame(width: max(1, modelAnchor.frozen.size.width),
                       height: max(1, modelAnchor.frozen.size.height))
                .popover(isPresented: $composer.choosingModel, arrowEdge: .top) {
                    if let session {
                        ChatModelPopover(window: window, chatID: chatID, session: session, store: AgentModelStore.shared)
                    }
                }
                .padding(.trailing, modelAnchor.frozen.trailingInset)
                .padding(.bottom, modelAnchor.frozen.bottomInset)
                .allowsHitTesting(false)
        }
    }

    /// Actions share one vertical center. The outer row anchors the group below a growing draft.
    /// Before the message field: add a file, selection or pane as context.
    private var addContextButton: some View {
        Button { composer.choosingContext = true } label: {
            Image(systemName: "plus.circle")
        }
        .buttonStyle(.borderless)
        .accessibilityLabel("Add Context or Skill")
        .help("Add Context or Skill")
        .popover(isPresented: $composer.choosingContext) {
            ChatContextPicker(window: window, chatID: chatID, draft: composer.text, pick: { attachment in
                composer.choosingContext = false
                window.addChatContext(attachment, to: chatID)
            }, pickSkill: { skill in
                composer.choosingContext = false
                window.pinChatSkill(skill.name, to: chatID)
            })
        }
    }

    private var composerPickers: some View {
        HStack(alignment: .center, spacing: 8) {
            // The model label is right-aligned in a fixed width, so its spare room borders empty
            // space on the left and the permission menu and Send never move while the effort changes.
            if let session {
                ChatModelPicker(window: window, composer: composer, session: session,
                                composerSpace: Self.composerSpace,
                                onFrameChange: { modelAnchor.buttonFrame = $0 },
                                onToggle: {
                                    if !composer.choosingModel {
                                        modelAnchor.freeze()
                                    }
                                    composer.choosingModel.toggle()
                                })
            }
            if let session { ChatPlaceLabel(window: window, session: session) }
            if let session, session.provider.agentProvider != nil, let profile = window.chatProfileName(session) {
                Text(profile)
                    .font(.caption)
                    .foregroundStyle(.paneSecondary)
                    .lineLimit(1)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(.quaternary, in: Capsule())
                    .fixedSize()
                    .help("Agent profile \u{201C}\(profile)\u{201D} for this folder (Settings › Agents › Profiles)")
                    .accessibilityLabel("Agent profile \(profile)")
            }
            permissionMenu
        }
    }

    private var composerSendActions: some View {
        HStack(alignment: .center, spacing: 8) {
            if window.settings.bool(for: .agentVoiceEnabled) || window.chatVoice.isActive(for: chatID) {
                ChatVoiceToggleButton(voice: window.chatVoice, chatID: chatID)
            }
            if session?.isRunning == true {
                Button {
                    window.stopChat(chatID)
                } label: {
                    Image(systemName: "stop.circle.fill").font(.title2)
                }
                .buttonStyle(.plain)
                .keyboardShortcut(".", modifiers: .command)
                .help("Stop (⌘.)")
                .accessibilityLabel("Stop")
            }
            Button {
                window.sendChat(chatID)
            } label: {
                Image(systemName: "arrow.up.circle.fill").font(.title2)
            }
            .buttonStyle(.plain)
            .foregroundStyle(.tint)
            .disabled(session.flatMap(window.chatPlaceProblem) != nil || composer.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                      && !((session?.pinnedContext.map(\.attachment) ?? []) + composer.attachments).contains(where: { $0.kind == .image }))
            .help(session?.isRunning == true
                  ? (session.map(window.willSteerChat) == true ? "Send into running reply (Return)" : "Queue follow-up (Return)")
                  : "Send (Return)")
            .accessibilityLabel(session?.isRunning == true
                                ? (session.map(window.willSteerChat) == true ? "Send into running reply" : "Queue follow-up")
                                : "Send")
        }
    }

    /// The permission level for the next message.
    private var permissionMenu: some View {
        Menu {
            if let session {
                ForEach(AgentPermissionLevel.allCases) { level in
                    Button {
                        window.chats.update(chatID) {
                            if $0.permission != level {
                                $0.permission = level
                                $0.sessionGrants.removeAll()
                            }
                        }
                    } label: {
                        if session.permission == level {
                            Label(level.displayName, systemImage: "checkmark")
                        } else {
                            Text(level.displayName)
                        }
                        Text(level.summary(on: session.provider, codexSandbox: window.configuredCodexSandbox))
                    }
                }
                Divider()
                Button("Permission Settings…") { window.showSettings(focusKey: SettingKey.agentPermissionLevel.rawValue) }
            }
        } label: {
            HStack(spacing: 4) {
                if let symbol = session?.permission.symbolName {
                    Image(systemName: symbol)
                }
                Text(session?.permission.shortName ?? "")
            }
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help("Permission: \(session.map { "\($0.permission.displayName) — \($0.permission.summary(on: $0.provider, codexSandbox: window.configuredCodexSandbox))" } ?? "")")
        .accessibilityLabel("Permission")
    }
}

/// One run's changed files below the message it ended after: each file expands to its diff,
/// and each change opens in its file. Reviewing is separate from whether a run is going.
private struct RunReviewCard: View {
    @ObservedObject private var models = AgentModelStore.shared
    let review: RunReview
    let chatID: SmartEntry.ID
    let isLatest: Bool
    @ObservedObject var window: WorkspaceWindowModel
    @StateObject private var state = CardState()

    private final class CardState: ObservableObject {
        @Published var revert: RunRevertRequest?
        @Published var showCommitPopover = false
        @Published var isAgentReviewExpanded = true
        @Published var explicitReviewSelection: AgentModelStore.ReviewModelChoice?
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                let count = review.changes.count
                Label(review.changesUnavailable ? "Changes unavailable" : "Changed \(count) \(count == 1 ? "file" : "files")",
                      systemImage: review.changesUnavailable ? "exclamationmark.triangle" : review.isReviewed ? "checkmark.circle" : "plus.forwardslash.minus")
                    .font(.callout.weight(.medium))
                    .lineLimit(1)
                if review.isReviewed {
                    Text("Reviewed")
                        .font(.caption)
                        .foregroundStyle(.paneSecondary)
                }
                Spacer(minLength: 8)
                if !review.changesUnavailable { reviewInMenu }
            }
            ForEach(review.changes) { change in
                fileRow(change)
            }
            if review.changesUnavailable {
                Text("Pre couldn’t compare the workspace after this turn. Check your files for edits.")
                    .font(.caption).foregroundStyle(.paneSecondary)
            } else if review.isTruncated {
                Text("The folder has more than 20,000 files; changes past those weren’t checked.")
                    .font(.caption).foregroundStyle(.paneSecondary)
            }
            actionsFooter
            if let agentReview = review.agentReview {
                Divider()
                agentReviewSection(agentReview)
            }
        }
        .padding(10)
        .paneCardSurface(cornerRadius: 8)
        .sheet(item: $state.revert) { request in
            RunRevertSheet(request: request) { choices in
                window.applyRevert(request.plans, choices: choices, reviewID: review.id, chatID: chatID)
            }
        }
    }

    private func startRevert(_ paths: Set<String>) {
        state.revert = RunRevertRequest(plans: window.planRevert(review, paths: paths), changes: review.changes)
    }

    @ViewBuilder
    private var actionsFooter: some View {
        let open = review.changes.filter { !review.revertedPaths.contains($0.path) }
        let commitRepo: GitWorkspace? = {
            guard !review.changesUnavailable, let repo = window.git,
                  (isLatest && !repo.status.changes.isEmpty) || state.showCommitPopover else { return nil }
            return repo
        }()
        let previous = window.chats.session(chatID)?.review(before: review.id)
        if !open.isEmpty || !review.isReviewed || commitRepo != nil || previous != nil {
            HStack(spacing: 8) {
                if let previous, !previous.changesUnavailable, !review.changesUnavailable {
                    Button("Stack Previous") {
                        window.stackPreviousRun(review.id, chatID: chatID)
                    }
                    .controlSize(.small)
                    .fixedSize()
                    .disabled(review.agentReview?.status == .running || previous.agentReview?.status == .running)
                    .help("Merge the previous run’s changes into this card, so both runs are reviewed, reverted and committed together")
                }
                if !open.isEmpty {
                    Button("Revert Run…") {
                        startRevert(Set(open.map(\.path)))
                    }
                    .controlSize(.small)
                    .fixedSize()
                    .help("Restore the files this run changed to their versions from before it")
                }
                if !review.isReviewed {
                    Button("Mark as Reviewed") {
                        window.chats.update(chatID) { $0.markReviewed(review.id) }
                    }
                    .controlSize(.small)
                    .fixedSize()
                    .help("Mark this run’s changes as reviewed without modifying any files")
                }
                Spacer(minLength: 0)
                if let repo = commitRepo {
                    Button("Commit…") {
                        state.showCommitPopover.toggle()
                    }
                    .controlSize(.small)
                    .fixedSize()
                    .help("Commit workspace changes")
                    .popover(isPresented: $state.showCommitPopover, arrowEdge: .bottom) {
                        RunCommitPopover(model: window, repo: repo) {
                            state.showCommitPopover = false
                            window.openLink(repo.changes)
                        }
                    }
                }
            }
            .padding(.top, 2)
        }
    }

    private var isChatFinished: Bool {
        window.chats.session(chatID)?.isFinished == true
    }

    private var reviewInSelection: (provider: ChatProvider, model: AgentModelOption)? {
        let avoiding: AgentModelStore.ReviewModelChoice? = window.chats.session(chatID).map { session in
            let effectiveModel = AgentModelChoice.resolve(
                chat: session.model,
                setting: window.modelSetting(session.provider)
            ) ?? AgentModelOption.defaultValue
            return AgentModelStore.ReviewModelChoice(provider: session.provider, model: effectiveModel)
        }
        return models.reviewInSelection(
            avoiding: avoiding,
            explicit: state.explicitReviewSelection
        )
    }

    private var hasVisibleReviewModel: Bool {
        [ChatProvider.claude, .codex, .antigravity].contains { provider in
            models.models(for: provider).contains { models.shows($0, for: provider) }
        }
    }

    private func reviewButtonLabel(_ selection: (provider: ChatProvider, model: AgentModelOption)?) -> String {
        guard let selection else { return "Review" }
        let modelLabel = ChatModelPicker.label(selection.model, nil, selection.provider)
        return "Review · \(modelLabel)"
    }

    private func reviewButtonHelp(_ selection: (provider: ChatProvider, model: AgentModelOption)?) -> String {
        guard let selection else { return "Choose a model to review this run’s changes" }
        let target = selection.model.isDefault
            ? selection.provider.shortName
            : "\(selection.provider.shortName) · \(selection.model.displayName)"
        if !isChatFinished && models.reviewInAutoSendBack {
            return "Review in \(target) and auto-send findings back to this chat"
        }
        return "Open a Plan chat in \(target) to review this run’s changes"
    }

    private func runReview(_ selection: (provider: ChatProvider, model: AgentModelOption)) {
        models.setReviewInSelection(provider: selection.provider, model: selection.model.value)
        if !isChatFinished && models.reviewInAutoSendBack {
            state.isAgentReviewExpanded = true
            window.startAutoReview(review, chatID: chatID, provider: selection.provider,
                                   model: selection.model.value, modelDisplayName: selection.model.displayName,
                                   autoApproveCommands: models.reviewInAutoApproveCommands)
        } else {
            window.reviewRunChanges(review, chatID: chatID, provider: selection.provider, model: selection.model.value)
        }
    }

    @ViewBuilder
    private var reviewInMenuItems: some View {
        if !isChatFinished {
            Toggle("Auto-send back to this chat", isOn: $models.reviewInAutoSendBack)
            Toggle("Auto-approve commands", isOn: $models.reviewInAutoApproveCommands)
                .disabled(!models.reviewInAutoSendBack)
            Divider()
        }
        ForEach([ChatProvider.claude, .codex, .antigravity], id: \.self) { provider in
            let choices = models.models(for: provider).filter { models.shows($0, for: provider) }
            if !choices.isEmpty {
                Section(provider.shortName) {
                    ForEach(choices) { model in
                        Button(model.displayName) {
                            state.explicitReviewSelection = AgentModelStore.ReviewModelChoice(
                                provider: provider, model: model.value
                            )
                            runReview((provider, model))
                        }
                    }
                }
            }
        }
    }

    private var reviewInMenu: some View {
        let selection = reviewInSelection
        return Group {
            if let selection {
                Menu {
                    reviewInMenuItems
                } label: {
                    Text(reviewButtonLabel(selection))
                        .lineLimit(1)
                        .truncationMode(.tail)
                } primaryAction: {
                    runReview(selection)
                }
            } else {
                Menu {
                    reviewInMenuItems
                } label: {
                    Text(reviewButtonLabel(nil))
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
        }
        .menuStyle(.button)
        .fixedSize()
        .disabled(selection == nil && !hasVisibleReviewModel)
        .help(reviewButtonHelp(selection))
        .accessibilityIdentifier("PreRunReviewButton")
        .task { await models.refreshCodexCatalog(codexHome: window.agentProfile?.configFolder(for: .codex)) }
    }

    @ViewBuilder
    private func agentReviewSection(_ agentReview: RunAgentReview) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Button {
                    state.isAgentReviewExpanded.toggle()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: state.isAgentReviewExpanded ? "chevron.down" : "chevron.right")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.paneSecondary)
                            .frame(width: 10)
                        agentReviewStatusIcon(agentReview)
                        Text(agentReviewTitle(agentReview))
                            .font(.callout.weight(.medium))
                            .lineLimit(1)
                            .truncationMode(.tail)
                        if let activity = agentReview.activity, !activity.isEmpty, agentReview.status == .running {
                            Text(activity)
                                .font(.caption)
                                .foregroundStyle(.paneSecondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        } else if agentReview.sentBack {
                            Text("Sent to chat")
                                .font(.caption)
                                .foregroundStyle(.paneSecondary)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                Spacer(minLength: 8)
                if agentReview.status == .running {
                    Button("Stop") { window.stopAutoReview(review.id, chatID: chatID) }
                        .controlSize(.small)
                } else if !isChatFinished, !agentReview.sentBack,
                          !agentReview.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Button("Send to Chat") { window.sendAutoReviewToChat(review.id, chatID: chatID) }
                        .controlSize(.small)
                }
            }
            if state.isAgentReviewExpanded {
                if let approval = window.reviewApprovals[review.id] {
                    HStack(spacing: 8) {
                        Image(systemName: "hand.raised")
                            .foregroundStyle(.orange)
                        Text("\(approval.toolName): \(approval.summary)")
                            .font(.caption)
                            .lineLimit(2)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Button("Allow") { window.answerReviewApproval(review.id, request: approval, decision: .approveOnce) }
                            .controlSize(.small)
                        Button("Deny") { window.answerReviewApproval(review.id, request: approval, decision: .deny) }
                            .controlSize(.small)
                    }
                    .padding(8)
                    .background(RoundedRectangle(cornerRadius: 6).fill(Color.orange.opacity(0.08)))
                }
                if !agentReview.text.isEmpty {
                    ChatReplyView(text: agentReview.text)
                        .environment(\.chatReplyMarkdown, agentReview.text)
                        .padding(.leading, 16)
                } else if agentReview.status == .running {
                    Text("Waiting for review…")
                        .font(.caption)
                        .foregroundStyle(.paneSecondary)
                        .padding(.leading, 16)
                }
                if agentReview.status == .failed, let error = agentReview.error, !error.isEmpty {
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .padding(.leading, 16)
                }
            }
        }
    }

    @ViewBuilder
    private func agentReviewStatusIcon(_ agentReview: RunAgentReview) -> some View {
        switch agentReview.status {
        case .running:
            ProgressView().controlSize(.mini)
        case .completed:
            Image(systemName: "checkmark.circle").foregroundStyle(.green)
        case .stopped:
            Image(systemName: "stop.circle").foregroundStyle(.paneSecondary)
        case .failed:
            Image(systemName: "xmark.octagon").foregroundStyle(.red)
        }
    }

    private func agentReviewTitle(_ agentReview: RunAgentReview) -> String {
        switch agentReview.status {
        case .running: "Reviewing in \(agentReview.modelName)…"
        case .completed: "Review · \(agentReview.modelName)"
        case .stopped: "Review stopped · \(agentReview.modelName)"
        case .failed: "Review failed · \(agentReview.modelName)"
        }
    }

    @ViewBuilder
    private func fileRow(_ change: RunFileChange) -> some View {
        let diffEntry = SmartEntry.runDiff(chatID: chatID, reviewID: review.id, path: change.path)
        Button {
            window.openLink(diffEntry, placement: .forClick, from: chatID)
        } label: {
            HStack(spacing: 6) {
                GitStatusLabel(code: "." + change.kind.code, compact: true)
                Text(change.path).lineLimit(1).truncationMode(.middle)
                if !change.isReported {
                    Text("observed during this run")
                        .font(.caption).foregroundStyle(.paneSecondary)
                        .help("The agent didn’t report this edit. A command it ran, a build or you may have made it.")
                }
                Spacer(minLength: 8)
                if review.revertedPaths.contains(change.path) {
                    Text("Reverted").font(.caption).foregroundStyle(.paneSecondary)
                }
                if change.hasDiff {
                    Text("+\(change.added)").foregroundStyle(.green)
                    Text("−\(change.removed)").foregroundStyle(.red)
                }
            }
            .font(.callout)
            .padding(.vertical, 2)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button("Open as Popup") { window.openLink(diffEntry, placement: .popup, from: chatID) }
            Button("Open in Pane") { window.openLink(diffEntry, placement: .pane, from: chatID) }
            Button("Open to the Right") { window.openLink(diffEntry, placement: .split(.right), from: chatID) }
            if change.kind != .deleted {
                Divider()
                Button("Open File") { window.openRunChange(change.path, line: change.hunks.first?.focusLine ?? 1) }
            }
            Divider()
            Button("Revert File…") { startRevert([change.path]) }
                .disabled(review.revertedPaths.contains(change.path))
        }
        .accessibilityLabel("\(change.path), \(change.kind.rawValue)\(change.isReported ? "" : ", observed during this run")\(review.revertedPaths.contains(change.path) ? ", reverted" : "")")
    }
}

extension SmartEntry {
    static let runDiffPrefix = "run-diff/"
    static let runDiffDetail = "Run Changes"

    struct RunDiffRef: Equatable {
        let chatID: SmartEntry.ID
        let reviewID: UUID
        let path: String
    }

    static func runDiff(chatID: SmartEntry.ID, reviewID: UUID, path: String) -> SmartEntry {
        SmartEntry(
            id: "\(runDiffPrefix)\(chatID)/\(reviewID.uuidString)/\(path)",
            kind: .diff,
            title: path,
            detail: runDiffDetail
        )
    }

    static func parseRunDiff(_ id: SmartEntry.ID) -> RunDiffRef? {
        guard id.hasPrefix(runDiffPrefix) else { return nil }
        let parts = id.split(separator: "/", maxSplits: 3, omittingEmptySubsequences: false)
        guard parts.count == 4, parts[0] == "run-diff",
              !parts[1].isEmpty,
              let reviewID = UUID(uuidString: String(parts[2])),
              !parts[3].isEmpty else { return nil }
        return RunDiffRef(chatID: String(parts[1]), reviewID: reviewID, path: String(parts[3]))
    }
}

/// Popup or pane view showing one file's snapshot diff from a chat run's Changes card.
struct RunChangeDiffView: View {
    let chatID: SmartEntry.ID
    let reviewID: UUID
    let path: String
    let entryID: SmartEntry.ID
    @ObservedObject var window: WorkspaceWindowModel
    @StateObject private var state = ViewState()
    @StateObject private var outlineController = DiffOutlineController()

    @MainActor private final class ViewState: ObservableObject {
        @Published var revert: RunRevertRequest?
        let findController = SegmentedFindController()
        private var cachedDiff: (hunks: [DiffHunk], document: SplitDiffDocument)?

        func document(for hunks: [DiffHunk]) -> SplitDiffDocument {
            // Stacking runs can change the hunks without changing the review ID or path.
            if let cachedDiff, cachedDiff.hunks == hunks { return cachedDiff.document }
            let document = SplitDiffDocument.parse(hunks.map(\.text).joined(separator: "\n"), insideFile: true)
            cachedDiff = (hunks, document)
            return document
        }
    }

    private var review: RunReview? {
        window.chats.session(chatID)?.reviews.first(where: { $0.id == reviewID })
    }

    var body: some View {
        if let review, let index = review.changes.firstIndex(where: { $0.path == path }) {
            let change = review.changes[index]
            let isReverted = review.revertedPaths.contains(change.path)
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 8) {
                    GitStatusLabel(code: "." + change.kind.code, compact: true)
                    Text(change.path)
                        .font(.callout.weight(.medium))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if !change.isReported {
                        Text("observed during this run")
                            .font(.caption)
                            .foregroundStyle(.paneSecondary)
                            .help("The agent didn’t report this edit. A command it ran, a build or you may have made it.")
                    }
                    if isReverted {
                        Text("Reverted")
                            .font(.caption)
                            .foregroundStyle(.paneSecondary)
                    }
                    if change.hasDiff {
                        Text("+\(change.added)").font(.callout).foregroundStyle(.green)
                        Text("−\(change.removed)").font(.callout).foregroundStyle(.red)
                    }
                    Spacer(minLength: 8)
                    if review.changes.count > 1 {
                        HStack(spacing: 2) {
                            Text("\(index + 1) / \(review.changes.count)")
                                .font(.caption)
                                .foregroundStyle(.paneSecondary)
                                .monospacedDigit()
                                .padding(.trailing, 4)
                            Button {
                                navigate(in: review, to: index - 1)
                            } label: {
                                Image(systemName: "chevron.left")
                            }
                            .buttonStyle(FlatToolbarButtonStyle())
                            .disabled(index <= 0)
                            .help(index > 0 ? "Previous: \(review.changes[index - 1].path)" : "Previous Changed File")
                            .accessibilityLabel("Previous Changed File")
                            Button {
                                navigate(in: review, to: index + 1)
                            } label: {
                                Image(systemName: "chevron.right")
                            }
                            .buttonStyle(FlatToolbarButtonStyle())
                            .disabled(index >= review.changes.count - 1)
                            .help(index < review.changes.count - 1 ? "Next: \(review.changes[index + 1].path)" : "Next Changed File")
                            .accessibilityLabel("Next Changed File")
                        }
                    }
                    if !isReverted {
                        Button("Revert File…") {
                            state.revert = RunRevertRequest(
                                plans: window.planRevert(review, paths: [change.path]),
                                changes: review.changes
                            )
                        }
                        .controlSize(.small)
                        .help("Restore \(change.path) to its version from before this run")
                    }
                    if change.kind != .deleted {
                        Button("Open File") {
                            window.openRunChange(change.path, line: change.hunks.first?.focusLine ?? 1, placement: .forClick)
                        }
                        .controlSize(.small)
                        .help("Open \(change.path) in the editor")
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                Divider()
                if change.hunks.isEmpty {
                    Text(change.hasDiff ? "No textual differences." : "A text version wasn’t available for this comparison.")
                        .font(.callout)
                        .foregroundStyle(.paneSecondary)
                        .padding(12)
                    Spacer()
                } else {
                    searchableDiff(change)
                }
            }
            .onChange(of: outlineController.scrollRequest) {
                if case .runFile(let targetPath) = outlineController.pendingTarget,
                   let targetIndex = review.changes.firstIndex(where: { $0.path == targetPath }) {
                    navigate(in: review, to: targetIndex)
                }
            }
            .onAppear { outlineController.update(from: review, currentPath: path) }
            .onChange(of: review.changes.count) { outlineController.update(from: review, currentPath: path) }
            .registerDiffOutline(outlineController, entryID: entryID, in: window)
            .sheet(item: $state.revert) { request in
                RunRevertSheet(request: request) { choices in
                    window.applyRevert(request.plans, choices: choices, reviewID: review.id, chatID: chatID)
                }
            }
        } else {
            ContentUnavailableView(
                "Change Unavailable",
                systemImage: "plus.forwardslash.minus",
                description: Text("This run’s change record is no longer available.")
            )
        }
    }

    private func searchableDiff(_ change: RunFileChange) -> some View {
        let findController = state.findController
        let document = state.document(for: change.hunks)
        let open: ((Int) -> Void)? = change.kind == .deleted ? nil : { index in
            window.openRunChange(change.path, line: change.hunks[index].focusLine, placement: .forClick)
        }
        return GeometryReader { geometry in
            let layout: DiffLayoutMode = DiffLayoutMode.from(window.settings) == .split
                && geometry.size.width >= DiffLayoutMode.splitMinimumWidth ? .split : .unified
            SearchableSplitDiffContent(
                window: window, filePath: change.path,
                document: document, layout: layout, title: "Find in Diff",
                items: SplitDiffSegmentID.scrollItems(document, layout: layout),
                prefersFileOutline: nil, openInContext: open,
                findController: findController, findState: findController.findState,
                outlineController: outlineController
            )
        }
        .registerPaneFind(findController, entryID: entryID, in: window)
    }

    private func navigate(in review: RunReview, to targetIndex: Int) {
        guard review.changes.indices.contains(targetIndex) else { return }
        let next = SmartEntry.runDiff(chatID: chatID, reviewID: review.id, path: review.changes[targetIndex].path)
        window.showRunChangeDiff(replacing: entryID, with: next)
    }
}

private struct RunCommitPopover: View {
    @ObservedObject var model: WorkspaceWindowModel
    let repo: GitWorkspace
    let openChanges: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("Commit")
                    .font(.headline)
                Text(repo.status.branch)
                    .font(.caption)
                    .foregroundStyle(.paneSecondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 8)
                Button("Open Changes") { openChanges() }
                    .buttonStyle(.link)
                    .font(.caption)
            }
            if let error = model.gitActionError {
                HStack(alignment: .firstTextBaseline) {
                    Label(error, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.red)
                        .font(.caption)
                        .popupSafeTextSelection()
                    Spacer()
                    Button("Dismiss") { model.gitActionError = nil }
                        .buttonStyle(.borderless)
                        .font(.caption)
                }
            }
            GitCommitBox(model: model, repo: repo, autoFocus: true)
        }
        .padding(12)
        .frame(width: 360)
    }
}

private struct ChatAttachmentPill: View {
    enum Style {
        case suggested
        case included
        case pinned(fromOpenPane: Bool)
        case sent
    }

    let attachment: ChatAttachment
    var style: Style = .sent
    var action: (() -> Void)?
    var remove: (() -> Void)?

    private var isSuggested: Bool {
        if case .suggested = style { return true }
        return false
    }

    private var isPinned: Bool {
        if case .pinned = style { return true }
        return false
    }

    var body: some View {
        HStack(spacing: 0) {
            if let action {
                Button(action: action) { label.contentShape(Rectangle()) }
                    .buttonStyle(.plain)
                    .accessibilityLabel(actionAccessibilityLabel)
                    .help(actionHelp)
            } else {
                label.help(attachment.path ?? attachment.title)
            }
            if let remove {
                Button(action: remove) {
                    Image(systemName: "xmark.circle.fill")
                        .padding(.trailing, 8)
                        .padding(.vertical, 3)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(.paneSecondary)
                .accessibilityLabel("Remove \(attachment.title)")
                .help("Remove from chat context")
            }
        }
        .font(.callout)
        .foregroundStyle(isSuggested ? .secondary : .primary)
        .background(Capsule().fill(Color.secondary.opacity(isSuggested ? 0.05 : 0.15)))
        .overlay {
            if isSuggested {
                Capsule()
                    .strokeBorder(Color.secondary.opacity(0.55), style: StrokeStyle(lineWidth: 1, dash: [3, 2]))
                    .allowsHitTesting(false)
            }
        }
    }

    private var actionAccessibilityLabel: String {
        switch style {
        case .suggested: "Include " + attachment.title
        case .included: "Pin " + attachment.title
        case .pinned(let fromOpenPane): (fromOpenPane ? "Exclude " : "Unpin ") + attachment.title
        case .sent: attachment.title
        }
    }

    private var actionHelp: String {
        let hint: String
        switch style {
        case .suggested: hint = "Not included — click to attach to this chat"
        case .included: hint = "Included in next message — click to pin to this chat"
        case .pinned(let fromOpenPane):
            hint = fromOpenPane ? "Included in this chat — click to exclude" : "Pinned to this chat — click to include for next message only"
        case .sent: hint = attachment.title
        }
        return attachment.path.map { hint + "\n" + $0 } ?? hint
    }

    private var label: some View {
        HStack(spacing: 4) {
            if attachment.kind == .image, let path = attachment.path, let image = NSImage(contentsOfFile: path) {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: 16, height: 16)
                    .clipShape(RoundedRectangle(cornerRadius: 3))
            } else {
                Image(systemName: symbol)
            }
            Text(attachment.title).lineLimit(1)
            if isPinned {
                Image(systemName: "pin.fill")
                    .font(.caption2)
                    .foregroundStyle(.paneSecondary)
            }
        }
        .padding(.leading, 8)
        .padding(.trailing, remove == nil ? 8 : 4)
        .padding(.vertical, 3)
    }

    private var symbol: String {
        switch attachment.kind {
        case .file: "doc.text"
        case .selection: "text.cursor"
        case .findResults: "magnifyingglass"
        case .problems: "exclamationmark.triangle"
        case .changes: "plus.forwardslash.minus"
        case .reviewComment: "text.bubble"
        case .terminal: "terminal"
        case .build: "hammer"
        case .check: "xmark.octagon"
        case .helpTopic: "book"
        case .pane: "macwindow"
        case .image: "photo"
        }
    }
}

/// A sent message's pasted images, as thumbnails; click one to open it in the default viewer.
private struct ChatMessageImages: View {
    let attachments: [ChatAttachment]

    var body: some View {
        if !attachments.isEmpty {
            HStack(spacing: 6) {
                ForEach(attachments) { attachment in
                    if let path = attachment.path, let image = NSImage(contentsOfFile: path) {
                        Button {
                            NSWorkspace.shared.open(URL(fileURLWithPath: path))
                        } label: {
                            Image(nsImage: image)
                                .resizable()
                                .aspectRatio(contentMode: .fit)
                                .frame(maxWidth: 240, maxHeight: 160)
                                .clipShape(RoundedRectangle(cornerRadius: 8))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(attachment.title)
                        .help(attachment.title)
                    }
                }
            }
        }
    }
}

private struct ChatSkillPill: View {
    let name: String
    var description: String? = nil
    /// Set when only another provider's CLI can load this skill: dimmed and not sent.
    var unavailableOwner: ChatProvider? = nil
    var remove: (() -> Void)? = nil

    var body: some View {
        HStack(spacing: 0) {
            HStack(spacing: 4) {
                Image(systemName: "sparkles")
                Text(name).lineLimit(1)
            }
            .padding(.leading, 8)
            .padding(.trailing, remove == nil ? 8 : 4)
            .padding(.vertical, 3)
            .help(unavailableOwner.map { "Only available in \($0.displayName); not sent with this model" }
                ?? (description?.isEmpty == false ? description! : "Skill: \(name)"))
            .opacity(unavailableOwner == nil ? 1 : 0.45)
            .strikethrough(unavailableOwner != nil)
            if let remove {
                Button(action: remove) {
                    Image(systemName: "xmark.circle.fill")
                        .padding(.trailing, 8)
                        .padding(.vertical, 3)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(.paneSecondary)
                .accessibilityLabel("Remove skill \(name)")
                .help("Remove skill from this chat")
            }
        }
        .font(.callout)
        .background(Capsule().fill(Color.accentColor.opacity(0.12)))
    }
}

private struct ChatMessageView: View {
    let message: ChatMessage
    let reuse: (ChatAttachment) -> Void
    @StateObject private var state = MessageViewState()

    private final class MessageViewState: ObservableObject {
        @Published var showOriginalPrompt = false
    }

    var body: some View {
        switch message.role {
        case .user:
            VStack(alignment: .trailing, spacing: 6) {
                ChatMessageImages(attachments: message.attachments.filter { $0.kind == .image })
                if let displayText = message.displayText, !displayText.isEmpty {
                    ChatFindText(text: displayText)
                        .font(.callout)
                        .foregroundStyle(.paneSecondary)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(RoundedRectangle(cornerRadius: 12).fill(Color.primary.opacity(0.06)))
                        .contentShape(RoundedRectangle(cornerRadius: 12))
                        .contextMenu {
                            Button("Show Original Prompt") { state.showOriginalPrompt = true }
                        }
                        .popover(isPresented: $state.showOriginalPrompt, arrowEdge: .bottom) {
                            VStack(alignment: .leading, spacing: 8) {
                                Text("Original Prompt")
                                    .font(.callout.weight(.medium))
                                ScrollView {
                                    Text(message.text)
                                        .font(.callout)
                                        .textSelection(.enabled)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                }
                                .frame(maxHeight: 220)
                            }
                            .padding(12)
                            .frame(width: 360)
                        }
                } else if !message.text.isEmpty {
                    ChatFindText(text: message.text)
                        .textSelection(.enabled)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(RoundedRectangle(cornerRadius: 12).fill(Color.accentColor.opacity(0.15)))
                }
                if !message.skills.isEmpty || !message.attachments.isEmpty || message.helpTopic != nil {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(message.skills, id: \.self) { skill in
                                ChatSkillPill(name: skill)
                            }
                            ForEach(message.attachments) { attachment in
                                ChatAttachmentPill(attachment: attachment)
                                    .contextMenu { Button("Use Again") { reuse(attachment) } }
                            }
                            if let topic = message.helpTopic {
                                ChatAttachmentPill(attachment: ChatAttachment(kind: .helpTopic, title: "Help: " + topic, text: ""))
                            }
                        }
                        .foregroundStyle(.paneSecondary)
                    }
                    .defaultScrollAnchor(.trailing)
                }
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
        case .assistant:
            let visible = VoiceReplyExtraction.extract(from: message.text).visible
            ChatReplyView(text: visible)
            .environment(\.chatReplyMarkdown, visible)
            .frame(maxWidth: .infinity, alignment: .leading)
        case .notice, .activity:
            ChatFindText(text: message.text)
                .font(.callout)
                .foregroundStyle(.paneSecondary)
                .textSelection(.enabled)
        }
    }
}

/// An assistant reply: block Markdown, code and display equations. Runs of paragraphs,
/// headings, list items and display equations share one text view so a selection can span
/// them; tables, code and rules sit between those runs.
private struct ChatReplyView: View {
    let text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(Self.parts(text).enumerated()), id: \.offset) { _, part in
                switch part {
                case .prose(let items):
                    ChatProseRun(items: items)
                case .block(let block):
                    self.block(block)
                case let .code(language, code):
                    ChatCodeBlock(language: language, code: code)
                }
            }
        }
    }

    private enum Part {
        case prose([ChatProseItem])
        case block(ChatMarkdownBlock)
        case code(language: String?, text: String)
    }

    private static func parts(_ text: String) -> [Part] {
        var parts: [Part] = []
        func appendProse(_ item: ChatProseItem) {
            if case .prose(var run) = parts.last {
                run.append(item)
                parts[parts.count - 1] = .prose(run)
            } else {
                parts.append(.prose([item]))
            }
        }
        for segment in ChatSegment.parse(text) {
            switch segment {
            case .prose(let prose):
                for block in ChatMarkdownBlock.parse(prose) {
                    switch block {
                    case .paragraph, .heading, .listItem: appendProse(.block(block))
                    case .table, .code, .rule: parts.append(.block(block))
                    }
                }
            case let .code(language, code):
                parts.append(.code(language: language, text: code))
            case .math(let latex):
                appendProse(.math(latex))
            }
        }
        return parts
    }

    @ViewBuilder
    private func block(_ block: ChatMarkdownBlock) -> some View {
        switch block {
        case let .table(header, rows):
            ChatTableBlock(header: header, rows: rows)
        case let .code(text):
            ChatCodeBlock(language: nil, code: text)
        case .rule:
            Divider().padding(.vertical, 4)
        case .paragraph, .heading, .listItem:
            EmptyView()
        }
    }
}

private struct ChatTableBlock: View {
    let header: [AttributedString]
    let rows: [[AttributedString]]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Table").font(.caption).foregroundStyle(.paneSecondary)
                Spacer()
                Button {
                    ChatTableCopy.copy(header: header, rows: rows)
                } label: {
                    Label("Copy", systemImage: "doc.on.doc")
                }
                .buttonStyle(.borderless)
                .font(.caption)
                .help("Copy Table")
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            Divider()
            ScrollView(.horizontal) {
                ChatTableText(header: header, rows: rows)
                    .padding(10)
            }
        }
        .background(RoundedRectangle(cornerRadius: 8).strokeBorder(.separator))
    }
}

/// The window's languages (built-in plus user and workspace definitions) and settings, so chat
/// code blocks color like the editor.
struct ChatSyntax {
    var registry: SyntaxRegistry = .builtIn
    var settings = ResolvedSettings()
}

private struct ChatSyntaxKey: EnvironmentKey {
    static let defaultValue = ChatSyntax()
}

extension EnvironmentValues {
    var chatSyntax: ChatSyntax {
        get { self[ChatSyntaxKey.self] }
        set { self[ChatSyntaxKey.self] = newValue }
    }
}

private struct ChatCodeBlock: View {
    let language: String?
    let code: String
    /// Re-colors the block when the editor theme changes.
    @ObservedObject private var syntax = SyntaxPreferences.shared

    @Environment(\.chatSyntax) private var chatSyntax

    /// The code colored like the editor when the fence names a known language (`swift`, `ts`).
    private var styled: AttributedString {
        let name = language?.split(whereSeparator: \.isWhitespace).first.map(String.init) ?? ""
        guard let grammar = chatSyntax.registry.named(name) else { return AttributedString(code) }
        let palette = syntax.palette(forThemeName: chatSyntax.settings.editorSettings(forLanguage: grammar.id).theme)
        let colored = NSMutableAttributedString(string: code)
        grammar.enumerate(code, in: chatSyntax.registry) { kind, range in
            if let color = palette[kind] { colored.addAttribute(.foregroundColor, value: color, range: range) }
        }
        return (try? AttributedString(colored, including: \.appKit)) ?? AttributedString(code)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(language ?? "code").font(.caption).foregroundStyle(.paneSecondary)
                Spacer()
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(code, forType: .string)
                } label: {
                    Label("Copy", systemImage: "doc.on.doc")
                }
                .buttonStyle(.borderless)
                .font(.caption)
                .help("Copy Code")
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            Divider()
            ScrollView(.horizontal) {
                Text(styled)
                    .font(.system(.body, design: .monospaced))
                    .textSelection(.enabled)
                    .padding(10)
            }
        }
        .paneCardSurface(cornerRadius: 8)
    }
}

/// A provider that can't run in this window (Claude Code without a main folder): fails each turn with why.
struct UnavailableChatAdapter: ChatAdapter {
    let provider: ChatProvider
    let message: String

    func stream(_ request: ChatTurnRequest) -> AsyncStream<AgentEvent> {
        AsyncStream { continuation in
            continuation.yield(.failed(kind: .other, message: message))
            continuation.finish()
        }
    }
}

/// Remembers the models each agent CLI last reported, so the picker lists what the installed
/// tool offers. Until a first run reports them, Claude's aliases stand in.
@MainActor
final class AgentModelStore: ObservableObject {
    static let shared = AgentModelStore()
    @Published private var catalogs: [ChatProvider: [AgentModelOption]] = [:]

    @Published private var hidden: [ChatProvider: Set<String>] = [:]
    /// Sticky toggle in the Review split button's menu: when on, runs the review inline and sends
    /// findings back to the origin chat instead of opening a separate Plan chat.
    @Published var reviewInAutoSendBack: Bool {
        didSet { UserDefaults.standard.set(reviewInAutoSendBack, forKey: Self.reviewInAutoKey) }
    }
    /// Sticky toggle in the Review split button's menu: when on, an inline auto-review's command
    /// approval requests are allowed automatically; edits and other tools still wait on the card.
    @Published var reviewInAutoApproveCommands: Bool {
        didSet { UserDefaults.standard.set(reviewInAutoApproveCommands, forKey: Self.reviewInAutoApproveCommandsKey) }
    }
    struct ReviewModelChoice: Codable, Equatable, Sendable {
        var provider: ChatProvider
        var model: String
    }

    /// Up to the two most recently used selections for the Review split button, most recent first.
    @Published var reviewInRecent: [ReviewModelChoice] {
        didSet {
            if let data = try? JSONEncoder().encode(reviewInRecent) {
                UserDefaults.standard.set(data, forKey: Self.reviewInRecentKey)
            }
        }
    }

    private static let reviewInAutoKey = "PreReviewInAutoSendBack"
    private static let reviewInAutoApproveCommandsKey = "PreReviewInAutoApproveCommands"
    private static let reviewInRecentKey = "PreReviewInRecentModels"

    func setReviewInSelection(provider: ChatProvider, model: String) {
        let choice = ReviewModelChoice(provider: provider, model: model)
        let updated = Array(([choice] + reviewInRecent.filter { $0 != choice }).prefix(2))
        guard updated != reviewInRecent else { return }
        reviewInRecent = updated
    }

    /// Resolves the Review button's provider/model against visible catalog entries.
    /// Respects an explicit card override; otherwise returns the most recent of the last two
    /// saved review models that differs from `avoiding`, or `nil` until the user picks one.
    func reviewInSelection(avoiding: ReviewModelChoice? = nil,
                           explicit: ReviewModelChoice? = nil) -> (provider: ChatProvider, model: AgentModelOption)? {
        let providers: [ChatProvider] = [.claude, .codex, .antigravity]

        func visibleMatch(for choice: ReviewModelChoice) -> (provider: ChatProvider, model: AgentModelOption)? {
            guard providers.contains(choice.provider) else { return nil }
            let visible = models(for: choice.provider).filter { shows($0, for: choice.provider) }
            guard let match = visible.first(where: { $0.value == choice.model }) else { return nil }
            return (choice.provider, match)
        }

        if let explicit, let match = visibleMatch(for: explicit) {
            return match
        }

        for saved in reviewInRecent where saved != avoiding {
            if let match = visibleMatch(for: saved) {
                return match
            }
        }

        return nil
    }

    private func saveHidden(_ values: Set<String>, for provider: ChatProvider) {
        guard hidden[provider] != values else { return }
        hidden[provider] = values
        UserDefaults.standard.set(values.sorted(), forKey: "PreHiddenModels." + provider.rawValue)
    }

    func shows(_ model: AgentModelOption, for provider: ChatProvider) -> Bool {
        hidden[provider]?.contains(model.value) != true
    }

    func setShown(_ shown: Bool, model: AgentModelOption, provider: ChatProvider) {
        var values = hidden[provider] ?? []
        if shown { values.remove(model.value) } else { values.insert(model.value) }
        saveHidden(values, for: provider)
    }

    private func reconcile(_ options: [AgentModelOption], for provider: ChatProvider) {
        if let values = hidden[provider] {
            saveHidden(values.intersection(options.map(\.value)), for: provider)
        }
    }

    private static func key(_ provider: ChatProvider) -> String { "PreAgentModels.\(provider.rawValue)" }

    private init() {
        reviewInAutoSendBack = UserDefaults.standard.bool(forKey: Self.reviewInAutoKey)
        reviewInAutoApproveCommands = UserDefaults.standard.bool(forKey: Self.reviewInAutoApproveCommandsKey)
        if let data = UserDefaults.standard.data(forKey: Self.reviewInRecentKey),
           let decoded = try? JSONDecoder().decode([ReviewModelChoice].self, from: data) {
            reviewInRecent = Array(decoded.prefix(2))
        } else {
            reviewInRecent = []
        }
        for provider in ChatProvider.allCases {
            hidden[provider] = Set(UserDefaults.standard.stringArray(forKey: "PreHiddenModels." + provider.rawValue) ?? [])
            if let data = UserDefaults.standard.data(forKey: Self.key(provider)),
               let models = try? JSONDecoder().decode([AgentModelOption].self, from: data) {
                catalogs[provider] = models
            }
        }
    }

    func models(for provider: ChatProvider) -> [AgentModelOption] {
        catalogs[provider] ?? AgentModelOption.builtInModels(for: provider)
    }

    /// Reads `models_cache.json` from `codexHome` (the window's profile), else `CODEX_HOME`, else `~/.codex`.
    func refreshCodexCatalog(codexHome: String? = nil) async {
        let environment = await AppEnvironmentStore.shared.environment()
        let home = (codexHome ?? environment["CODEX_HOME"]).flatMap { $0.isEmpty ? nil : $0 }
            .map { URL(filePath: ($0 as NSString).expandingTildeInPath) }
            ?? FileManager.default.homeDirectoryForCurrentUser.appending(path: ".codex")
        let cache = home.appending(path: "models_cache.json")
        let models = await Task.detached(priority: .utility) { () -> [AgentModelOption]? in
            guard let data = try? Data(contentsOf: cache) else { return nil }
            return AgentModelOption.decodedCodexCatalog(from: data)
        }.value
        guard !Task.isCancelled else { return }
        if models == nil, !FileManager.default.fileExists(atPath: cache.path) {
            // This account (profile) has no catalog yet: don't keep offering another account's
            // models. Hidden choices stay as they are.
            catalogs[.codex] = nil
            UserDefaults.standard.removeObject(forKey: Self.key(.codex))
            return
        }
        guard let models else { return }
        let options = AgentModelOption.builtInModels(for: .codex) + models
        update(options, for: .codex)
    }

    private static func binaryKey(_ provider: AgentProvider) -> String { "PreModelsBinary.\(provider.rawValue)" }

    /// Claude Code and Antigravity report their models only when a chat runs, so after a CLI update
    /// the saved list is stale until the next message. When the CLI's binary changed since the last
    /// check, asks it for the list without a prompt: Claude through the zero-turn usage read (its
    /// `initialize` reply carries the models), Antigravity through `agy models`.
    func refreshCatalogAfterUpdate(of chatProvider: ChatProvider, using window: WorkspaceWindowModel) async {
        guard let provider = chatProvider.agentProvider else { return }
        let profile = window.agentProfile
        // `agy models` takes no config folder, so it can't list a profile's own account.
        if provider == .antigravity, profile?.arguments(for: provider).isEmpty == false { return }
        let environment = await window.agentEnvironment(for: provider, profile: profile)()
        guard !Task.isCancelled,
              let binary = ShellEnvironment.resolveExecutable(named: window.agentExecutable(chatProvider), in: environment)?
                .resolvingSymlinksInPath(),
              let modified = try? FileManager.default.attributesOfItem(atPath: binary.path)[.modificationDate] as? Date
        else { return }
        let stamp = "\(binary.path)@\(modified.timeIntervalSince1970)"
        guard UserDefaults.standard.string(forKey: Self.binaryKey(provider)) != stamp else { return }
        switch provider {
        case .claude:
            // Later usage reads report the models too, so a failed one needs no retry here.
            UserDefaults.standard.set(stamp, forKey: Self.binaryKey(provider))
            window.refreshAgentUsage(for: .claude, trigger: .manual)
        case .antigravity:
            let request = ProcessRequest(executable: binary.path, arguments: ["models"],
                                         workingDirectory: window.mainFolder ?? FileManager.default.homeDirectoryForCurrentUser,
                                         environment: environment)
            // Not tied to the view that asked: closing the picker shouldn't drop the answer.
            Task {
                let result = await ProcessRunner.shared.run(request, timeout: 15)
                let models = AgentModelOption.antigravityModels(fromList: String(decoding: result.stdout, as: UTF8.self))
                // Offline or signed out: keep the old stamp, so the next look asks again.
                guard result.outcome.isSuccess, !models.isEmpty else { return }
                update(models, for: .antigravity)
                UserDefaults.standard.set(stamp, forKey: Self.binaryKey(provider))
            }
        case .codex:
            break
        }
    }

    func update(_ models: [AgentModelOption], for provider: ChatProvider) {
        guard !models.isEmpty, catalogs[provider] != models else { return }
        reconcile(models, for: provider)
        catalogs[provider] = models
        UserDefaults.standard.set(try? JSONEncoder().encode(models), forKey: Self.key(provider))
    }
}

/// Responsive SwiftUI `Layout` for the chat composer: places `[+]`, the message field,
/// model/permission pickers, and stop/send buttons on one row when wide enough, or stacks the
/// full-width message field above the controls when narrow — preserving view identity and focus.
private struct ChatComposerLayout: Layout {
    var geometry = ChatComposerGeometry()

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard subviews.count == 4 else { return .zero }
        let addSize = subviews[0].sizeThatFits(.unspecified)
        let pickersIdeal = subviews[2].sizeThatFits(.unspecified)
        let sendSize = subviews[3].sizeThatFits(.unspecified)
        let width: CGFloat
        if let proposedWidth = proposal.width, proposedWidth.isFinite {
            width = proposedWidth
        } else {
            let fieldIdeal = subviews[1].sizeThatFits(.unspecified)
            width = addSize.width + fieldIdeal.width + pickersIdeal.width + sendSize.width + geometry.spacing * 3
        }
        return compute(width: width, subviews: subviews, addSize: addSize, pickersIdeal: pickersIdeal, sendSize: sendSize).totalSize
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 4 else { return }
        let addSize = subviews[0].sizeThatFits(.unspecified)
        let pickersIdeal = subviews[2].sizeThatFits(.unspecified)
        let sendSize = subviews[3].sizeThatFits(.unspecified)
        let layout = compute(width: bounds.width, subviews: subviews, addSize: addSize, pickersIdeal: pickersIdeal, sendSize: sendSize)

        let frames = [layout.addFrame, layout.fieldFrame, layout.pickersFrame, layout.sendFrame]
        for (subview, frame) in zip(subviews, frames) {
            subview.place(
                at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                anchor: .topLeading,
                proposal: ProposedViewSize(width: frame.width, height: frame.height)
            )
        }
    }

    private func compute(
        width: CGFloat,
        subviews: Subviews,
        addSize: CGSize,
        pickersIdeal: CGSize,
        sendSize: CGSize
    ) -> ChatComposerGeometry.Layout {
        geometry.layout(
            containerWidth: width,
            addSize: addSize,
            pickersIdealSize: pickersIdeal,
            sendSize: sendSize,
            measureField: { subviews[1].sizeThatFits(ProposedViewSize(width: $0, height: nil)) },
            measurePickers: { subviews[2].sizeThatFits(ProposedViewSize(width: $0, height: nil)) }
        )
    }
}

/// The composer's model button ("Opus 5.5 · High"): a popover with the CLI's models and a
/// thinking-effort slider. The choice applies from the next message on, also mid-chat.
private struct ChatModelPicker: View {
    @ObservedObject var window: WorkspaceWindowModel
    @ObservedObject var composer: ChatComposer
    let session: ChatSession
    let composerSpace: String
    let onFrameChange: (CGRect) -> Void
    let onToggle: () -> Void
    @ObservedObject private var store = AgentModelStore.shared

    var body: some View {
        let current = window.chatModel(session)
        Button(action: onToggle) {
            // Sized for the widest effort of this model, so dragging the slider changes only the
            // text and doesn't jitter the message field.
            ZStack(alignment: .trailing) {
                ForEach(Self.labels(current.option, session.provider), id: \.self) {
                    Text($0).lineLimit(1).hidden()
                }
                Text(Self.label(current.option, current.effort, session.provider))
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
        }
        .buttonStyle(.borderless)
        .fixedSize(horizontal: false, vertical: true)
        .layoutPriority(-1)
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(composerSpace)) } action: { onFrameChange($0) }
        .help("Provider, model and thinking effort for the next message")
        .accessibilityLabel("Model: \(current.option.displayName), effort \(AgentModelOption.effortLabel(current.effort))")
        .task(id: composer.choosingModel) {
            if session.provider == .codex || (composer.choosingModel && session.canChangeProvider) {
                await store.refreshCodexCatalog(codexHome: window.agentProfile?.configFolder(for: .codex))
            }
            for provider in [ChatProvider.claude, .antigravity]
            where session.provider == provider || (composer.choosingModel && session.canChangeProvider) {
                await store.refreshCatalogAfterUpdate(of: provider, using: window)
            }
        }
    }
}

extension ChatModelPicker {
    /// "Opus 5.5 · High"; a CLI's default model shows the provider ("Claude").
    static func label(_ model: AgentModelOption, _ effort: String?, _ provider: ChatProvider) -> String {
        let name = model.isDefault && provider.agentProvider != nil ? provider.shortName : model.displayName
        return effort.map { "\(name) · \(AgentModelOption.effortLabel($0))" } ?? name
    }

    /// Every label the button can show for this model.
    static func labels(_ model: AgentModelOption, _ provider: ChatProvider) -> [String] {
        [label(model, nil, provider)] + model.effortLevels.map { label(model, $0, provider) }
    }
}

private struct ChatModelPopover: View {
    @ObservedObject var window: WorkspaceWindowModel
    let chatID: SmartEntry.ID
    let session: ChatSession
    @ObservedObject var store: AgentModelStore

    private final class PickerState: ObservableObject {
        @Published var configuring = false
        @Published var listHeight: CGFloat = 0
        @Published var topBarHeight: CGFloat = 32
        @Published var baseBottomBarHeight: CGFloat = 42
        @Published var effortHeight: CGFloat = 54
    }

    @StateObject private var state = PickerState()

    private static let maxPopoverHeight: CGFloat = 354
    private static let topScrollMargin: CGFloat = 10

    private var activeSession: ChatSession { window.chats.session(chatID) ?? session }

    /// Every provider before the first message; afterwards only the chat's own (it keeps its session).
    private func providers(for session: ChatSession) -> [ChatProvider] {
        if state.configuring { return [.claude, .codex, .antigravity] }
        guard session.canChangeProvider else { return [session.provider] }
        return [.claude, .codex, .antigravity]
    }

    private func models(for provider: ChatProvider, session: ChatSession, current: AgentModelOption) -> [AgentModelOption] {
        let models = store.models(for: provider)
        if state.configuring { return models }
        var choices = models.filter { store.shows($0, for: provider) }
        if provider == session.provider && !choices.contains(where: { $0.id == current.id }) {
            choices.insert(current, at: 0)
        }
        return choices
    }

    private func isCurrent(_ model: AgentModelOption, _ provider: ChatProvider,
                           session: ChatSession, current: AgentModelOption) -> Bool {
        provider == session.provider && model.value == current.value
    }

    var body: some View {
        let session = activeSession
        let resolved = window.chatModel(session)
        let current = resolved.option
        let effort = resolved.effort
        let stops: [String?] = [nil] + current.effortLevels.map(Optional.some)
        let visibleProviders = providers(for: session)
        let anyModelHasEffort = visibleProviders.contains { provider in
            models(for: provider, session: session, current: current).contains { !$0.effortLevels.isEmpty }
        }
        let showEffort = !state.configuring && !current.effortLevels.isEmpty
        // Keep the popover's total height steady when switching between models with and without effort:
        // applying maxHeight outside the safeAreaBars caps long lists to one height, and minHeight
        // reserves the effort controls' room on short lists that mix effort and non-effort models.
        let minPopoverHeight: CGFloat? = !state.configuring && anyModelHasEffort && !showEffort && state.listHeight > 0
            ? min(Self.maxPopoverHeight, state.topBarHeight + Self.topScrollMargin + state.listHeight
                  + state.baseBottomBarHeight + state.effortHeight)
            : nil

        ScrollView {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(visibleProviders.filter { !models(for: $0, session: session, current: current).isEmpty }, id: \.self) { provider in
                    Text(provider.displayName)
                        .font(.headline)
                        .padding(.top, provider == visibleProviders.first ? 0 : 8)
                    ForEach(models(for: provider, session: session, current: current)) { model in
                        if state.configuring {
                            Toggle(isOn: Binding(
                                get: { store.shows(model, for: provider) },
                                set: { store.setShown($0, model: model, provider: provider) })) {
                                Text(model.displayName)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .toggleStyle(.switch)
                            .controlSize(.small)
                            .padding(.vertical, 3)
                        } else {
                            modelButton(model, provider: provider, session: session, current: current)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 14)
            .padding(.bottom, 10)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { if state.listHeight != $0 { state.listHeight = $0 } }
        }
        .contentMargins(.top, Self.topScrollMargin, for: .scrollContent)
        .scrollEdgeEffectStyle(.soft, for: .vertical)
        .safeAreaBar(edge: .top, spacing: 0) {
            Text(state.configuring ? "Model visibility" : "Choose a model")
                .font(.headline)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { if state.topBarHeight != $0 { state.topBarHeight = $0 } }
        }
        .safeAreaBar(edge: .bottom, spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                if showEffort {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text("Thinking effort").font(.headline)
                            Spacer()
                            Text(AgentModelOption.effortLabel(effort)).foregroundStyle(.paneSecondary)
                        }
                        Slider(value: Binding(
                            get: { Double(stops.firstIndex(of: effort) ?? 0) },
                            set: { value in
                                let level = stops[min(stops.count - 1, max(0, Int(value.rounded())))]
                                window.chats.update(chatID) { $0.effort = level ?? AgentModelOption.defaultValue }
                            }), in: 0...Double(stops.count - 1), step: 1) {
                            Text("Thinking effort")
                        } minimumValueLabel: {
                            Text("Default").font(.caption)
                        } maximumValueLabel: {
                            Text(AgentModelOption.effortLabel(stops.last ?? nil)).font(.caption)
                        }
                        .labelsHidden()
                    }
                    .onGeometryChange(for: CGFloat.self) { $0.size.height + 10 } action: { if state.effortHeight != $0 { state.effortHeight = $0 } }
                }
                Button(state.configuring ? "Done" : "Configure Models…") { state.configuring.toggle() }
                    .onGeometryChange(for: CGFloat.self) { $0.size.height + 18 } action: {
                        if state.baseBottomBarHeight != $0 { state.baseBottomBarHeight = $0 }
                    }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
        }
        .frame(width: 300)
        .frame(minHeight: minPopoverHeight, maxHeight: Self.maxPopoverHeight)
    }

    private func modelButton(_ model: AgentModelOption, provider: ChatProvider,
                             session: ChatSession, current: AgentModelOption) -> some View {
        Button {
            window.chats.update(chatID) { session in
                session.select(provider: provider)
                session.model = provider.agentProvider == nil ? nil : model.value
                // Keep the effort only if the new model supports it.
                if let effort = window.chatModel(session).effort, !model.effortLevels.contains(effort) {
                    session.effort = AgentModelOption.defaultValue
                }
            }
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: "checkmark").opacity(isCurrent(model, provider, session: session, current: current) ? 1 : 0)
                VStack(alignment: .leading, spacing: 1) {
                    Text(model.displayName)
                    if !model.description.isEmpty {
                        Text(model.description).font(.caption).foregroundStyle(.paneSecondary)
                    }
                }
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(model.displayName)
        .padding(.vertical, 3)
    }
}

/// Interactive prompt card shown when an agent asks the user one or more questions
/// (Claude `AskUserQuestion`, Codex `item/tool/requestUserInput`, Antigravity `elicitation/create`).
private struct UserInputCard: View {
    final class DraftState: ObservableObject {
        @Published var selectedByQuestion: [String: Set<String>] = [:]
        @Published var otherTextByQuestion: [String: String] = [:]
    }

    let request: AgentUserInputRequest
    let onRespond: (AgentUserInputResponse) -> Void

    @StateObject private var state = DraftState()

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(request.title ?? "Agent has a question", systemImage: "questionmark.bubble")
                .font(.callout.weight(.semibold))

            ForEach(Array(request.questions.enumerated()), id: \.element.id) { index, question in
                if index > 0 {
                    Divider()
                }
                questionView(question)
            }

            HStack {
                Spacer()
                Button("Cancel") { onRespond(.cancelled) }
                Button("Submit") { submit() }
                    .buttonStyle(.borderedProminent)
                    .disabled(!canSubmit)
            }
        }
        .padding(12)
        .paneCardSurface(cornerRadius: 8)
    }

    @ViewBuilder
    private func questionView(_ question: AgentUserInputQuestion) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if let header = question.header, !header.isEmpty {
                Text(header)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.paneSecondary)
            }
            Text(question.question)
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)

            if !question.options.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(question.options, id: \.value) { option in
                        optionRow(option, for: question)
                    }
                }
            }

            if question.allowsOther || question.options.isEmpty {
                let binding = Binding<String>(
                    get: { state.otherTextByQuestion[question.id] ?? "" },
                    set: { newValue in
                        state.otherTextByQuestion[question.id] = newValue
                        if !question.allowsMultiple, !newValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            state.selectedByQuestion[question.id] = []
                        }
                    }
                )
                let placeholder = question.options.isEmpty ? "Type your answer…" : "Other (optional)…"
                if question.isSecret {
                    SecureField(placeholder, text: binding)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit { if canSubmit { submit() } }
                } else {
                    TextField(placeholder, text: binding)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit { if canSubmit { submit() } }
                }
            }
        }
    }

    private func optionRow(_ option: AgentUserInputOption, for question: AgentUserInputQuestion) -> some View {
        let isSelected = state.selectedByQuestion[question.id]?.contains(option.value) == true
        let iconName = question.allowsMultiple
            ? (isSelected ? "checkmark.square.fill" : "square")
            : (isSelected ? "checkmark.circle.fill" : "circle")
        return Button {
            var current = state.selectedByQuestion[question.id] ?? []
            if question.allowsMultiple {
                if current.contains(option.value) {
                    current.remove(option.value)
                } else {
                    current.insert(option.value)
                }
                state.selectedByQuestion[question.id] = current
            } else {
                state.selectedByQuestion[question.id] = [option.value]
                state.otherTextByQuestion[question.id] = ""
            }
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: iconName)
                    .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
                VStack(alignment: .leading, spacing: 1) {
                    Text(option.label)
                        .font(.callout)
                        .fixedSize(horizontal: false, vertical: true)
                    if let description = option.description, !description.isEmpty {
                        Text(description)
                            .font(.caption)
                            .foregroundStyle(.paneSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: 6)
                    .fill(isSelected ? Color.accentColor.opacity(0.12) : Color.primary.opacity(0.04))
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func answers(for question: AgentUserInputQuestion) -> [String] {
        let chosenSet = state.selectedByQuestion[question.id] ?? []
        var values = question.options.map(\.value).filter { chosenSet.contains($0) }
        let other = (state.otherTextByQuestion[question.id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if !other.isEmpty, !values.contains(other) {
            values.append(other)
        }
        return values
    }

    private var canSubmit: Bool {
        let requiredSatisfied = request.questions
            .filter(\.isRequired)
            .allSatisfy { !answers(for: $0).isEmpty }
        guard requiredSatisfied else { return false }
        return request.questions.contains { !answers(for: $0).isEmpty }
    }

    private func submit() {
        var collected: [String: [String]] = [:]
        for question in request.questions {
            let values = answers(for: question)
            if !values.isEmpty {
                collected[question.id] = values
            }
        }
        onRespond(.submitted(collected))
    }
}

/// Where the bundled `pre-mcp` lives: `Pre.app/Contents/Helpers/`, or beside the executable in a
/// `swift build` tree.
enum PlanMCPExecutable {
    static let url: URL? = {
        let candidates = [Bundle.main.bundleURL.appending(path: "Contents/Helpers/pre-mcp"),
                          Bundle.main.executableURL?.deletingLastPathComponent().appending(path: "pre-mcp")]
        return candidates.compactMap { $0 }.first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }()
}

private struct StepDoneButton: View {
    @ObservedObject var window: WorkspaceWindowModel
    let step: PlanStep
    let session: ChatSession
    let reply: ChatMessage
    private final class Draft: ObservableObject {
        @Published var editing = false
        @Published var log = ""
        @Published var errorMessage: String?
    }
    @StateObject private var draft = Draft()

    private var paths: [String] {
        guard let review = session.reviews.last, let anchor = review.afterMessageID,
              session.messages.reversed().prefix(while: { $0.role != .user }).contains(where: { $0.id == anchor })
        else { return [] }
        return review.changes.map(\.path)
    }

    var body: some View {
        Menu {
            Button {
                window.askAgentToProposeStepDone(session.id)
            } label: {
                Text("Ask Agent to Check and Propose…")
                Text("Sends a message to \(session.provider.displayName) and uses tokens.")
            }
            .disabled(PlanMCPExecutable.url == nil)
        } label: {
            Label("Mark Step \(step.id) Done…", systemImage: "checkmark.circle")
                .font(.callout)
        } primaryAction: {
            draft.log = VoiceReplyExtraction.extract(from: reply.text).visible
            draft.errorMessage = nil
            draft.editing = true
        }
        .menuStyle(.button)
        .fixedSize()
        .help("Mark the step done locally, with an optional log entry. Use the arrow to ask the agent to check this step.")
        .sheet(isPresented: $draft.editing) {
            VStack(alignment: .leading, spacing: 12) {
                Text("Mark Step \(step.id) Done?").font(.headline)
                Text(step.title).lineLimit(3)
                Text("Log entry (optional)").font(.subheadline.bold())
                TextEditor(text: $draft.log)
                    .font(.body)
                    .frame(height: 220)
                    .border(.separator)
                    .accessibilityLabel("Log entry")
                if !paths.isEmpty {
                    DisclosureGroup("Changed files (\(paths.count))") {
                        ScrollView {
                            Text(paths.joined(separator: "\n"))
                                .font(.callout.monospaced())
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }.frame(maxHeight: 110)
                    }
                }
                if let errorMessage = draft.errorMessage { Text(errorMessage).foregroundStyle(.red) }
                HStack {
                    Text("Leave the log empty to mark the step done without an entry.").foregroundStyle(.secondary)
                    Spacer()
                    Button("Cancel") { draft.editing = false }.keyboardShortcut(.cancelAction)
                    Button("Mark Done", action: markDone)
                        .keyboardShortcut(.defaultAction)
                }
            }
            .padding(20)
            .frame(width: 560)
        }
    }

    private func markDone() {
        guard let current = window.chats.session(session.id),
              window.stepToMarkDone(in: current)?.id == step.id else {
            draft.errorMessage = "The chat or step changed. Close this draft and check the step."
            return
        }
        let log = draft.log.trimmingCharacters(in: .whitespacesAndNewlines)
        var operations: [PlanOperation] = [.setStepStatus(id: step.id, status: .done)]
        if !log.isEmpty { operations.append(.addLogEntry(title: step.title, stepIDs: [step.id], body: draft.log)) }
        if window.applyPlanOperations(operations, label: "Mark Step \(step.id) Done") != nil {
            draft.editing = false
        }
    }
}
