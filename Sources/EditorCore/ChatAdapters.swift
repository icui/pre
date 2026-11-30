import Foundation

#if canImport(FoundationModels)
import FoundationModels
#endif

/// One turn sent to a chat adapter: the earlier transcript, the new message with its attached
/// context, the bundled Help passage chosen for it (if the question is about Pre), its permission
/// level, and any pinned / relevance-selected skills.
public struct ChatTurnRequest: Sendable {
    public var history: [ChatMessage]
    public var message: ChatDraft
    public var help: HelpPassage?
    /// How much autonomy the agent has for this turn.
    public var permission: AgentPermissionLevel
    /// Skills explicitly pinned for this turn; nil resolves `message.skills` from the catalog.
    public var pinnedSkills: [AgentSkill]?
    /// Additional skills picked by relevance (used on device within context budget).
    public var relevantSkills: [AgentSkill]
    /// The CLI session to continue (`claude --resume`), from the chat's earlier turns.
    public var resumeSessionID: String?
    /// The chat's model and effort (`ChatSession.model`/`effort`); nil leaves them to workspace settings.
    public var model: String?
    public var effort: String?
    /// `pre-mcp` in propose mode for this chat, so the agent can read and propose plan changes.
    public var planServer: PlanMCPLaunch?

    public init(history: [ChatMessage], message: ChatDraft, help: HelpPassage? = nil,
                permission: AgentPermissionLevel? = nil,
                pinnedSkills: [AgentSkill]? = nil, relevantSkills: [AgentSkill] = [],
                resumeSessionID: String? = nil, model: String? = nil, effort: String? = nil,
                planServer: PlanMCPLaunch? = nil) {
        self.planServer = planServer
        self.model = model
        self.effort = effort
        self.history = history
        self.message = message
        self.help = help
        self.permission = permission ?? message.permission
        self.pinnedSkills = pinnedSkills
        self.relevantSkills = relevantSkills
        self.resumeSessionID = resumeSessionID
    }

    /// Pinned skills for this turn: explicit `pinnedSkills` when supplied, else `message.skills`
    /// resolved from `catalog`.
    public func resolvedPinnedSkills(catalog: SkillCatalog = .bundled) -> [AgentSkill] {
        if let pinnedSkills { return pinnedSkills }
        return catalog.pinned(named: message.skills)
    }

    /// Combined instruction text for prompt injection: pinned skill bodies (when `includeFileBackedSkills`
    /// is true, or always for inline-only skills without a file on disk).
    public func effectiveInstructions(includeFileBackedSkills: Bool = true, catalog: SkillCatalog = .bundled) -> String {
        var parts: [String] = []
        for skill in resolvedPinnedSkills(catalog: catalog) {
            if !includeFileBackedSkills, skill.fileURL != nil { continue }
            let body = skill.body.trimmingCharacters(in: .whitespacesAndNewlines)
            if !body.isEmpty { parts.append(body) }
        }
        return parts.joined(separator: "\n\n")
    }
}

/// A chat provider behind the common `AgentEvent` model. The chat view consumes the stream;
/// cancelling the consuming task stops the turn.
public protocol ChatAdapter: Sendable {
    var provider: ChatProvider { get }
    func availability() -> InterfaceModelAvailability
    func stream(_ request: ChatTurnRequest) -> AsyncStream<AgentEvent>
    /// The same, for a provider that can ask for approval: answers come back through `control`.
    func stream(_ request: ChatTurnRequest, control: ChatTurnControl) -> AsyncStream<AgentEvent>
}

public extension ChatAdapter {
    func stream(_ request: ChatTurnRequest, control: ChatTurnControl) -> AsyncStream<AgentEvent> { stream(request) }
}

/// The way back into a running turn: the chat answers an `approvalRequested` event here and the
/// adapter forwards it to the provider. Answers for a turn that has ended are ignored.
public final class ChatTurnControl: @unchecked Sendable {
    /// The permission level and pinned skills this running turn was started with, so mid-turn
    /// changes queue instead of steering into a turn running under different settings.
    public let permission: AgentPermissionLevel
    public let skills: [String]
    private let lock = NSLock()
    private var handler: (@Sendable (String, AgentApprovalDecision) -> Bool)?
    private var steerHandler: (@Sendable (ChatDraft) -> Bool)?

    public init(permission: AgentPermissionLevel = .ask, skills: [String] = []) {
        self.permission = permission
        self.skills = skills
    }

