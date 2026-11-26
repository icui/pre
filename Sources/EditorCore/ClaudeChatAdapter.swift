import Foundation

/// Chat with the installed Claude Code CLI (PLAN step 18), verified against Claude Code 2.1.329.
///
/// Each turn is one `claude -p --output-format stream-json` run in the main folder, with
/// reference folders through `--add-dir` and `--resume <session id>` for follow-ups. Output goes
/// through `ClaudeStreamEventParser`.
///
/// With `interactiveApprovals`, the run uses `--input-format stream-json --permission-prompts host`:
/// stdin carries the `initialize` request and the message, Claude's `can_use_tool` requests become
/// `approvalRequested` events, the chat's answers go back as `control_response` lines, and stdin
/// closes once the turn's `result` arrives so the CLI exits. Without it, the prompt goes after `--`
/// with `--permission-prompts none`, and anything that would ask is denied and reported.
/// Stopping the consuming task terminates the process group.
public struct ClaudeChatAdapter: ChatAdapter {
    public let provider = ChatProvider.claude

    /// The `claude` executable: a name resolved on PATH, or a path.
    public var executable: String
    public var workingDirectory: URL
    public var additionalDirectories: [URL]
    public var model: String?
    public var permissionMode: ClaudePermissionMode
    public var effort: String?
    /// Answer Claude's approval prompts in the chat (`agent.claude.interactiveApprovals`).
    public var interactiveApprovals: Bool
    /// The login-shell environment (awaited before launch).
    public var environment: @Sendable () async -> [String: String]
    public var runner: ProcessRunner

    public init(executable: String = "claude", workingDirectory: URL, additionalDirectories: [URL] = [],
                model: String? = nil, permissionMode: ClaudePermissionMode = .manual, effort: String? = nil,
                interactiveApprovals: Bool = true,
                environment: @escaping @Sendable () async -> [String: String] = { ProcessInfo.processInfo.environment },
                runner: ProcessRunner = .shared) {
        self.executable = executable.isEmpty ? AgentProvider.claude.defaultExecutableName : executable
        self.workingDirectory = workingDirectory
        self.additionalDirectories = additionalDirectories
        self.model = model
        self.permissionMode = permissionMode
        self.effort = effort
        self.interactiveApprovals = interactiveApprovals
        self.environment = environment
        self.runner = runner
    }

    /// Whether the CLI is installed and signed in is only known from a run, so it's always offered.
    public func availability() -> InterfaceModelAvailability {
        .available(variant: "Claude Code", contextSize: 200_000)
    }

    /// Tools a read-only profile turns off on top of plan mode, so even an approved prompt
    /// can't edit or leave plan mode (Claude Code 2.1.329 tool names).
    public static let readOnlyDisallowedTools = ["Edit", "Write", "NotebookEdit", "Bash", "ExitPlanMode"]

    /// The permission mode a turn runs with: plan for a read-only profile, else the setting.
    public func permissionMode(for profile: ChatProfile?) -> ClaudePermissionMode {
        profile?.autonomy == .readOnly ? .plan : permissionMode
    }

    public func options(for request: ChatTurnRequest) -> ClaudeLaunchOptions {
        let readOnly = request.profile?.autonomy == .readOnly
        return ClaudeLaunchOptions(model: AgentModelChoice.resolve(chat: request.model, profile: request.profile?.model, setting: model),
                            permissionMode: permissionMode(for: request.profile), interactiveHostPrompts: interactiveApprovals,
                            resumeSessionID: request.resumeSessionID, additionalDirectories: additionalDirectories,
                            includePartialMessages: true,
                            effort: AgentModelChoice.resolve(chat: request.effort, profile: request.profile?.effort, setting: effort),
                            disallowedTools: readOnly ? Self.readOnlyDisallowedTools : [])
    }

    public static let initializeRequestID = "pre-init"

    public func processRequest(for request: ChatTurnRequest) -> ProcessRequest {
        let prompt = AgentPromptBuilder.prompt(for: request)
        var process = ProcessRequest(executable: executable, arguments: options(for: request).arguments(prompt: prompt),
                                     workingDirectory: workingDirectory, terminationGracePeriod: 2)
        if interactiveApprovals {
            var input = ClaudeControlCodec.initializeRequest(requestID: Self.initializeRequestID) ?? Data()
            input.append(ClaudeControlCodec.userMessage(prompt) ?? Data())
            process.stdin = input
            process.keepsStdinOpen = true
        }
        return process
    }

    public func stream(_ request: ChatTurnRequest) -> AsyncStream<AgentEvent> {
        stream(request, control: ChatTurnControl())
    }

