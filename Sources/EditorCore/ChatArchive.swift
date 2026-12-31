import Foundation
import PreHostClient

/// Chats saved under the main folder's `.pre/chats/`, one JSON file per chat, so active and
/// past chats survive a relaunch (PLAN step 17), with their run reviews (step 20e). Run state isn't saved: a reply that was still
/// streaming comes back stopped, with a notice saying so, unless it runs on a host.
public enum ChatArchive {
    public static let folderName = "chats"
    static let version = 9

    public static func folder(main: URL) -> URL {
        PreFolder.url(main: main).appending(path: folderName, directoryHint: .isDirectory)
    }

    /// `chat:<key>` → `.pre/chats/<key>.json`. Nil for an id that isn't a valid chat id.
    public static func url(main: URL, id: SmartEntry.ID) -> URL? {
        fileKey(of: id).map { folder(main: main).appending(path: "\($0).json", directoryHint: .notDirectory) }
    }

    static func fileKey(of id: SmartEntry.ID) -> String? {
        guard id.hasPrefix(ChatSessions.idPrefix) else { return nil }
        let key = String(id.dropFirst(ChatSessions.idPrefix.count))
        guard !key.isEmpty, key.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }) else { return nil }
        return key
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
        /// The CLI session to resume and the execution account it belongs to.
        var codexSandbox: CodexSandboxMode?
        var agentSessionID: String?
        var accountBinding: AgentAccountBinding?
        var place: ChatPlace?
        /// A reply that goes on running on a host, with what it waited for.
        var hostRun: HostChatRun?
        var pendingSteer: ChatDraft?
        var hostApprovals: [AgentApprovalRequest]?
        var hostQuestions: [AgentUserInputRequest]?
        /// Exact times: they're compared with the last sync's.
        var hostEdits: [String: TimeInterval]?
        /// The chat's model and effort choice.
        var model: String?
        var effort: String?
        var createdAt: TimeInterval
        var lastUsedAt: TimeInterval?
        /// A reply was streaming when this was written.
        var interrupted: Bool
        /// Set when a reply finished or failed while the chat wasn't shown.
        var isUnread: Bool?
        /// Set when the last turn failed so the warning badge and auto-archive protection survive relaunch.
        var lastFailure: StoredFailure?
    }

    struct StoredFailure: Codable, Equatable {
        var kind: AgentFailureKind
        var message: String
    }

    public static let interruptedNotice = "Stopped when Pre quit."

    public static func encode(_ session: ChatSession) throws -> Data {
        let stored = Stored(version: version, id: session.id, title: session.title, provider: session.provider,
                            permission: session.permission, pinnedSkills: session.pinnedSkills, stepID: session.stepID,
                            pinnedContext: session.pinnedContext, messages: session.messages, reviews: session.reviews, finished: session.finished,
                            codexSandbox: session.codexSandbox, agentSessionID: session.agentSessionID,
                            accountBinding: session.accountBinding, place: session.place, hostRun: session.hostRun, pendingSteer: session.pendingSteer,
                            hostApprovals: session.hostRun == nil ? nil : session.run.pendingApprovals,
                            hostQuestions: session.hostRun == nil ? nil : session.run.pendingUserInputs,
                            hostEdits: session.hostEdits.isEmpty ? nil : session.hostEdits.mapValues(\.timeIntervalSince1970),
                            model: session.model, effort: session.effort, createdAt: session.createdAt.timeIntervalSince1970,
                            lastUsedAt: session.lastUsedAt, interrupted: session.isRunning && session.hostRun == nil,
                            isUnread: session.isUnread ? true : nil,
                            lastFailure: session.run.lastFailure.map { StoredFailure(kind: $0.kind, message: $0.message) })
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
              fileKey(of: stored.id) != nil else { return nil }
        var session = ChatSession(id: stored.id, title: stored.title, provider: stored.provider,
                                  permission: stored.permission, pinnedSkills: stored.pinnedSkills,
                                  stepID: stored.stepID, createdAt: Date(timeIntervalSince1970: stored.createdAt))
        session.pinnedContext = stored.pinnedContext
        session.messages = stored.messages
        session.reviews = stored.reviews.map { review in
            var review = review
            if review.agentReview?.status == .running, review.agentReview?.hostRecord == nil {
                review.agentReview?.status = .stopped
                review.agentReview?.activity = nil
            }
            return review
        }
        session.run.hasUnreviewedEdits = stored.reviews.contains { !$0.isReviewed }
        session.pendingSteer = stored.pendingSteer
        session.finished = stored.finished
        session.agentSessionID = stored.agentSessionID
        session.accountBinding = stored.accountBinding
        session.codexSandbox = stored.codexSandbox
        session.place = stored.place
        session.hostEdits = (stored.hostEdits ?? [:]).mapValues { Date(timeIntervalSince1970: $0) }
        if let hostRun = stored.hostRun {
            session.hostRun = hostRun
            session.run.isRunning = true
            session.run.pendingApprovals = stored.hostApprovals ?? []
            session.run.pendingUserInputs = stored.hostQuestions ?? []
            // The rest of the reply continues its last message.
            if let last = session.messages.last, last.role == .assistant { session.streamingMessageID = last.id }
        }
        session.model = stored.model
        session.effort = stored.effort
        session.lastUsedAt = stored.lastUsedAt
        session.isUnread = stored.isUnread == true
        session.run.lastFailure = stored.lastFailure.map { ($0.kind, $0.message) }
        if session.messages.contains(where: { $0.role == .user }) { session.turnCount = 1 }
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
            .compactMap { file in
                guard var session = (try? Data(contentsOf: file)).flatMap(decode) else { return nil }
                ChatImages.relocate(&session, main: main, fileManager: fileManager)
                return session
            }
            .sorted { ($0.createdAt, $0.id) < ($1.createdAt, $1.id) }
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
        if var session = (try? Data(contentsOf: url)).flatMap(decode) {
            ChatImages.relocate(&session, main: main, fileManager: fileManager)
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
            && a.codexSandbox == b.codexSandbox && a.agentSessionID == b.agentSessionID && a.accountBinding == b.accountBinding && a.model == b.model && a.effort == b.effort
            && a.isUnread == b.isUnread && a.place == b.place && a.pendingSteer == b.pendingSteer && a.hostRun == b.hostRun && a.hostEdits == b.hostEdits
            && (a.hostRun == nil || (a.run.pendingApprovals == b.run.pendingApprovals && a.run.pendingUserInputs == b.run.pendingUserInputs))
            && a.run.lastFailure?.kind == b.run.lastFailure?.kind
            && a.run.lastFailure?.message == b.run.lastFailure?.message
    }
}
