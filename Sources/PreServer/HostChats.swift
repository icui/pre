import Foundation
import PreAgents
import PreExecution

/// Chat turns on this host. Each one is an `.agent` run of the owner, so it goes on without a
/// client. The agent processes behind them are shared as in the Mac app: one Claude process per
/// session, and one Codex or Antigravity process per folder and account.
@MainActor
final class HostChats {
    /// A turn that may edit without asking holds updates to its folder until it ends.
    private struct Running {
        let worktree: Identity<Worktree>
        let provider: AgentProvider
        let executable: String
        let account: AgentAccountBinding
        let control: ChatTurnControl
        let connection: ObjectIdentifier
        let editing: Bool
        let images: String
        var session: String?
        var approvals: [RunApproval] = []
        var questions: [AgentUserInputRequest] = []
    }

    private struct CatalogKey: Hashable {
        let provider: AgentProvider
        let executable: String
        let profile: String?
        let configFolder: String?
    }

    private struct CachedCatalog {
        let stamp: String?
        let models: [AgentModelOption]
    }

    private struct Process {
        let worktree: Identity<Worktree>
        let workspace: Identity<Workspace>
        let connection: any AgentProcessConnection
    }

    /// Clients come and go, so an idle agent process ends by itself; its sessions resume by ID.
    private static let idleTimeout: TimeInterval = 15 * 60

    /// The login-shell environment agent processes start with. They outlive a turn and may start again
    /// after `PATH` changed, so each start reads the latest.
    private final class LaunchEnvironment: @unchecked Sendable {
        private let lock = NSLock()
        private var values: [String: String] = [:]
        var current: [String: String] {
            get { lock.withLock { values } }
            set { lock.withLock { values = newValue } }
        }
    }

    private let launchEnvironment = LaunchEnvironment()
    private let home: String
    private var running: [ProcessRunID: Running] = [:]
    private var processes: [String: Process] = [:]
    /// The plan access each session was opened with; another one means opening it again.
    private var planSessions: [String: UUID] = [:]
    private var modelCatalogs: [CatalogKey: CachedCatalog] = [:]
    private var modelProbes: [CatalogKey: Task<[AgentModelOption]?, Never>] = [:]
    private var usageProbes: [CatalogKey: Task<AgentRateLimitSnapshot?, Never>] = [:]

    init(home: String) {
        self.home = home
        // Images of turns an earlier owner never finished.
        try? FileManager.default.removeItem(atPath: home + "/.pre/server/chat-images")
    }

    func isEditing(_ worktree: Identity<Worktree>) -> Bool {
        running.values.contains { $0.editing && $0.worktree == worktree }
    }

    // MARK: Model catalogs

