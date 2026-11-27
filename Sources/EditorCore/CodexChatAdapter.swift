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

    public init(connection: CodexAgentConnection, sandbox: CodexSandboxMode = .workspaceWrite,
                approvalPolicy: CodexApprovalPolicy = .onRequest, model: String? = nil) {
        self.connection = connection
        self.sandbox = sandbox
        self.approvalPolicy = approvalPolicy
        self.model = model
    }

    /// An adapter with its own connection, for tests and one-off use.
    public init(executable: String = "codex", workingDirectory: URL, sandbox: CodexSandboxMode = .workspaceWrite,
                approvalPolicy: CodexApprovalPolicy = .onRequest, model: String? = nil, configProfile: String? = nil,
                environment: @escaping @Sendable () async -> [String: String] = { ProcessInfo.processInfo.environment },
                runner: ProcessRunner = .shared) {
        self.init(connection: CodexAgentConnection(spec: .codex(executable: executable, configProfile: configProfile),
                                                   workingDirectory: workingDirectory, environment: environment, runner: runner),
                  sandbox: sandbox, approvalPolicy: approvalPolicy, model: model)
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
        CodexAppServerClient(workingDirectory: workingDirectory.standardizedFileURL.path, resumeSessionID: request.resumeSessionID,
                             prompt: AgentPromptBuilder.prompt(for: request), sandbox: sandbox(for: request.profile),
                             approvalPolicy: approvalPolicy, readOnly: request.profile?.autonomy == .readOnly,
                             model: AgentModelChoice.resolve(chat: request.model, profile: request.profile?.model, setting: model),
                             effort: AgentModelChoice.resolve(chat: request.effort, profile: request.profile?.effort, setting: nil))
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
                if case let .failed(.processFailed, message) = event, message.hasPrefix("Executable not found") {
                    continuation.yield(.failed(kind: .missingExecutable, message: Self.missingExecutableMessage(executable)))
                } else {
                    continuation.yield(ClaudeChatAdapter.relativize(event, to: folders, executable: executable))
                }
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
        "Set Codex Binary in Settings › Agents to the installed codex executable (“\(executable)” wasn’t found)."
    }
}
