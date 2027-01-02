import Foundation
import PreCore
import PreExecution

/// One turn sent to a chat adapter: the earlier transcript, the new message with its attached
/// context, the bundled Help passage chosen for it (if the question is about Pre), its permission
/// level, and any pinned skills.
public struct ChatTurnRequest: Sendable {
    public var history: [ChatMessage]
    public var message: ChatDraft
    public var help: HelpPassage?
    /// How much autonomy the agent has for this turn.
    public var permission: AgentPermissionLevel
    /// Skills explicitly pinned for this turn; nil resolves `message.skills` from the catalog.
    public var pinnedSkills: [AgentSkill]?
    /// The CLI session to continue (`claude --resume`), from the chat's earlier turns.
    public var resumeSessionID: String?
    /// The chat's model and effort (`ChatSession.model`/`effort`); nil leaves them to workspace settings.
    public var model: String?
    public var effort: String?
    /// `pre-mcp` in propose mode for this chat, so the agent can read and propose plan changes.
    public var planServer: PlanMCPLaunch?

    public init(history: [ChatMessage], message: ChatDraft, help: HelpPassage? = nil,
                permission: AgentPermissionLevel? = nil,
                pinnedSkills: [AgentSkill]? = nil,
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
        self.resumeSessionID = resumeSessionID
    }

    /// Pinned skills for this turn: explicit `pinnedSkills` when supplied, else `message.skills`
    /// resolved from `catalog`.
    public func resolvedPinnedSkills(catalog: SkillCatalog = .bundled) -> [AgentSkill] {
        if let pinnedSkills { return pinnedSkills }
        return catalog.pinned(named: message.skills)
    }

    /// Combined instruction text for prompt injection: pinned skill bodies (when `includeFileBackedSkills`
    /// is true, or always for inline-only skills without a file on disk). A skill the CLI installed
    /// itself is named rather than inlined, so it loads with its own scripts and references.
    public func effectiveInstructions(includeFileBackedSkills: Bool = true, catalog: SkillCatalog = .bundled) -> String {
        var parts: [String] = []
        for skill in resolvedPinnedSkills(catalog: catalog) {
            if !includeFileBackedSkills, skill.fileURL != nil { continue }
            if skill.provider != nil {
                parts.append("Use the `\(skill.name)` skill for this chat.")
                continue
            }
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
    /// The permission level, pinned skills, and execution account this running turn was started
    /// with, so mid-turn changes queue instead of steering into a turn running under different
    /// settings or another account.
    public let permission: AgentPermissionLevel
    public let skills: [String]
    public let account: AgentAccountBinding
    private let lock = NSLock()
    private var handler: (@Sendable (String, AgentApprovalDecision) -> Bool)?
    private var userInputHandler: (@Sendable (String, AgentUserInputResponse) -> Bool)?
    private var steerHandler: (@Sendable (ChatDraft, HelpPassage?) -> Bool)?

    public init(permission: AgentPermissionLevel = .ask, skills: [String] = [],
                account: AgentAccountBinding = .local()) {
        self.permission = permission
        self.skills = skills
        self.account = account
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

    /// Account-checked approval reply: rejects stale approvals whose account or caller's active
    /// account does not match the running turn's bound account.
    @discardableResult
    public func answer(_ request: AgentApprovalRequest, _ decision: AgentApprovalDecision,
                       expectedAccount: AgentAccountBinding) -> Bool {
        guard expectedAccount == account,
              request.account == nil || request.account == account else {
            return false
        }
        return answer(request.id, decision)
    }

    /// Set by the adapter while its turn can take answers to interactive user-input prompts.
    public func onUserInput(_ handler: (@Sendable (String, AgentUserInputResponse) -> Bool)?) {
        lock.lock()
        self.userInputHandler = handler
        lock.unlock()
    }

    @discardableResult
    public func answerUserInput(_ requestID: String, _ response: AgentUserInputResponse) -> Bool {
        lock.lock()
        let handler = userInputHandler
        lock.unlock()
        return handler?(requestID, response) ?? false
    }

    /// Set by adapters whose running turn can take another message (Antigravity / Codex steering).
    public func onSteer(_ handler: (@Sendable (ChatDraft, HelpPassage?) -> Bool)?) {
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

    /// Sends `draft`, with the Help passage chosen for it, into the running turn; false when the chat should queue it instead.
    public func steer(_ draft: ChatDraft, help: HelpPassage? = nil) -> Bool {
        lock.lock()
        let handler = steerHandler
        lock.unlock()
        return handler?(draft, help) ?? false
    }
}