    /// Reads or probes the host's installed CLI for `provider`'s available models.
    /// Returns `nil` when probing fails or is unsupported for the profile, or `[]` when the account
    /// explicitly has no catalog yet (missing Codex `models_cache.json`).
    func agentModels(
        provider: AgentProvider,
        executable: String?,
        profileName: String?,
        environment: [String: String]
    ) async throws -> [AgentModelOption]? {
        let requested = executable?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let resolvedExecutable = requested.isEmpty ? provider.defaultExecutableName : requested
        guard !resolvedExecutable.isEmpty, !resolvedExecutable.contains("/") else {
            throw ServerFailure.invalidRequest(message: "The agent is looked up on the host’s PATH.")
        }
        let profile = try HostAgentProfiles.resolve(name: profileName, home: home)
        let mergedEnv = environment.merging(profile?.environment(for: provider.rawValue, home: home) ?? [:]) { $1 }
        let key = CatalogKey(provider: provider, executable: resolvedExecutable, profile: profile?.name,
                             configFolder: profile?.rawConfigFolder(for: provider.rawValue))

        switch provider {
        case .codex:
            let codexHome = profile?.configFolder(for: "codex", home: home)
            switch await AgentModelCatalogFetcher.fetchCodex(codexHome: codexHome, environment: mergedEnv, homeDirectory: home) {
            case .models(let models):
                modelCatalogs[key] = CachedCatalog(stamp: nil, models: models)
                return models
            case .empty:
                modelCatalogs[key] = nil
                return []
            case .unavailable:
                return modelCatalogs[key]?.models
            }
        case .antigravity:
            // `agy models` takes no config folder, so non-default profiles rely on `.modelsReported` during runs.
            if profile?.arguments(for: "antigravity", home: home).isEmpty == false {
                return modelCatalogs[key]?.models
            }
            let stamp = AgentModelCatalogFetcher.binaryStamp(executable: resolvedExecutable, environment: mergedEnv)
            if let stamp, let cached = modelCatalogs[key], cached.stamp == stamp {
                return cached.models
            }
            return await runModelProbe(for: key, stamp: stamp) { [home] in
                await AgentModelCatalogFetcher.fetchAntigravity(
                    executable: resolvedExecutable,
                    workingDirectory: URL(fileURLWithPath: home, isDirectory: true),
                    environment: mergedEnv
                )
            }
        case .claude:
            let stamp = AgentModelCatalogFetcher.binaryStamp(executable: resolvedExecutable, environment: mergedEnv)
            if let stamp, let cached = modelCatalogs[key], cached.stamp == stamp {
                return cached.models
            }
            return await runModelProbe(for: key, stamp: stamp) { [home] in
                await AgentModelCatalogFetcher.fetchClaude(
                    executable: resolvedExecutable,
                    workingDirectory: URL(fileURLWithPath: home, isDirectory: true),
                    environment: { mergedEnv }
                )
            }
        }
    }

    private func runModelProbe(
        for key: CatalogKey,
        stamp: String?,
        probe: @escaping @Sendable () async -> AgentModelCatalogResult
    ) async -> [AgentModelOption]? {
        if let existing = modelProbes[key] {
            return await existing.value
        }
        let task = Task<[AgentModelOption]?, Never> { [weak self] in
            let result = await probe()
            guard let self else { return nil }
            self.modelProbes[key] = nil
            switch result {
            case .models(let models):
                self.modelCatalogs[key] = CachedCatalog(stamp: stamp, models: models)
                return models
            case .empty:
                self.modelCatalogs[key] = nil
                return []
            case .unavailable:
                return self.modelCatalogs[key]?.models
            }
        }
        modelProbes[key] = task
        return await task.value
    }

    // MARK: Rate-limit usage

    /// Reads 5-hour and weekly rate-limit usage from the host's installed CLI for `provider`
    /// without spending model tokens. Deduplicates concurrent probes for the same account.
    func agentUsage(
        provider: AgentProvider,
        executable: String?,
        profile: HostAgentProfile?,
        environment: [String: String]
    ) async throws -> AgentRateLimitSnapshot? {
        let requested = executable?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let resolvedExecutable = requested.isEmpty ? provider.defaultExecutableName : requested
        guard !resolvedExecutable.isEmpty, !resolvedExecutable.contains("/") else {
            throw ServerFailure.invalidRequest(message: "The agent is looked up on the host’s PATH.")
        }
        let profileEnv = profile?.environment(for: provider.rawValue, home: home) ?? [:]
        let mergedEnv = environment.merging(profileEnv) { $1 }
        let key = CatalogKey(provider: provider, executable: resolvedExecutable, profile: profile?.name,
                             configFolder: profile?.rawConfigFolder(for: provider.rawValue))

        switch provider {
        case .antigravity:
            let arguments = profile?.arguments(for: "antigravity", home: home) ?? []
            return await runUsageProbe(for: key) { [home] in
                await AntigravityUsageFetcher.fetch(
                    executable: resolvedExecutable,
                    arguments: arguments,
                    workingDirectory: URL(fileURLWithPath: home, isDirectory: true),
                    environment: { mergedEnv }
                )
            }
        case .claude:
            return await runUsageProbe(for: key) { [home] in
                await ClaudeUsageFetcher.fetch(
                    executable: resolvedExecutable,
                    workingDirectory: URL(fileURLWithPath: home, isDirectory: true),
                    environment: { mergedEnv }
                )
            }
        case .codex:
            let spec = AgentLaunchSpec(
                provider: .codex,
                executable: resolvedExecutable,
                arguments: AgentProvider.codex.descriptor.defaultLaunchArguments,
                wireProtocol: .codexAppServer,
                environment: profileEnv
            )
            let existing = processes.values.compactMap { $0.connection as? CodexAgentConnection }
                .first { $0.spec == spec }
            return await runUsageProbe(for: key) { [home] in
                if let existing {
                    return await existing.fetchRateLimits(timeout: 10)
                }
                let transient = CodexAgentConnection(
                    spec: spec,
                    workingDirectory: URL(fileURLWithPath: home, isDirectory: true),
                    environment: { environment },
                    idleTimeout: 0
                )
                defer { transient.shutdown() }
                return await transient.fetchRateLimits(timeout: 10)
            }
        }
    }