    /// Set by the adapter while its turn can take answers; returns whether the answer was sent.
    public func onAnswer(_ handler: (@Sendable (String, AgentApprovalDecision) -> Bool)?) {
        lock.lock()
        self.handler = handler
        lock.unlock()
    }

    @discardableResult
    public func answer(_ requestID: String, _ decision: AgentApprovalDecision) -> Bool {
        lock.lock()
        let handler = handler
        lock.unlock()
        return handler?(requestID, decision) ?? false
    }

    /// Set by adapters whose running turn can take another message (Antigravity / Codex steering).
    public func onSteer(_ handler: (@Sendable (ChatDraft) -> Bool)?) {
        lock.lock()
        steerHandler = handler
        lock.unlock()
    }

    /// Whether the running turn takes messages now, rather than queueing them.
    public var canSteer: Bool {
        lock.lock()
        defer { lock.unlock() }
        return steerHandler != nil
    }

    /// Sends `draft` into the running turn; false when the chat should queue it instead.
    public func steer(_ draft: ChatDraft) -> Bool {
        lock.lock()
        let handler = steerHandler
        lock.unlock()
        return handler?(draft) ?? false
    }
}

// MARK: - Fixture

/// Replays a recorded-style transcript with delays: text deltas, a tool call and, for requests
/// that ask for a change, a reported (not real) edit, so the badge passes running → review.
public struct FixtureChatAdapter: ChatAdapter {
    public let provider = ChatProvider.fixture
    public var delay: Duration

    public init(delay: Duration = .milliseconds(60)) {
        self.delay = delay
    }

    public func availability() -> InterfaceModelAvailability {
        .available(variant: "Fixture", contextSize: 8192)
    }

    public func events(for request: ChatTurnRequest) -> [AgentEvent] {
        let text = request.message.text
        let lowered = text.lowercased()
        let asksForChange = ["fix", "edit", "change", "add", "rename", "refactor"].contains { lowered.contains($0) }
        var events: [AgentEvent] = [
            .sessionStarted(sessionID: "fixture-session", model: "fixture", permissionMode: "read-only"),
            .turnStarted(turnID: nil),
        ]
        let reply: String
        if let help = request.help {
            reply = "From the Pre User Guide (\(help.topicTitle) › \(help.heading)):\n\n\(help.text)"
        } else {
            let context = request.message.attachments.map(\.title)
            let seen = context.isEmpty ? "no attached context" : "the attached " + context.joined(separator: ", ")
            reply = "This is a fixture reply to “\(ChatSession.title(for: text))”, written with \(seen).\n\n"
                + "```swift\nlet answer = 42\n```\n\nSend a follow-up or press Stop to try the chat controls."
        }
        events.append(.toolStarted(AgentToolActivity(id: "fixture-read", name: "Read",
            summary: request.message.attachments.first?.title ?? "workspace summary", status: .running)))
        events.append(.toolCompleted(AgentToolActivity(id: "fixture-read", name: "Read",
            summary: request.message.attachments.first?.title ?? "workspace summary", status: .completed)))
        events += Self.chunks(reply).map { .assistantTextDelta(messageID: "fixture-reply", text: $0) }
        if asksForChange {
            events.append(.fileEdited([AgentFileEdit(path: "Fixture/Example.swift", kind: .update)]))
        }
        events.append(.turnCompleted(summary: nil, usage: AgentUsage(inputTokens: text.count / 3, outputTokens: reply.count / 3)))
        return events
    }

    /// Splits text into word-sized pieces, keeping whitespace, as a provider streams deltas.
    public static func chunks(_ text: String) -> [String] {
        var pieces: [String] = []
        var current = ""
        for character in text {
            current.append(character)
            if character == " " || character == "\n" {
                pieces.append(current)
                current = ""
            }
        }
        if !current.isEmpty { pieces.append(current) }
        return pieces
    }

