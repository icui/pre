import Foundation

/// Chats saved under the main folder's `.pre/chats/`, one JSON file per chat, so active and
/// past chats survive a relaunch (PLAN step 17), with their run reviews (step 20e). Run state isn't saved: a reply that was still
/// streaming comes back stopped, with a notice saying so.
public enum ChatArchive {
    public static let folderName = "chats"
    static let version = 6

    public static func folder(main: URL) -> URL {
        PreFolder.url(main: main).appending(path: folderName, directoryHint: .isDirectory)
    }

    /// `chat:12` → `.pre/chats/12.json`. Nil for an id that isn't a numbered chat.
    public static func url(main: URL, id: SmartEntry.ID) -> URL? {
        number(of: id).map { folder(main: main).appending(path: "\($0).json", directoryHint: .notDirectory) }
    }

    static func number(of id: SmartEntry.ID) -> Int? {
        guard id.hasPrefix(ChatSessions.idPrefix) else { return nil }
        return Int(id.dropFirst(ChatSessions.idPrefix.count))
    }

    /// What one file holds.
    struct Stored: Codable {
        var version: Int
        var id: String
        var title: String
        var provider: ChatProvider
        var permission: AgentPermissionLevel
        var pinnedSkills: [String]
        var stepID: String?
        var pinnedContext: [PinnedChatContext]
        var messages: [ChatMessage]
        /// Run reviews, with reverted paths and the last verification.
        var reviews: [RunReview]
        var finished: Date?
        /// The CLI session to resume.
        var codexSandbox: CodexSandboxMode?
        var agentSessionID: String?
        /// The chat's model and effort choice.
        var model: String?
        var effort: String?
        var lastUsedAt: TimeInterval?
        /// A reply was streaming when this was written.
        var interrupted: Bool
    }

    public static let interruptedNotice = "Stopped when Pre quit."

    public static func encode(_ session: ChatSession) throws -> Data {
        let stored = Stored(version: version, id: session.id, title: session.title, provider: session.provider,
                            permission: session.permission, pinnedSkills: session.pinnedSkills, stepID: session.stepID,
                            pinnedContext: session.pinnedContext, messages: session.messages, reviews: session.reviews, finished: session.finished,
                            codexSandbox: session.codexSandbox, agentSessionID: session.agentSessionID,
                            model: session.model, effort: session.effort, lastUsedAt: session.lastUsedAt, interrupted: session.isRunning)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(stored)
    }

    /// A saved chat, idle. Nil for a file that isn't a chat this version can read.
    public static func decode(_ data: Data) -> ChatSession? {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let stored = try? decoder.decode(Stored.self, from: data), stored.version == version,
              number(of: stored.id) != nil else { return nil }
        var session = ChatSession(id: stored.id, title: stored.title, provider: stored.provider,
                                  permission: stored.permission, pinnedSkills: stored.pinnedSkills,
                                  stepID: stored.stepID)
        session.pinnedContext = stored.pinnedContext
        session.messages = stored.messages
        session.reviews = stored.reviews
        session.run.hasUnreviewedEdits = stored.reviews.contains { !$0.isReviewed }
        session.finished = stored.finished
        session.agentSessionID = stored.agentSessionID
        session.codexSandbox = stored.codexSandbox
        session.model = stored.model
        session.effort = stored.effort
        session.lastUsedAt = stored.lastUsedAt
        if stored.interrupted, session.messages.last?.text != interruptedNotice {
            session.messages.append(ChatMessage(role: .notice, text: interruptedNotice))
        }
        if session.messages.contains(where: { $0.role == .assistant }) { session.run.hasCompletedTurn = true }
        return session
    }

    /// Every readable chat in `.pre/chats/`, in the order they were started.
    public static func load(main: URL, fileManager: FileManager = .default) -> [ChatSession] {
        let files = (try? fileManager.contentsOfDirectory(at: folder(main: main), includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "json" }
            .compactMap { (try? Data(contentsOf: $0)).flatMap(decode) }
            .sorted { (number(of: $0.id) ?? 0) < (number(of: $1.id) ?? 0) }
    }

    public static func save(_ session: ChatSession, main: URL, keepOutOfGit: Bool = true,
                            fileManager: FileManager = .default) throws {
        guard let url = url(main: main, id: session.id) else { return }
        _ = try PreFolder.prepare(main: main, keepOutOfGit: keepOutOfGit, fileManager: fileManager)
        try fileManager.createDirectory(at: folder(main: main), withIntermediateDirectories: true)
        try encode(session).write(to: url, options: .atomic)
    }

    public static func delete(_ id: SmartEntry.ID, main: URL, fileManager: FileManager = .default) {
        guard let url = url(main: main, id: id) else { return }
        if let session = (try? Data(contentsOf: url)).flatMap(decode) {
            ChatImages.delete(session.messages.flatMap(\.attachments) + session.pinnedContext.map(\.attachment),
                              main: main, fileManager: fileManager)
        }
        try? fileManager.removeItem(at: url)
    }

    /// Writes chats that changed since `saved` and deletes ones that are gone. Returns what is now on disk.
    public static func sync(_ chats: ChatSessions, saved: [SmartEntry.ID: ChatSession], main: URL,
                            keepOutOfGit: Bool = true) -> [SmartEntry.ID: ChatSession] {
        var now = saved
        for session in chats.sessions where saved[session.id].map({ !sameStoredContent($0, session) }) ?? true {
            guard !session.messages.isEmpty || !session.pinnedContext.isEmpty || !session.pinnedSkills.isEmpty
                    || session.stepID != nil || saved[session.id] != nil else { continue }
            if (try? save(session, main: main, keepOutOfGit: keepOutOfGit)) != nil { now[session.id] = session }
        }
        for id in saved.keys where chats.session(id) == nil {
            delete(id, main: main)
            now[id] = nil
        }
        return now
    }

    static func sameStoredContent(_ a: ChatSession, _ b: ChatSession) -> Bool {
        a.title == b.title && a.provider == b.provider && a.permission == b.permission && a.pinnedSkills == b.pinnedSkills
            && a.stepID == b.stepID && a.lastUsedAt == b.lastUsedAt
            && a.messages == b.messages && a.reviews == b.reviews && a.pinnedContext == b.pinnedContext && a.finished == b.finished && a.isRunning == b.isRunning
            && a.codexSandbox == b.codexSandbox && a.agentSessionID == b.agentSessionID && a.model == b.model && a.effort == b.effort
    }
}