    private func runUsageProbe(
        for key: CatalogKey,
        probe: @escaping @Sendable () async -> AgentRateLimitSnapshot?
    ) async -> AgentRateLimitSnapshot? {
        if let existing = usageProbes[key] {
            return await existing.value
        }
        let task = Task<AgentRateLimitSnapshot?, Never> { [weak self] in
            let snapshot = await probe()
            self?.usageProbes[key] = nil
            return snapshot
        }
        usageProbes[key] = task
        return await task.value
    }

    // MARK: Skills

    /// The skills `provider`'s CLI loads itself, for `folder` when there is one: Claude Code's are read
    /// from its files, and Codex is asked. Nil when Codex doesn't answer.
    func agentSkills(provider: AgentProvider, executable: String?, profile: HostAgentProfile?, folder: String?,
                     environment: [String: String]) async throws -> [AgentSkill]? {
        let requested = executable?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let resolvedExecutable = requested.isEmpty ? provider.defaultExecutableName : requested
        guard !resolvedExecutable.isEmpty, !resolvedExecutable.contains("/") else {
            throw ServerFailure.invalidRequest(message: "The agent is looked up on the host’s PATH.")
        }
        let profileEnvironment = profile?.environment(for: provider.rawValue, home: home) ?? [:]
        let workspace = folder.map { URL(fileURLWithPath: $0, isDirectory: true) }
        switch provider {
        case .antigravity:
            return []
        case .claude:
            let config = environment.merging(profileEnvironment) { $1 }["CLAUDE_CONFIG_DIR"].flatMap { $0.isEmpty ? nil : $0 }
            let claudeHome = URL(fileURLWithPath: config ?? home + "/.claude", isDirectory: true)
            return await Task.detached { ClaudeNativeSkills.scan(claudeHome: claudeHome, workspace: workspace) }.value
        case .codex:
            let spec = AgentLaunchSpec(provider: .codex, executable: resolvedExecutable,
                                       arguments: AgentProvider.codex.descriptor.defaultLaunchArguments,
                                       wireProtocol: .codexAppServer, environment: profileEnvironment)
            let root = workspace ?? URL(fileURLWithPath: home, isDirectory: true)
            let running = processes.values.compactMap { $0.connection as? CodexAgentConnection }
                .first { $0.spec == spec && $0.workingDirectory == root }
            if let running { return await running.fetchSkills(timeout: 15) }
            let transient = CodexAgentConnection(spec: spec, workingDirectory: root, environment: { environment }, idleTimeout: 0)
            defer { transient.shutdown() }
            return await transient.fetchSkills(timeout: 15)
        }
    }

    // MARK: Starting