    public func stream(_ request: ChatTurnRequest) -> AsyncStream<AgentEvent> {
        let events = events(for: request)
        let delay = delay
        return AsyncStream { continuation in
            let task = Task {
                for event in events {
                    try? await Task.sleep(for: delay)
                    if Task.isCancelled { break }
                    continuation.yield(event)
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

// MARK: - Prompt

/// Builds the on-device model's prompt within its context window: the new message and its
/// attachments first, then the Help passage, then as much earlier conversation as fits.
public enum ChatPromptBuilder {
    public static let instructions = """
        You are the on-device assistant inside Pre, a native macOS code editor. Answer the user's \
        question directly and concisely. Use Markdown, and put code in fenced code blocks with a language. \
        You cannot see files, edit files or run commands; use only the context included in the prompt. \
        When a Pre User Guide passage is included, base answers about Pre on it and don't invent menus or settings.
        """

    /// Tokens reserved for pinned and relevance-selected skills in the on-device system prompt,
    /// leaving room for the user's message, attachments, and reply.
    public static func skillBudget(contextTokens: Int) -> Int {
        min(800, max(200, (contextTokens - responseTokens) / 4))
    }

    /// The session instructions for a request: Pre's own, then pinned skills, then
    /// relevance-selected skills within `skillBudget`.
    public static func instructions(
        for request: ChatTurnRequest,
        contextTokens: Int = 4096,
        skillCatalog: SkillCatalog = .bundled
    ) -> String {
        let budget = skillBudget(contextTokens: contextTokens)
        let pinned = request.resolvedPinnedSkills(catalog: skillCatalog)
        let selection: SkillCatalog.OnDeviceSelection
        if !request.relevantSkills.isEmpty {
            let preselected = skillCatalog.selectForOnDevice(message: "", pinned: pinned, tokenBudget: budget)
            var remaining = max(0, budget - preselected.pinned.reduce(0) { $0 + estimatedTokens($1.body) })
            var relevant: [AgentSkill] = []
            for skill in request.relevantSkills where !preselected.pinned.contains(where: { $0.id == skill.id }) {
                let cost = estimatedTokens(SkillCatalog.formattedRelevantSkill(skill))
                guard cost <= remaining else { continue }
                relevant.append(skill)
                remaining -= cost
            }
            selection = SkillCatalog.OnDeviceSelection(pinned: preselected.pinned, relevant: relevant)
        } else if request.help != nil {
            // Keep explicitly pinned skills, but don't auto-attach unpinned skills when a Pre User Guide
            // passage was already matched for a question about Pre.
            selection = skillCatalog.selectForOnDevice(message: "", pinned: pinned, tokenBudget: budget)
        } else {
            selection = skillCatalog.selectForOnDevice(message: request.message.text, pinned: pinned, tokenBudget: budget)
        }

        var parts = [instructions]
        for skill in selection.pinned {
            let body = skill.body.trimmingCharacters(in: .whitespacesAndNewlines)
            if !body.isEmpty { parts.append(body) }
        }
        for skill in selection.relevant {
            parts.append(SkillCatalog.formattedRelevantSkill(skill))
        }
        return parts.joined(separator: "\n\n")
    }

    /// Tokens kept free for the reply.
    public static let responseTokens = 1024

    /// A conservative estimate (about 3 bytes per token for code and English).
    public static func estimatedTokens(_ text: String) -> Int { (text.utf8.count + 2) / 3 }

    public static func prompt(for request: ChatTurnRequest, contextTokens: Int, skillCatalog: SkillCatalog = .bundled) -> String {
        var budget = contextTokens - responseTokens - estimatedTokens(instructions(for: request, contextTokens: contextTokens, skillCatalog: skillCatalog)) - 64
        var question = request.message.text
        let questionLimit = max(256, budget / 2) * 3
        if question.utf8.count > questionLimit { question = String(question.prefix(questionLimit)) + " …" }
        let questionPart = "Question:\n" + question
        budget -= estimatedTokens(questionPart)

        var helpPart = ""
        if let help = request.help {
            let candidate = "Pre User Guide — \(help.topicTitle) › \(help.heading):\n\(help.text)\n\n"
            if estimatedTokens(candidate) <= budget / 2 {
                helpPart = candidate
                budget -= estimatedTokens(candidate)
            }
        }

        // Keep room for earlier turns so a large attachment doesn't cut the conversation off.
        let historyReserve = request.history.isEmpty ? 0 : budget / 4
        budget -= historyReserve
        var attachmentParts: [String] = []
        for attachment in request.message.attachments {
            let header = "[\(attachment.kind.rawValue): \(attachment.title)]\n```\n"
            let footer = "\n```\n"
            let room = (budget - estimatedTokens(header + footer)) * 3
            guard room > 200 else { break }
            var text = attachment.text
            if text.utf8.count > room { text = String(text.prefix(room)) + "\n… (truncated)" }
            let part = header + text + footer
            attachmentParts.append(part)
            budget -= estimatedTokens(part)
        }
        let attachmentsPart = attachmentParts.isEmpty ? "" : "Attached context:\n" + attachmentParts.joined() + "\n"
        budget += historyReserve

        // Earlier turns, newest first, until the budget runs out.
        var historyLines: [String] = []
        for message in request.history.reversed() where message.role != .notice {
            var text = message.text
            if text.count > 1500 { text = String(text.prefix(1500)) + " …" }
            let line = (message.role == .user ? "User: " : "Assistant: ") + text + "\n"
            let cost = estimatedTokens(line)
            guard cost <= budget else { break }
            historyLines.insert(line, at: 0)
            budget -= cost
        }
        let historyPart = historyLines.isEmpty ? "" : "Earlier conversation:\n" + historyLines.joined() + "\n"
        return historyPart + helpPart + attachmentsPart + questionPart
    }
}

// MARK: - On-device model

/// Chat with Apple's on-device Foundation Model: a fresh single-turn session per message (the
/// prompt carries the bounded earlier conversation), streamed snapshots turned into deltas,
/// and cancellation through the consuming task.
public struct OnDeviceChatAdapter: ChatAdapter {
    public let provider = ChatProvider.onDevice
    public var skillCatalog: SkillCatalog

    public init(skillCatalog: SkillCatalog = .bundled) {
        self.skillCatalog = skillCatalog
    }

    public func availability() -> InterfaceModelAvailability {
        AFM3InterfaceIntelligence.shared.availability()
    }

    public func stream(_ request: ChatTurnRequest) -> AsyncStream<AgentEvent> {
        let status = availability()
        let skillCatalog = skillCatalog
        return AsyncStream { continuation in
            guard case let .available(variant, contextSize) = status else {
                continuation.yield(.failed(kind: .other, message: status.statusSummary))
                continuation.finish()
                return
            }
            #if canImport(FoundationModels)
            let task = Task {
                continuation.yield(.sessionStarted(sessionID: UUID().uuidString, model: variant, permissionMode: nil))
                let prompt = ChatPromptBuilder.prompt(for: request, contextTokens: contextSize, skillCatalog: skillCatalog)
                let session = LanguageModelSession(
                    model: SystemLanguageModel.default,
                    instructions: ChatPromptBuilder.instructions(for: request, contextTokens: contextSize, skillCatalog: skillCatalog)
                )
                let options = GenerationOptions(maximumResponseTokens: ChatPromptBuilder.responseTokens)
                var sent = ""
                do {
                    for try await snapshot in session.streamResponse(to: prompt, options: options) {
                        if Task.isCancelled { break }
                        let text = snapshot.content
                        if text.hasPrefix(sent) {
                            let delta = String(text.dropFirst(sent.count))
                            if !delta.isEmpty { continuation.yield(.assistantTextDelta(messageID: nil, text: delta)) }
                        } else {
                            continuation.yield(.assistantMessage(messageID: nil, text: text))
                        }
                        sent = text
                    }
                    if Task.isCancelled {
                        continuation.yield(.cancelled(message: nil))
                    } else {
                        continuation.yield(.turnCompleted(summary: nil, usage: nil))
                    }
                } catch is CancellationError {
                    continuation.yield(.cancelled(message: nil))
                } catch let error as LanguageModelSession.GenerationError {
                    continuation.yield(.failed(kind: .other, message: Self.message(for: error)))
                } catch {
                    continuation.yield(.failed(kind: .other, message: error.localizedDescription))
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
            #else
            continuation.yield(.failed(kind: .other, message: InterfaceModelUnavailableReason.unsupportedOS.displayMessage))
            continuation.finish()
            #endif
        }
    }

    #if canImport(FoundationModels)
    static func message(for error: LanguageModelSession.GenerationError) -> String {
        switch error {
        case .exceededContextWindowSize:
            "The conversation is too long for the on-device model. Start a new chat or attach less context."
        case .guardrailViolation:
            "The on-device model declined to answer this request."
        case .assetsUnavailable:
            InterfaceModelUnavailableReason.modelNotReady.displayMessage
        case .rateLimited:
            "The on-device model is busy. Try again in a moment."
        default:
            "The on-device model couldn't answer: \(error.localizedDescription)"
        }
    }
    #endif
}
