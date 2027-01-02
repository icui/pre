import Foundation
import PreCore
import PreExecution

/// Chat with the installed Claude Code CLI (PLAN step 18), verified against Claude Code 2.1.329.
///
/// Claude runs as `claude -p --output-format stream-json` in the main folder, with reference
/// folders through `--add-dir`, host skill directories through `--plugin-dir`, and
/// `--resume <session id>` when a chat's session moves to a new process. Output goes through
/// `ClaudeStreamEventParser`.
///
/// With `interactiveApprovals` (the default), each chat keeps one long-lived process
/// (`ClaudeSessionPool`, step 19d) with `--input-format stream-json --permission-prompts host`:
/// stdin carries the `initialize` request and then each message, Claude's `can_use_tool` requests
/// become `approvalRequested` events, and the chat's answers go back as `control_response` lines.
/// Stop sends Claude's `interrupt` control request and keeps the process (ending it only if the
/// interrupt times out or no session ID is known yet). Without `interactiveApprovals`, each turn
/// is a one-shot run with the prompt after `--` and `--permission-prompts none`, so anything that
/// would ask is denied and reported.
public struct ClaudeChatAdapter: ChatAdapter {
    public let provider = ChatProvider.claude

    /// The `claude` executable: a name resolved on PATH, or a path.
    public var executable: String
    public var workingDirectory: URL
    public var additionalDirectories: [URL]
    /// Host plugin directories passed via `--plugin-dir` so Claude discovers Pre's skills.
    public var pluginDirectories: [URL]
    public var skillCatalog: SkillCatalog
    public var model: String?
    public var effort: String?
    /// Answer Claude's approval prompts in the chat (`agent.claude.interactiveApprovals`).
    public var interactiveApprovals: Bool
    /// The login-shell environment (awaited before launch).
    public var environment: @Sendable () async -> [String: String]
    public var runner: ProcessRunner
    /// The window's Claude processes, one per chat, for interactive turns.
    public let sessions: ClaudeSessionPool

    public init(executable: String = "claude", workingDirectory: URL, additionalDirectories: [URL] = [],
                pluginDirectories: [URL] = [], skillCatalog: SkillCatalog = .bundled,
                model: String? = nil, effort: String? = nil,
                interactiveApprovals: Bool = true,
                environment: @escaping @Sendable () async -> [String: String] = { ProcessInfo.processInfo.environment },
                runner: ProcessRunner = .shared, sessions: ClaudeSessionPool? = nil) {
        self.executable = executable.isEmpty ? AgentProvider.claude.defaultExecutableName : executable
        self.sessions = sessions ?? ClaudeSessionPool(spec: .claude(executable: executable), workingDirectory: workingDirectory,
                                                      environment: environment, runner: runner)
        self.workingDirectory = workingDirectory
        self.additionalDirectories = additionalDirectories
        self.pluginDirectories = pluginDirectories
        self.skillCatalog = skillCatalog
        self.model = model
        self.effort = effort
        self.interactiveApprovals = interactiveApprovals
        self.environment = environment
        self.runner = runner
    }

    public static var readOnlyDisallowedTools: [String] { AgentPermissionManager.claudePlanDisallowedTools }

    public func options(for request: ChatTurnRequest) -> ClaudeLaunchOptions {
        ClaudeLaunchOptions(model: AgentModelChoice.resolve(chat: request.model, setting: model),
                            permissionMode: AgentPermissionManager.claudeMode(for: request.permission),
                            interactiveHostPrompts: interactiveApprovals,
                            resumeSessionID: request.resumeSessionID, additionalDirectories: additionalDirectories,
                            pluginDirectories: pluginDirectories,
                            includePartialMessages: true,
                            effort: AgentModelChoice.resolve(chat: request.effort, setting: effort),
                            disallowedTools: AgentPermissionManager.claudeDisallowedTools(for: request.permission),
                            planServer: request.planServer)
    }

    public static let initializeRequestID = "pre-init"

    public func processRequest(for request: ChatTurnRequest) -> ProcessRequest {
        // A one-shot run takes its prompt as an argument, which can't carry images: list their files instead.
        let prompt = AgentPromptBuilder.prompt(for: request, delivery: .claudePluginDir, skillCatalog: skillCatalog,
                                               imagePaths: !interactiveApprovals)
        var process = ProcessRequest(executable: executable, arguments: options(for: request).arguments(prompt: prompt),
                                     workingDirectory: workingDirectory, terminationGracePeriod: 2)
        if interactiveApprovals {
            var input = ClaudeControlCodec.initializeRequest(requestID: Self.initializeRequestID) ?? Data()
            input.append(ClaudeControlCodec.userMessage(prompt, images: ChatImages.payloads(in: request.message.attachments)) ?? Data())
            process.stdin = input
            process.keepsStdinOpen = true
        }
        return process
    }