    /// The profile `account` names, as this host has it now. Another folder under the same name is
    /// another account, so the client has to look again.
    static func profile(for account: AgentAccountBinding, provider: AgentProvider, home: String) throws -> HostAgentProfile? {
        guard account.isRemote else { throw ServerFailure.invalidRequest(message: "Not an account of this host.") }
        let profile = try HostAgentProfiles.resolve(name: account.profileName, home: home)
        guard account.configFolder == profile?.rawConfigFolder(for: provider.rawValue) else { throw ServerFailure.agentProfilesChanged }
        return profile
    }

    /// Everything a turn needs, checked before its run starts.
    struct Prepared {
        fileprivate let stream: (ChatTurnControl) -> AsyncStream<AgentEvent>
        fileprivate let control: ChatTurnControl
        fileprivate let connection: any AgentProcessConnection
        fileprivate let images: String
        fileprivate let turn: HostChatTurn
    }

    func prepare(_ run: ProcessRunID, _ turn: HostChatTurn, account: AgentAccountBinding, in worktree: Worktree, path: String,
                 environment: [String: String], images: [UUID: Data]) throws -> Prepared {
        let profile = try Self.profile(for: account, provider: turn.provider, home: home)
        guard !turn.executable.isEmpty, !turn.executable.contains("/") else {
            throw ServerFailure.invalidRequest(message: "The agent is looked up on the host’s PATH.")
        }
        let folder = home + "/.pre/server/chat-images/" + run.description
        let paths = try place(images, of: turn.message, in: folder)
        let plan = try turn.planSession.map { PlanMCPLaunch(server: try Installation.executable(), session: $0) }
        let request = turn.request(imagePaths: paths, planServer: plan)
        let provider = turn.provider.rawValue
        let spec = AgentLaunchSpec(provider: turn.provider, executable: turn.executable,
                                   arguments: turn.provider.descriptor.defaultLaunchArguments + (profile?.arguments(for: provider, home: home) ?? []),
                                   wireProtocol: turn.provider.descriptor.wireProtocol!,
                                   environment: profile?.environment(for: provider, home: home) ?? [:])
        let root = URL(fileURLWithPath: path, isDirectory: true)
        let skills = SkillCatalog(skills: [])
        let control = ChatTurnControl(permission: request.permission, skills: request.message.skills, account: account)
        launchEnvironment.current = environment
        let base: @Sendable () async -> [String: String] = { [launchEnvironment] in launchEnvironment.current }
        let connection: any AgentProcessConnection
        let stream: (ChatTurnControl) -> AsyncStream<AgentEvent>
        switch turn.provider {
        case .claude:
            let pool = process(spec, worktree, path) {
                ClaudeSessionPool(spec: spec, workingDirectory: root, environment: base, idleTimeout: Self.idleTimeout)
            }
            let adapter = ClaudeChatAdapter(executable: turn.executable, workingDirectory: root, skillCatalog: skills,
                                            interactiveApprovals: turn.claudeInteractiveApprovals, environment: base, sessions: pool)
            connection = pool
            stream = { adapter.stream(request, control: $0) }
        case .codex:
            let shared = process(spec, worktree, path) {
                CodexAgentConnection(spec: spec, workingDirectory: root, environment: base, idleTimeout: Self.idleTimeout)
            }
            var adapter = CodexChatAdapter(connection: shared, sandbox: turn.codexSandbox, skillCatalog: skills)
            adapter.skillDelivery = .promptInjection
            connection = shared
            let codex = adapter
            stream = { codex.stream(request, control: $0) }
        case .antigravity:
            let shared = process(spec, worktree, path) {
                ACPAgentConnection(spec: spec, workingDirectory: root, environment: base, idleTimeout: Self.idleTimeout)
            }
            let adapter = AntigravityChatAdapter(connection: shared, skillCatalog: skills)
            connection = shared
            stream = { adapter.stream(request, control: $0) }
        }
        if let session = turn.resumeSessionID, planSessions[session] != turn.planSession, turn.provider != .claude {
            connection.close(session: session)
        }
        return Prepared(stream: stream, control: control, connection: connection, images: folder, turn: turn)
    }

