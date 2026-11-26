import Foundation

/// Runs one noninteractive Codex turn. The CLI emits completed messages and tool activity as JSONL.
public struct CodexChatAdapter: ChatAdapter {
    public let provider = ChatProvider.codex
    public var executable: String
    public var workingDirectory: URL
    public var sandbox: CodexSandboxMode
    public var model: String?
    public var configProfile: String?
    public var environment: @Sendable () async -> [String: String]

    public init(executable: String = "codex", workingDirectory: URL, sandbox: CodexSandboxMode = .workspaceWrite,
                model: String? = nil, configProfile: String? = nil,
                environment: @escaping @Sendable () async -> [String: String] = { ProcessInfo.processInfo.environment }) {
        self.executable = executable.isEmpty ? "codex" : executable
        self.workingDirectory = workingDirectory
        self.sandbox = sandbox
        self.model = model
        self.configProfile = configProfile
        self.environment = environment
    }

    public func availability() -> InterfaceModelAvailability {
        .available(variant: "Codex", contextSize: 200_000)
    }

    public func sandbox(for profile: ChatProfile?) -> CodexSandboxMode {
        profile?.autonomy == .readOnly ? .readOnly : sandbox
    }

    func processRequest(for request: ChatTurnRequest) -> ProcessRequest {
        let mode = sandbox(for: request.profile)
        let options = CodexLaunchOptions(model: AgentModelChoice.resolve(chat: request.model, profile: request.profile?.model, setting: model),
                                         sandbox: mode, profile: configProfile, resumeSessionID: request.resumeSessionID)
        var args = options.execArguments(prompt: "-")
        if request.resumeSessionID?.isEmpty == false {
            // Sandbox and profile belong to the parent exec command, before the resume subcommand.
            var parent = ["--sandbox", mode.rawValue]
            if let configProfile, !configProfile.isEmpty { parent += ["--profile", configProfile] }
            args.insert(contentsOf: parent, at: 1)
        }
        if let effort = AgentModelChoice.resolve(chat: request.effort, profile: request.profile?.effort, setting: nil) {
            args.insert(contentsOf: ["-c", "model_reasoning_effort=" + effort], at: 1)
        }
        return ProcessRequest(executable: executable, arguments: args, workingDirectory: workingDirectory,
                              stdin: Data(AgentPromptBuilder.prompt(for: request).utf8))
    }

    public func stream(_ request: ChatTurnRequest) -> AsyncStream<AgentEvent> {
        let process = processRequest(for: request)
        return AsyncStream { continuation in
            let decoder = LockedDecoder(AgentStreamDecoder(parser: CodexExecEventParser()))
            @Sendable func emit(_ events: [AgentEvent]) {
                for event in events {
                    if case let .failed(.processFailed, reason) = event, reason.hasPrefix("Executable not found") {
                        continuation.yield(.failed(kind: .missingExecutable, message: "Set Codex Binary in Settings › Agents to the installed codex executable."))
                    } else {
                        continuation.yield(event)
                    }
                }
            }
            let run = ProcessRunner.shared.startRaw(process, environmentProvider: environment, onData: { stream, data in
                emit(decoder.with { stream == .stdout ? $0.appendStdout(data) : $0.appendStderr(data) })
            }, onFinished: { outcome in
                emit(decoder.with { $0.finish(outcome: outcome) })
                continuation.finish()
            })
            continuation.onTermination = { _ in run.cancel() }
        }
    }
}