    public func stream(_ request: ChatTurnRequest, control: ChatTurnControl) -> AsyncStream<AgentEvent> {
        let process = processRequest(for: request)
        let executable = executable
        // Claude reports real paths (`/private/tmp/…` for `/tmp/…`), so compare against both.
        let folders = Set([workingDirectory.standardizedFileURL.path, workingDirectory.resolvingSymlinksInPath().path].map { $0 + "/" })
        let runner = runner
        let environment = environment
        let interactive = interactiveApprovals
        return AsyncStream { continuation in
            let decoder = LockedDecoder(AgentStreamDecoder(parser: ClaudeStreamEventParser()))
            let handle = RunHandle()
            @Sendable func emit(_ events: [AgentEvent]) {
                for event in events {
                    continuation.yield(Self.relativize(event, to: folders, executable: executable))
                    switch event {
                    case .turnCompleted, .failed:
                        // The turn is over; end input so the CLI exits instead of waiting for another message.
                        if interactive { handle.run?.closeStdin() }
                    default: break
                    }
                }
            }
            let run = runner.startRaw(process, environmentProvider: environment, onData: { stream, chunk in
                emit(decoder.with { stream == .stdout ? $0.appendStdout(chunk) : $0.appendStderr(chunk) })
            }, onFinished: { outcome in
                control.onAnswer(nil)
                emit(decoder.with { $0.finish(outcome: outcome) })
                continuation.finish()
            })
            handle.run = run
            if interactive {
                control.onAnswer { id, decision in
                    guard let line = ClaudeControlCodec.approvalResponse(requestID: id, decision: decision) else { return false }
                    run.writeStdin(line)
                    continuation.yield(.approvalResolved(id: id))
                    return true
                }
            }
            continuation.onTermination = { _ in
                control.onAnswer(nil)
                run.cancel()
            }
        }
    }

    /// Paths inside the main folder become relative; a missing executable gets its own kind and advice.
    static func relativize(_ event: AgentEvent, to folders: Set<String>, executable: String) -> AgentEvent {
        func relative(_ path: String) -> String {
            folders.first(where: path.hasPrefix).map { String(path.dropFirst($0.count)) } ?? path
        }
        switch event {
        case let .fileEdited(edits):
            return .fileEdited(edits.map { edit in
                var edit = edit
                edit.path = relative(edit.path)
                return edit
            })
        case let .toolStarted(tool):
            var tool = tool
            tool.summary = relative(tool.summary)
            return .toolStarted(tool)
        case let .toolCompleted(tool):
            var tool = tool
            tool.summary = relative(tool.summary)
            return .toolCompleted(tool)
        case let .approvalRequested(request):
            var request = request
            request.summary = relative(request.summary)
            return .approvalRequested(request)
        case let .permissionDenied(denial):
            var denial = denial
            denial.summary = relative(denial.summary)
            return .permissionDenied(denial)
        case let .failed(.processFailed, message) where message.hasPrefix("Executable not found"):
            return .failed(kind: .missingExecutable, message: missingExecutableMessage(executable))
        default:
            return event
        }
    }

    public static func missingExecutableMessage(_ executable: String) -> String {
        "Claude Code isn’t installed, or “\(executable)” isn’t on your PATH. Install Claude Code, "
            + "or set Settings › Agents › Claude Binary."
    }
}

/// The run, once started, for callbacks that fire before `startRaw` returns.
final class RunHandle: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: ProcessRun?
    var run: ProcessRun? {
        get { lock.lock(); defer { lock.unlock() }; return stored }
        set { lock.lock(); stored = newValue; lock.unlock() }
    }
}

/// Serializes parser access from the process runner's serial callback queue and the finish callback.
final class LockedDecoder<Parser: AgentStreamParser>: @unchecked Sendable {
    private var decoder: AgentStreamDecoder<Parser>
    private let lock = NSLock()

    init(_ decoder: AgentStreamDecoder<Parser>) { self.decoder = decoder }

    func with<T>(_ body: (inout AgentStreamDecoder<Parser>) -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body(&decoder)
    }
}

/// The prompt text a CLI agent receives: the profile's instructions on the first turn, the
/// message, its attached context and, for questions about Pre, the bundled Help topic's path.
/// The CLI keeps the conversation itself (`--resume`), so earlier turns are included only
/// when there's no session to resume.
public enum AgentPromptBuilder {
    /// Upper bound on attached context, so a huge file can't exceed the argument limit.
    public static let attachmentLimit = 200_000

    public static func prompt(for request: ChatTurnRequest) -> String {
        var parts: [String] = []
        let resuming = request.resumeSessionID?.isEmpty == false
        let instructions = request.profile?.instructions.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        // A resumed session already has the instructions, unless the profile changed since the last message.
        let previous = request.history.last { $0.role == .user }?.profile.map(ChatProfile.migratedName)
        let switched = resuming && previous != nil && previous != request.profile?.name
        if !resuming, !instructions.isEmpty {
            parts.append("Instructions for this chat:\n" + instructions)
        } else if switched {
            parts.append(instructions.isEmpty
                ? "From now on, earlier instructions for this chat no longer apply."
                : "Instructions for this chat from now on (they replace earlier ones):\n" + instructions)
        }
        if !resuming {
            let earlier = request.history.filter { $0.role != .notice }.suffix(20).map { message in
                (message.role == .user ? "User: " : "Assistant: ") + String(message.text.prefix(4000))
            }
            if !earlier.isEmpty { parts.append("Earlier conversation:\n" + earlier.joined(separator: "\n")) }
        }
        parts.append(request.message.text)
        var room = attachmentLimit
        var attached: [String] = []
        for attachment in request.message.attachments {
            var text = attachment.text
            guard room > 200 else { break }
            if text.utf8.count > room { text = String(text.prefix(room)) + "\n… (truncated)" }
            room -= text.utf8.count
            attached.append("[\(attachment.kind.rawValue): \(attachment.title)]\n```\n\(text)\n```")
        }
        if !attached.isEmpty { parts.append("Attached context:\n" + attached.joined(separator: "\n")) }
        if let help = request.help {
            parts.append("For this question about the Pre editor, use its User Guide topic “\(help.topicTitle) › \(help.heading)”:\n"
                + help.text)
        }
        return parts.joined(separator: "\n\n")
    }
}