    /// The process for this worktree, account and command line, made the first time. Another worktree may
    /// use the same folder later.
    private func process<Connection: AgentProcessConnection>(_ spec: AgentLaunchSpec, _ worktree: Worktree, _ path: String,
                                                             make: () -> Connection) -> Connection {
        let environment = spec.environment.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }
        let key = ([worktree.id.value.uuidString, path, spec.provider.rawValue, spec.executable] + spec.arguments + ["\0"] + environment).joined(separator: "\0")
        if let found = processes[key]?.connection as? Connection { return found }
        let made = make()
        processes[key] = Process(worktree: worktree.id, workspace: worktree.workspace, connection: made)
        return made
    }

    private func place(_ images: [UUID: Data], of message: ChatDraft, in folder: String) throws -> [UUID: String] {
        var paths: [UUID: String] = [:]
        for attachment in message.attachments where attachment.kind == .image {
            guard let data = images[attachment.id] else { continue }
            let given = ((attachment.path ?? "") as NSString).pathExtension.lowercased()
            let path = folder + "/" + attachment.id.uuidString + "." + (["jpg", "jpeg", "gif", "webp"].contains(given) ? given : "png")
            try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            try data.write(to: URL(fileURLWithPath: path))
            paths[attachment.id] = path
        }
        return paths
    }

    // MARK: Running

    /// Run a prepared turn, reporting its events until `finish`. Returns how to stop it.
    /// `approvals` hears which ones wait for an answer now.
    func start(_ id: ProcessRunID, _ prepared: Prepared, in worktree: Worktree, account: AgentAccountBinding,
               emit: @escaping @MainActor @Sendable (AgentEvent) -> Void, approvals: @escaping @MainActor @Sendable ([RunApproval]) -> Void,
               finish: @escaping @MainActor @Sendable (ProcessOutcome) -> Void) -> ExecutionService.Stop {
        running[id] = Running(worktree: worktree.id, provider: prepared.turn.provider,
                              executable: prepared.turn.executable, account: account, control: prepared.control,
                              connection: ObjectIdentifier(prepared.connection), editing: prepared.turn.message.permission.writesWithoutAsking,
                              images: prepared.images)
        if let codex = prepared.connection as? CodexAgentConnection {
            let key = ObjectIdentifier(codex)
            // Usage belongs to the process: tell the turn that hears it first.
            codex.onRateLimits = { [weak self] limits in
                Task { @MainActor [weak self] in
                    guard self?.running[id]?.connection == key else { return }
                    emit(.rateLimitsReported(limits))
                }
            }
        }
        let stream = prepared.stream(prepared.control)
        let work = Task { [weak self] in
            var outcome = ProcessOutcome.exited(0)
            let text = TextJoiner(emit: emit)
            for await event in stream {
                guard let self else { break }
                let event = note(event, of: id, plan: prepared.turn.planSession, approvals: approvals)
                if case .failed = event { outcome = .exited(1) }
                if case .cancelled = event { outcome = .cancelled }
                text.add(event)
            }
            text.flush()
            if let ended = self?.running.removeValue(forKey: id) { try? FileManager.default.removeItem(atPath: ended.images) }
            finish(Task.isCancelled ? .cancelled : outcome)
        }
        return { work.cancel() }
    }

    /// Track the session and what waits for an answer. Approvals carry both, so an answer from
    /// another session or account is refused.
    private func note(_ event: AgentEvent, of id: ProcessRunID, plan: UUID?, approvals: ([RunApproval]) -> Void) -> AgentEvent {
        switch event {
        case .sessionStarted(let session, _, _):
            running[id]?.session = session
            planSessions[session] = plan
        case .modelsReported(let models) where !models.isEmpty:
            if let run = running[id] {
                let key = CatalogKey(provider: run.provider, executable: run.executable,
                                     profile: run.account.profileName, configFolder: run.account.configFolder)
                let existingStamp = modelCatalogs[key]?.stamp
                modelCatalogs[key] = CachedCatalog(stamp: existingStamp, models: models)
            }
        case .approvalRequested(var request):
            request.account = running[id]?.account
            request.sessionID = running[id]?.session
            running[id]?.approvals.append(RunApproval(id: request.id, summary: request.summary, detail: request.detail,
                                                      account: request.account, sessionID: request.sessionID))
            approvals(running[id]?.approvals ?? [])
            return .approvalRequested(request)
        case .approvalResolved(let approval):
            running[id]?.approvals.removeAll { $0.id == approval }
            approvals(running[id]?.approvals ?? [])
        case .userInputRequested(let request): running[id]?.questions.append(request)
        case .userInputResolved(let question): running[id]?.questions.removeAll { $0.id == question }
        default: break
        }
        return event
    }

    /// Joins a reply's word-by-word deltas for a moment, so a long one doesn't become tens of
    /// thousands of messages and stays whole in the owner's bounded history.
    @MainActor private final class TextJoiner {
        private let emit: (AgentEvent) -> Void
        private var waiting: (id: String?, text: String)?
        private var timer: Task<Void, Never>?

        init(emit: @escaping (AgentEvent) -> Void) { self.emit = emit }

        func add(_ event: AgentEvent) {
            guard case .assistantTextDelta(let id, let text) = event else {
                flush()
                return emit(event)
            }
            if waiting?.id == id, waiting != nil { waiting?.text += text } else {
                flush()
                waiting = (id, text)
            }
            guard timer == nil else { return }
            timer = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(40))
                guard !Task.isCancelled else { return }
                self?.flush()
            }
        }

        func flush() {
            timer?.cancel()
            timer = nil
            guard let ready = waiting else { return }
            waiting = nil
            emit(.assistantTextDelta(messageID: ready.id, text: ready.text))
        }
    }

    // MARK: Answers

    /// Pass a client's answer to the turn, or throw `staleAnswer` when it isn't waiting for it.
    func input(_ input: HostChatInput, to id: ProcessRunID, images: [UUID: Data]) throws {
        guard let turn = running[id] else { throw ServerFailure.staleAnswer }
        func check(_ session: String?, _ account: AgentAccountBinding) throws {
            guard account == turn.account, session == turn.session else { throw ServerFailure.staleAnswer }
        }
        switch input {
        case .approval(let approval, let decision, let session, let account):
            try check(session, account)
            guard turn.approvals.contains(where: { $0.id == approval }), turn.control.answer(approval, decision) else {
                throw ServerFailure.staleAnswer
            }
        case .userInput(let question, let response, let session, let account):
            try check(session, account)
            guard turn.questions.contains(where: { $0.id == question }), turn.control.answerUserInput(question, response) else { throw ServerFailure.staleAnswer }
        case .steer(let draft, let help, _):
            guard draft.permission == turn.control.permission else { throw ServerFailure.staleAnswer }
            let paths = try place(images, of: draft, in: turn.images)
            guard turn.control.steer(draft.placingImages(at: paths), help: help) else { throw ServerFailure.staleAnswer }
        }
    }

    /// The questions this turn waits on, for a client that attaches: one that quit after answering
    /// may not know its answer never arrived.
    func waitingQuestions(_ id: ProcessRunID) -> [Data] {
        (running[id]?.questions ?? []).compactMap { try? JSONEncoder().encode($0) }
    }

    // MARK: Ending processes

    func close(session: String, in workspace: Identity<Workspace>) {
        planSessions[session] = nil
        for process in processes.values where process.workspace == workspace { process.connection.close(session: session) }
    }

    /// The folder moved or is gone, so nothing may go on working in it.
    func endProcesses(in worktree: Identity<Worktree>) {
        for (key, process) in processes where process.worktree == worktree {
            process.connection.shutdown()
            processes[key] = nil
        }
    }

    func shutdown() {
        for process in processes.values { process.connection.shutdown() }
        processes = [:]
    }
}
