import EditorCore
import Foundation
import PreHostClient

/// Where a chat's agent runs when that's a host: the account and command its next message uses.
public struct HostChatTarget {
    public let host: ExecutionHostProfile
    public let profile: String?
    public let executable: String?
    /// The worktree it runs in, or nil for the synced copy.
    public let worktree: ChosenWorktree?

    public init(host: ExecutionHostProfile, profile: String?, executable: String?, worktree: ChosenWorktree?) {
        self.host = host
        self.profile = profile
        self.executable = executable
        self.worktree = worktree
    }
}

/// The skills each host's CLIs have installed, kept while Pre runs. Pre's own skills come from this
/// device and work on every host; a CLI's own ones only work where that CLI has them.
@MainActor
public final class HostSkillStore: ObservableObject {
    public static let shared = HostSkillStore()

    struct Key: Hashable {
        let folder: URL
        let hostID: UUID
        let profile: String?
        let provider: ChatProvider
        /// A branch may have skills of its own.
        let worktree: String?
    }

    struct Listed {
        let skills: [AgentSkill]
        let loaded: Date
        /// The project had a synced folder, so its own skills are included.
        let hasProject: Bool
    }

    @Published private(set) var lists: [Key: Listed] = [:]
    private var loading: Set<Key> = []

    /// `catalog` with the CLI skills of the host in place of this device's.
    func catalog(_ catalog: SkillCatalog, folder: URL, target: HostChatTarget) -> SkillCatalog {
        var catalog = catalog
        for provider in [ChatProvider.claude, .codex] {
            let key = Key(folder: folder, hostID: target.host.id, profile: target.profile, provider: provider, worktree: target.worktree?.id)
            catalog.setNativeSkills(lists[key]?.skills ?? [], for: provider)
        }
        return catalog
    }

    func isStale(_ key: Key, maxAge: TimeInterval, needsProject: Bool) -> Bool {
        guard !loading.contains(key) else { return false }
        guard let listed = lists[key] else { return true }
        return (needsProject && !listed.hasProject) || Date().timeIntervalSince(listed.loaded) > maxAge
    }

    /// Keeps the earlier list when the host can't say.
    @discardableResult
    func load(_ key: Key, executable: String?, hasProject: Bool, open: () async throws -> HostConnection) async -> [AgentSkill]? {
        guard let provider = key.provider.agentProvider else { return nil }
        loading.insert(key)
        defer { loading.remove(key) }
        guard let connection = try? await open(),
              let found = try? await connection.agentSkills(for: provider, executable: executable, profile: key.profile, in: key.worktree) else { return nil }
        let skills = found.map { $0.agentSkill(for: key.provider) }
        lists[key] = Listed(skills: skills, loaded: Date(), hasProject: hasProject)
        return skills
    }

    /// The picker may predate the sync. Only this lookup can confirm a CLI skill for the turn.
    func resolve(_ names: [String], in catalog: SkillCatalog, key: Key, executable: String?,
                 over connection: HostConnection) async -> [AgentSkill] {
        var current = SkillCatalog(skills: catalog.skills.filter { $0.provider == nil })
        if key.provider != .antigravity, names.contains(where: { current.skill(named: $0) == nil }) {
            let native = await load(key, executable: executable, hasProject: true) { connection }
            current.setNativeSkills(native ?? [], for: key.provider)
        }
        return current.pinned(named: names, for: key.provider)
    }
}

extension ChatSession {
    /// Resumed prompts compare against what actually went out. Keep the chat's pins for next time.
    mutating func recordHostSkills(_ skills: [AgentSkill], on host: String) {
        guard let index = messages.lastIndex(where: { $0.role == .user }) else { return }
        let sent = Set(skills.map(\.key))
        let missing = messages[index].skills.filter { !sent.contains($0.lowercased()) }
        guard !missing.isEmpty else { return }
        messages[index].skills.removeAll { !sent.contains($0.lowercased()) }
        let list = missing.map { "“\($0)”" }.joined(separator: ", ")
        messages.append(ChatMessage(role: .notice, text: "Pre couldn’t find \(list) on \(host), so this message goes without \(missing.count == 1 ? "that skill" : "those skills")."))
    }
}

public extension RemoteChatCoordinator {
    /// The skills `session` can use where it runs.
    func chatSkills(_ session: ChatSession) -> SkillCatalog {
        guard let target = hostChatTarget(session), let folder = chatWorkspace else { return skillCatalog }
        return HostSkillStore.shared.catalog(skillCatalog, folder: folder, target: target)
    }

    /// The chat's pinned skill names its provider can use; skills only another CLI loads stay
    /// pinned (shown dimmed) but aren't sent.
    func sendableSkills(_ session: ChatSession) -> [String] {
        let catalog = chatSkills(session)
        return session.pinnedSkills.filter { catalog.skill(named: $0, for: session.provider)?.isAvailable(for: session.provider) ?? true }
    }

    /// Changes when the skills on offer may be others: another host, account or agent, the project's
    /// first sync, or a skill being looked up.
    func hostSkillsKey(_ session: ChatSession, isChoosing: Bool) -> String {
        guard let target = hostChatTarget(session) else { return "" }
        return [target.host.id.uuidString, target.worktree?.id ?? "", target.profile ?? "", session.provider.rawValue, session.place?.folder ?? "", "\(isChoosing)"]
            .joined(separator: "|")
    }

    /// Asks the chat's host for its CLI's skills, unless it said recently.
    func refreshHostSkills(for session: ChatSession, isChoosing: Bool) {
        guard let (key, target) = hostSkills(session), let hosts = chatHosts else { return }
        let store = HostSkillStore.shared, hasProject = session.place?.folder != nil || target.worktree != nil
        guard store.isStale(key, maxAge: isChoosing ? 30 : 300, needsProject: hasProject) else { return }
        let project = chatRoot.flatMap { try? HostProjectIDs.identity(for: $0) } ?? hosts.list.device
        // Not tied to the view that asked: closing it shouldn't drop the answer.
        Task {
            var opened: HostConnection?
            await store.load(key, executable: target.executable, hasProject: hasProject) {
                let connection = try await hosts.backend.open(target.host, workspace: project, progress: { _ in })
                opened = connection
                return connection
            }
            opened?.close()
        }
    }

    func skillsToSend(_ names: [String], in id: String, over connection: HostConnection) async -> [AgentSkill] {
        guard !names.isEmpty, let session = chats.session(id), let (key, target) = hostSkills(session, anyProvider: true) else { return [] }
        return await HostSkillStore.shared.resolve(names, in: skillCatalog, key: key, executable: target.executable, over: connection)
    }

    private func hostSkills(_ session: ChatSession, anyProvider: Bool = false) -> (HostSkillStore.Key, HostChatTarget)? {
        // Antigravity can't list its own, so its chats offer only Pre's skills.
        guard anyProvider || [.claude, .codex].contains(session.provider),
              let target = hostChatTarget(session), let folder = chatWorkspace else { return nil }
        return (HostSkillStore.Key(folder: folder, hostID: target.host.id, profile: target.profile, provider: session.provider, worktree: target.worktree?.id), target)
    }
}
