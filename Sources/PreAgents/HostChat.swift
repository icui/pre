import Foundation
import PreCore

/// One chat turn as a client sends it to an execution host (`startChat`). The host adds what only it
/// knows: the folder, its login-shell environment, the installed CLI and the account's profile.
public struct HostChatTurn: Codable, Equatable, Sendable {
    /// A pinned skill with its text: the client's skill files aren't on the host.
    public struct Skill: Codable, Equatable, Sendable {
        public var name: String
        public var body: String
        /// Set for a skill that provider's CLI installs itself; it's named instead of included.
        public var provider: ChatProvider?

        public init(_ skill: AgentSkill) {
            name = skill.name
            body = skill.provider == nil ? skill.body : ""
            provider = skill.provider
        }

        var agentSkill: AgentSkill { AgentSkill(name: name, body: body, provider: provider) }
    }

    /// An image attachment's bytes, uploaded before the turn.
    public struct Image: Codable, Equatable, Sendable {
        public var attachment: UUID
        public var transfer: UUID
        public var size: Int

        public init(attachment: UUID, transfer: UUID, size: Int) {
            self.attachment = attachment
            self.transfer = transfer
            self.size = size
        }
    }

    public var provider: AgentProvider
    /// The command looked up on the host's PATH.
    public var executable: String
    public var history: [ChatMessage]
    public var message: ChatDraft
    public var images: [Image]
    public var help: HelpPassage?
    public var skills: [Skill]
    public var resumeSessionID: String?
    public var model: String?
    public var effort: String?
    public var codexSandbox: CodexSandboxMode
    public var claudeInteractiveApprovals: Bool
    /// What the client granted this chat for its plan (`pre-server mcp`), or nil without a plan.
    public var planSession: UUID?

    public init(provider: AgentProvider, executable: String, request: ChatTurnRequest, images: [Image] = [],
                skills: [AgentSkill] = [], codexSandbox: CodexSandboxMode = .workspaceWrite,
                claudeInteractiveApprovals: Bool = true, planSession: UUID? = nil) {
        self.provider = provider
        self.executable = executable
        history = Self.recent(request.history)
        message = request.message
        self.images = images
        help = request.help
        self.skills = skills.map(Skill.init)
        resumeSessionID = request.resumeSessionID
        model = request.model
        effort = request.effort
        self.codexSandbox = codexSandbox
        self.claudeInteractiveApprovals = claudeInteractiveApprovals
        self.planSession = planSession
    }

    /// The earlier messages a prompt can use (`AgentPromptBuilder`), without their attachments.
    private static func recent(_ history: [ChatMessage]) -> [ChatMessage] {
        history.filter { $0.role.isConversation }.suffix(20).map { message in
            ChatMessage(id: message.id, role: message.role, text: String(message.text.prefix(4000)), skills: message.skills)
        }
    }

    /// The turn as the host's adapters take it. `imagePaths` are the uploaded images' files there.
    public func request(imagePaths: [UUID: String], planServer: PlanMCPLaunch?) -> ChatTurnRequest {
        ChatTurnRequest(history: history, message: message.placingImages(at: imagePaths), help: help, permission: message.permission,
                        pinnedSkills: skills.map(\.agentSkill), resumeSessionID: resumeSessionID, model: model, effort: effort,
                        planServer: planServer)
    }
}

/// A skill a CLI has installed on a host, as that host lists it (`agentSkills`). Only its name goes
/// back with a turn; the CLI loads it with its own files.
public struct HostSkill: Codable, Equatable, Sendable {
    public var name: String
    public var description: String
    public var plugin: String?

    public init(_ skill: AgentSkill) {
        name = skill.name
        description = skill.description
        plugin = skill.plugin
    }

    /// Without a file: its path is on the host.
    public func agentSkill(for provider: ChatProvider) -> AgentSkill {
        AgentSkill(name: name, description: description, body: "", source: provider == .codex ? .codex : .claude,
                   provider: provider, plugin: plugin)
    }
}

/// What a client sends into a running host turn (`chatInput`).
public enum HostChatInput: Codable, Equatable, Sendable {
    /// Taken only while the same session and account wait for this approval.
    case approval(id: String, decision: AgentApprovalDecision, session: String?, account: AgentAccountBinding)
    case userInput(id: String, response: AgentUserInputResponse, session: String?, account: AgentAccountBinding)
    /// A message typed mid-reply. `staleAnswer` when the turn can't take it.
    case steer(ChatDraft, help: HelpPassage?, images: [HostChatTurn.Image])
}

extension ChatDraft {
    /// Image attachments point at their files on the host; one that wasn't sent is left out.
    public func placingImages(at paths: [UUID: String]) -> ChatDraft {
        ChatDraft(text: text, displayText: displayText, attachments: attachments.compactMap { attachment in
            guard attachment.kind == .image else { return attachment }
            guard let path = paths[attachment.id] else { return nil }
            var placed = attachment
            placed.path = path
            return placed
        }, permission: permission, skills: skills)
    }

    /// This message for a host whose folder matches `folder`: files inside it are named relative to
    /// it, and no other path of this device is sent. Relative paths are relative to `workspace`,
    /// which may be a folder inside it.
    public func forHost(folder: URL, workspace: URL, sentSkills: [String]? = nil) -> ChatDraft {
        let roots = [folder.standardizedFileURL.path, folder.resolvingSymlinksInPath().path].map { $0 + "/" }
        return ChatDraft(text: text, displayText: displayText, attachments: attachments.map { attachment in
            guard attachment.kind != .image, let written = attachment.path else { return attachment }
            let isAbsolute = written.hasPrefix("/") || written.hasPrefix("~")
            let path = isAbsolute ? written : workspace.resolvingSymlinksInPath().path + "/" + written
            var sent = attachment
            sent.path = roots.first(where: path.hasPrefix).map { String(path.dropFirst($0.count)) }
            return sent
        }, permission: permission, skills: sentSkills ?? skills)
    }
}

extension AgentEvent {
    /// Longest tool output or diff a host sends with one event.
    static let hostOutputLimit = 100_000

    /// This event as a host sends it: long tool output and diffs are cut.
    public var boundedForHost: AgentEvent {
        func cut(_ text: String?) -> String? {
            text.map { $0.utf8.count > Self.hostOutputLimit ? String($0.prefix(Self.hostOutputLimit)) + "\n… (truncated)" : $0 }
        }
        func bounded(_ tool: AgentToolActivity) -> AgentToolActivity {
            var tool = tool
            tool.output = cut(tool.output)
            return tool
        }
        return switch self {
        case .toolStarted(let tool): .toolStarted(bounded(tool))
        case .toolUpdated(let tool): .toolUpdated(bounded(tool))
        case .toolCompleted(let tool): .toolCompleted(bounded(tool))
        case .fileEdited(let edits):
            .fileEdited(edits.map { AgentFileEdit(path: $0.path, kind: $0.kind, diff: cut($0.diff)) })
        default: self
        }
    }
}