    public func stream(_ request: ChatTurnRequest) -> AsyncStream<AgentEvent> {
        stream(request, control: ChatTurnControl())
    }

    public func stream(_ request: ChatTurnRequest, control: ChatTurnControl) -> AsyncStream<AgentEvent> {
        let executable = executable
        let folders = folders
        if interactiveApprovals {
            return persistentStream(request, control: control, folders: folders)
        }
        let process = processRequest(for: request)
        let runner = runner
        let environment = sessions.spec.environmentProvider(environment)
        return AsyncStream { continuation in
            let decoder = LockedDecoder(AgentStreamDecoder(parser: ClaudeStreamEventParser()))
            @Sendable func emit(_ events: [AgentEvent]) {
                for event in events {
                    continuation.yield(event
                        .relativized(to: folders)
                        .mappingMissingExecutable(provider: .claude, executable: executable))
                }
            }
            let run = runner.startRaw(process, environmentProvider: environment, onData: { stream, chunk in
                emit(decoder.with { stream == .stdout ? $0.appendStdout(chunk) : $0.appendStderr(chunk) })
            }, onFinished: { outcome in
                control.onAnswer(nil)
                emit(decoder.with { $0.finish(outcome: outcome) })
                continuation.finish()
            })
            continuation.onTermination = { _ in
                control.onAnswer(nil)
                run.cancel()
            }
        }
    }

    /// Claude reports real paths (`/private/tmp/…` for `/tmp/…`), so paths are compared against both.
    private var folders: Set<String> {
        Set([workingDirectory.standardizedFileURL.path, workingDirectory.resolvingSymlinksInPath().path].map { $0 + "/" })
    }

    /// An interactive turn in the chat's long-lived process.
    private func persistentStream(_ request: ChatTurnRequest, control: ChatTurnControl, folders: Set<String>) -> AsyncStream<AgentEvent> {
        let sessions = sessions
        let options = options(for: request)
        let prompt = AgentPromptBuilder.prompt(for: request, delivery: .claudePluginDir, skillCatalog: skillCatalog)
        let message = ClaudeControlCodec.userMessage(prompt, images: ChatImages.payloads(in: request.message.attachments)) ?? Data()
        return turnStream(control: control, folders: folders) { emit, finish in
            sessions.startTurn(options, message: message, emit: emit, finish: finish)
        }
    }

    /// Whether sending `request` would end the chat's process, and its background work with it.
    public func needsRelaunch(_ request: ChatTurnRequest) -> Bool {
        interactiveApprovals && sessions.needsRelaunch(options(for: request))
    }

    /// The turn Claude started by itself in `sessionID` (a background command finished), if one is waiting.
    public func selfStartedStream(session sessionID: String, control: ChatTurnControl) -> AsyncStream<AgentEvent> {
        let sessions = sessions
        return turnStream(control: control, folders: folders) { emit, finish in
            sessions.claimSelfStartedTurn(session: sessionID, emit: emit, finish: finish)
        }
    }

    /// A pool turn's events, with the chat's answers and Stop wired back to it. Empty when `start` returns nil.
    private func turnStream(control: ChatTurnControl, folders: Set<String>,
                            start: (@escaping @Sendable (AgentEvent) -> Void, @escaping @Sendable () -> Void) -> ClaudeSessionPool.TurnHandle?) -> AsyncStream<AgentEvent> {
        let sessions = sessions
        let executable = executable
        return AsyncStream { continuation in
            let turn = start({ event in
                continuation.yield(event
                    .relativized(to: folders)
                    .mappingMissingExecutable(provider: .claude, executable: executable))
            }, {
                control.onAnswer(nil)
                control.onUserInput(nil)
                continuation.finish()
            })
            guard let turn else { return continuation.finish() }
            control.onAnswer { id, decision in
                guard sessions.answer(turn, id, decision) else { return false }
                continuation.yield(.approvalResolved(id: id))
                return true
            }
            control.onUserInput { id, response in
                guard sessions.answerUserInput(turn, id, response) else { return false }
                continuation.yield(.userInputResolved(id: id))
                return true
            }
            continuation.onTermination = { _ in
                control.onAnswer(nil)
                control.onUserInput(nil)
                sessions.cancel(turn)
            }
        }
    }

