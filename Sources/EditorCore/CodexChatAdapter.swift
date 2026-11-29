import Foundation

/// Chat with the installed Codex CLI (PLAN steps 19 and 19d) through `codex app-server`. The
/// window's chats share one long-lived process (`CodexAgentConnection`) with one thread per chat.
/// Approvals come back as server requests, so the chat shows Allow and Deny.
public struct CodexChatAdapter: ChatAdapter {
    public let provider = ChatProvider.codex
    public let connection: CodexAgentConnection
    public var sandbox: CodexSandboxMode
    public var approvalPolicy: CodexApprovalPolicy
    public var model: String?
    public var effort: String?
    public var skillCatalog: SkillCatalog

    public init(connection: CodexAgentConnection, sandbox: CodexSandboxMode = .workspaceWrite,
                approvalPolicy: CodexApprovalPolicy = .onRequest, model: String? = nil, effort: String? = nil,
                skillCatalog: SkillCatalog = .bundled) {
        self.connection = connection
        self.sandbox = sandbox
        self.approvalPolicy = approvalPolicy
        self.model = model
        self.effort = effort
        self.skillCatalog = skillCatalog
    }

    /// An adapter with its own connection, for tests and one-off use.
    public init(executable: String = "codex", workingDirectory: URL, sandbox: CodexSandboxMode = .workspaceWrite,
                approvalPolicy: CodexApprovalPolicy = .onRequest, model: String? = nil, effort: String? = nil,
                configProfile: String? = nil, skillFolders: [URL] = [], skillCatalog: SkillCatalog = .bundled,
                environment: @escaping @Sendable () async -> [String: String] = { ProcessInfo.processInfo.environment },
                runner: ProcessRunner = .shared) {
        self.init(connection: CodexAgentConnection(spec: .codex(executable: executable, configProfile: configProfile,
                                                                skillFolders: skillFolders),
                                                   workingDirectory: workingDirectory, environment: environment, runner: runner),
                  sandbox: sandbox, approvalPolicy: approvalPolicy, model: model, effort: effort,
                  skillCatalog: skillCatalog)
    }

    public var executable: String { connection.spec.executable }
    public var workingDirectory: URL { connection.workingDirectory }

    public func availability() -> InterfaceModelAvailability {
        .available(variant: "Codex", contextSize: 200_000)
    }

    public func sandbox(for profile: ChatProfile?) -> CodexSandboxMode {
        profile?.autonomy == .readOnly ? .readOnly : sandbox
    }

    public func client(for request: ChatTurnRequest) -> CodexAppServerClient {
        let pinned = request.resolvedPinnedSkills(catalog: skillCatalog).filter { $0.fileURL != nil }
        return CodexAppServerClient(
            workingDirectory: workingDirectory.standardizedFileURL.path,
            resumeSessionID: request.resumeSessionID,
            prompt: AgentPromptBuilder.prompt(for: request, delivery: .codexExtraRoots, skillCatalog: skillCatalog),
            sandbox: sandbox(for: request.profile),
            approvalPolicy: approvalPolicy,
            readOnly: request.profile?.autonomy == .readOnly,
            model: AgentModelChoice.resolve(chat: request.model, profile: request.profile?.model, setting: model),
            effort: AgentModelChoice.resolve(chat: request.effort, profile: request.profile?.effort, setting: effort),
            pinnedSkills: pinned
        )
    }

    public func stream(_ request: ChatTurnRequest) -> AsyncStream<AgentEvent> {
        stream(request, control: ChatTurnControl())
    }

    public func stream(_ request: ChatTurnRequest, control: ChatTurnControl) -> AsyncStream<AgentEvent> {
        let client = client(for: request)
        let connection = connection
        let executable = executable
        let folders = Set([workingDirectory.standardizedFileURL.path, workingDirectory.resolvingSymlinksInPath().path].map { $0 + "/" })
        return AsyncStream { continuation in
            let turn = connection.startTurn(client, emit: { event in
                continuation.yield(event
                    .relativized(to: folders)
                    .mappingMissingExecutable(provider: .codex, executable: executable))
            }, finish: {
                control.onAnswer(nil)
                control.onSteer(nil)
                continuation.finish()
            })
            control.onAnswer { id, decision in
                guard connection.answer(turn, id, decision) else { return false }
                continuation.yield(.approvalResolved(id: id))
                return true
            }
            control.onSteer { draft in
                let text = AgentPromptBuilder.prompt(for: ChatTurnRequest(history: [], message: draft, resumeSessionID: "steer"))
                return connection.steer(turn, text)
            }
            continuation.onTermination = { _ in
                control.onAnswer(nil)
                control.onSteer(nil)
                connection.cancel(turn)
            }
        }
    }

    public static func missingExecutableMessage(_ executable: String) -> String {
        AgentProvider.codex.missingExecutableMessage(executable)
    }
}
