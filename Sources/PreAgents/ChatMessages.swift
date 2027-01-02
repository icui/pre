import Foundation

/// Who answers a chat. CLI agents (Claude Code, Codex, Antigravity) join in steps 18–19b.
public enum ChatProvider: String, Codable, Hashable, Sendable, CaseIterable {
    /// A recorded transcript replayed with delays, for trying the chat view without a model.
    case fixture
    /// The installed Claude Code CLI (PLAN step 18).
    case claude
    case codex
    /// The installed Antigravity CLI over ACP (`agy acp`, PLAN step 19b).
    case antigravity

    public var descriptor: AgentProviderDescriptor { .descriptor(for: self) }

    public var displayName: String { descriptor.displayName }

    /// The CLI provider behind this chat provider, if any.
    public var agentProvider: AgentProvider? { descriptor.agentProvider }

    /// Short label for the sidebar row's detail.
    public var shortName: String { descriptor.shortName }
}

/// Context the person attached to a chat message: shown as a removable pill before Send
/// and listed with the message afterwards, so it's clear exactly what the agent saw.
public struct ChatAttachment: Identifiable, Hashable, Codable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case file, selection, findResults, problems, changes, reviewComment, helpTopic, terminal, build
        /// A pull request's failing CI check with its failed-step log.
        case check
        /// A pasted image saved under `.pre/chats/images/` (`ChatImages`); `path` is the absolute file path.
        case image
        case pane = "view"
    }

    public var id: UUID
    public var kind: Kind
    /// Pill label: a file name, `Parser.swift:12–30`, `Find “tasks.json”`.
    public var title: String
    /// The text passed to the agent (already bounded by the caller).
    public var text: String
    /// The file the context came from, relative to the main folder when inside it.
    public var path: String?
    /// Where and when the snapshot was taken, such as `iPad · main at 1a2b3c4 · unsaved edits · …`.
    /// The agent sees it too: its own copy, often on another machine, may differ.
    public var origin: String?

    public init(id: UUID = UUID(), kind: Kind, title: String, text: String, path: String? = nil, origin: String? = nil) {
        self.id = id
        self.kind = kind
        self.title = title
        self.text = text
        self.path = path
        self.origin = origin
    }

    public func from(_ origin: String?) -> ChatAttachment {
        var copy = self
        copy.origin = origin
        return copy
    }

    /// The most text one attachment may carry; longer selections and files are cut here.
    public static let textLimit = 12_000

    public static func bounded(_ text: String, limit: Int = textLimit) -> String {
        guard text.count > limit else { return text }
        return String(text.prefix(limit)) + "\n… (truncated)"
    }
}

/// One message in a chat transcript.
public struct ChatMessage: Identifiable, Hashable, Codable, Sendable {
    public enum Role: String, Codable, Sendable {
        case user, assistant
        /// Pre's own line in the transcript: a stop, a failure or a revert.
        case notice
        /// A routine tool call or file edit; runs of them collapse into one line (`ChatTranscript`).
        case activity
        /// Approval status in the folded transcript. The actionable prompt lives in the run.
        case approval

        /// The person's and the agent's words, as opposed to Pre's own lines.
        public var isConversation: Bool { self == .user || self == .assistant }
    }

    public var id: UUID
    public var role: Role
    public var text: String
    /// Short user-facing label shown in the transcript instead of a generated prompt in `text`.
    public var displayText: String?
    public var attachments: [ChatAttachment]
    /// The bundled Help topic passed to the model with this message, if any.
    public var helpTopic: String?
    /// The permission level a user message was sent with.
    public var permission: AgentPermissionLevel?
    /// Skill names (`SKILL.md`) pinned when a user message was sent.
    public var skills: [String]

    /// What the transcript shows for this message.
    public var visibleText: String { displayText ?? text }

    public init(id: UUID = UUID(), role: Role, text: String, displayText: String? = nil,
                attachments: [ChatAttachment] = [], helpTopic: String? = nil,
                permission: AgentPermissionLevel? = nil, skills: [String] = []) {
        self.id = id
        self.role = role
        self.text = text
        self.displayText = displayText
        self.attachments = attachments
        self.helpTopic = helpTopic
        self.permission = permission
        self.skills = skills
    }
}

/// A queued follow-up, sent when the running turn ends.
public struct ChatDraft: Hashable, Codable, Sendable {
    public var text: String
    /// Short user-facing label shown in the transcript instead of a generated prompt in `text`.
    public var displayText: String?
    public var attachments: [ChatAttachment]
    /// The permission level selected when the message was sent, so a queued message keeps it.
    public let permission: AgentPermissionLevel
    /// The skill names pinned when the message was sent.
    public let skills: [String]

    /// What the transcript and queue notice show for this draft.
    public var visibleText: String { displayText ?? text }

    public init(text: String, displayText: String? = nil, attachments: [ChatAttachment] = [],
                permission: AgentPermissionLevel = .ask, skills: [String] = []) {
        self.text = text
        self.displayText = displayText
        self.attachments = attachments
        self.permission = permission
        self.skills = skills
    }
}