    public static func missingExecutableMessage(_ executable: String) -> String {
        AgentProvider.claude.missingExecutableMessage(executable)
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

/// The prompt text a CLI agent receives: pinned skill instructions on the first turn (when the
/// provider doesn't take file-backed skills natively), the message, its attached context and,
/// for questions about Pre, the bundled Help topic's passage.
/// The CLI keeps the conversation itself (`--resume`), so earlier turns are included only
/// when there's no session to resume.
public enum AgentPromptBuilder {
    /// Upper bound on attached context, so a huge file can't exceed the argument limit.
    public static let attachmentLimit = 200_000

    /// Image attachments aren't part of the text: adapters send them natively
    /// (`ChatImages.payloads`). With `imagePaths`, for a channel that can't carry images, the
    /// text lists their files so the agent can open them.
    public static func prompt(for request: ChatTurnRequest,
                              delivery: AgentSkillDelivery = .promptInjection,
                              skillCatalog: SkillCatalog = .bundled,
                              imagePaths: Bool = false) -> String {
        var parts: [String] = []
        let resuming = request.resumeSessionID?.isEmpty == false
        let instructions = request.effectiveInstructions(
            includeFileBackedSkills: delivery.inlinesPinnedSkillsInPrompt,
            catalog: skillCatalog
        )
        // A resumed session already has the pinned skill instructions, unless the skill list changed since the last message.
        let previousSkills = request.history.last { $0.role == .user }.map { normalizeSkillNames($0.skills) }
        let currentSkills = request.resolvedPinnedSkills(catalog: skillCatalog).map(\.key)
        let switched = resuming && delivery.inlinesPinnedSkillsInPrompt
            && previousSkills != nil && previousSkills != currentSkills
        if !resuming, !instructions.isEmpty {
            parts.append("Instructions for this chat:\n" + instructions)
        } else if switched {
            parts.append(instructions.isEmpty
                ? "From now on, earlier instructions for this chat no longer apply."
                : "Instructions for this chat from now on (they replace earlier ones):\n" + instructions)
        }
        if !resuming {
            let earlier = request.history.filter { $0.role.isConversation }.suffix(20).map { message in
                (message.role == .user ? "User: " : "Assistant: ") + String(message.text.prefix(4000))
            }
            if !earlier.isEmpty { parts.append("Earlier conversation:\n" + earlier.joined(separator: "\n")) }
        }
        if !request.message.text.isEmpty { parts.append(request.message.text) }
        var room = attachmentLimit
        var attached: [String] = []
        for attachment in request.message.attachments where attachment.kind != .image {
            guard room > 200 else { break }
            // Files and selections name their workspace path, so the agent can open the file itself.
            let isFile = attachment.kind == .file || attachment.kind == .selection
            let path = isFile ? attachment.path.flatMap { $0.isEmpty ? nil : $0 } : nil
            let header = "[\(attachment.kind.rawValue): \(path.map { attachment.kind == .selection ? attachment.title + " in " + $0 : $0 } ?? attachment.title)]"
                + (attachment.origin.map { "\nSnapshot from: " + $0 } ?? "")
            if let path, attachment.kind == .file, attachment.text.isEmpty {
                attached.append(header + "\nNot included as text; open `\(path)` to read it.")
                continue
            }
            var text = attachment.text
            var truncated = text.hasSuffix("\n… (truncated)")
            if text.utf8.count > room {
                text = String(text.prefix(room)) + "\n… (truncated)"
                truncated = true
            }
            room -= text.utf8.count
            let rest = truncated ? path.map { "\nOpen `\($0)` to read the rest." } ?? "" : ""
            attached.append(header + "\n```\n\(text)\n```" + rest)
        }
        if !attached.isEmpty { parts.append("Attached context:\n" + attached.joined(separator: "\n")) }
        let images = request.message.attachments.filter { $0.kind == .image }.compactMap(\.path)
        if imagePaths, !images.isEmpty {
            parts.append("Attached images (open these files to see them):\n" + images.joined(separator: "\n"))
        }
        if let help = request.help {
            parts.append("For this question about the Pre editor, use its Pre Help topic “\(help.topicTitle) › \(help.heading)”:\n"
                + help.text)
        }
        return parts.joined(separator: "\n\n")
    }

    private static func normalizeSkillNames(_ names: [String]) -> [String] {
        var seen: Set<String> = []
        var result: [String] = []
        for name in names {
            let key = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if !key.isEmpty, seen.insert(key).inserted { result.append(key) }
        }
        return result
    }
}
