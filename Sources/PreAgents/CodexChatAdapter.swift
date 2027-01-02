import Foundation
import PreCore
import PreExecution

/// Chat with the installed Codex CLI (PLAN steps 19 and 19d) through `codex app-server`. The
/// window's chats share one long-lived process (`CodexAgentConnection`) with one thread per chat.
/// Approvals come back as server requests, so the chat shows Allow and Deny.
public struct CodexChatAdapter: ChatAdapter {
    public let provider = ChatProvider.codex
    public let connection: CodexAgentConnection
    public var additionalDirectories: [URL]
    /// Configured sandbox ceiling (`agent.codex.sandbox`); Plan-level turns always use `.readOnly`.
    public var sandbox: CodexSandboxMode
    public var model: String?
    public var effort: String?
    public var skillCatalog: SkillCatalog
    /// How pinned skills reach Codex. On a host they have no files there, so they go in the prompt.
    public var skillDelivery = AgentSkillDelivery.codexExtraRoots

    public init(connection: CodexAgentConnection, additionalDirectories: [URL] = [],
                sandbox: CodexSandboxMode = .workspaceWrite,
                model: String? = nil, effort: String? = nil,
                skillCatalog: SkillCatalog = .bundled) {
        self.connection = connection
        self.additionalDirectories = additionalDirectories
        self.sandbox = sandbox
        self.model = model
        self.effort = effort
        self.skillCatalog = skillCatalog
    }

    /// An adapter with its own connection, for tests and one-off use.
    public init(executable: String = "codex", workingDirectory: URL, additionalDirectories: [URL] = [],
                sandbox: CodexSandboxMode = .workspaceWrite,
                model: String? = nil, effort: String? = nil,
                configProfile: String? = nil, skillFolders: [URL] = [], skillCatalog: SkillCatalog = .bundled,
                environment: @escaping @Sendable () async -> [String: String] = { ProcessInfo.processInfo.environment },
                runner: ProcessRunner = .shared) {
        self.init(connection: CodexAgentConnection(spec: .codex(executable: executable, configProfile: configProfile,
                                                                skillFolders: skillFolders),
                                                   workingDirectory: workingDirectory, environment: environment, runner: runner),
                  additionalDirectories: additionalDirectories,
                  sandbox: sandbox, model: model, effort: effort,
                  skillCatalog: skillCatalog)
    }

    public var executable: String { connection.spec.executable }
    public var workingDirectory: URL { connection.workingDirectory }

    public func sandbox(for permission: AgentPermissionLevel) -> CodexSandboxMode {
        AgentPermissionManager.codexSandbox(for: permission, configured: sandbox)
    }

    public func client(for request: ChatTurnRequest) -> CodexAppServerClient {
        let pinned = request.resolvedPinnedSkills(catalog: skillCatalog).filter { $0.fileURL != nil }
        var client = CodexAppServerClient(
            workingDirectory: workingDirectory.standardizedFileURL.path,
            additionalDirectories: additionalDirectories.map { $0.standardizedFileURL.path },
            resumeSessionID: request.resumeSessionID,
            prompt: AgentPromptBuilder.prompt(for: request, delivery: skillDelivery, skillCatalog: skillCatalog),
            sandbox: sandbox(for: request.permission),
            approvalPolicy: AgentPermissionManager.codexApprovalPolicy(for: request.permission),
            readOnly: request.permission.isPlan,
            model: AgentModelChoice.resolve(chat: request.model, setting: model),
            effort: AgentModelChoice.resolve(chat: request.effort, setting: effort),
            pinnedSkills: pinned,
            planServer: request.planServer
        )
        client.imagePaths = ChatImages.payloads(in: request.message.attachments).map(\.path)
        return client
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
                control.onUserInput(nil)
                control.onSteer(nil)
                continuation.finish()
            })
            control.onAnswer { id, decision in
                guard connection.answer(turn, id, decision) else { return false }
                continuation.yield(.approvalResolved(id: id))
                return true
            }
            control.onUserInput { id, response in
                guard connection.answerUserInput(turn, id, response) else { return false }
                continuation.yield(.userInputResolved(id: id))
                return true
            }
            control.onSteer { draft, help in
                let text = AgentPromptBuilder.prompt(for: ChatTurnRequest(history: [], message: draft, help: help, resumeSessionID: "steer"),
                                                     imagePaths: true)
                return connection.steer(turn, text)
            }
            continuation.onTermination = { _ in
                control.onAnswer(nil)
                control.onUserInput(nil)
                control.onSteer(nil)
                connection.cancel(turn)
            }
        }
    }

    public static func missingExecutableMessage(_ executable: String) -> String {
        AgentProvider.codex.missingExecutableMessage(executable)
    }
}
