import EditorCore
import Foundation
import PreCore
import PreHostClient

/// One project's files on a host. Each request opens its own connection and closes it.
@MainActor
public final class HostWorktreeSource {
    private let host: ExecutionHostProfile
    private let backend: any HostBackend
    private let project: () throws -> Identity<Workspace>

    public init(host: ExecutionHostProfile, backend: any HostBackend, project: @escaping () throws -> Identity<Workspace>) {
        self.host = host
        self.backend = backend
        self.project = project
    }

    func connected<T>(_ body: (HostConnection) async throws -> T) async throws -> T {
        let connection = try await backend.open(host, workspace: project()) { _ in }
        defer { connection.close() }
        return try await body(connection)
    }

    /// What one finished chat turn changed.
    public func chatChanges(_ run: ExecutionRun) async throws -> WorktreeChanges {
        try await connected { connection in
            let all = try await WorktreeChanges.collect {
                guard case .worktreeChanges(let result) = try await connection.call(.chatChanges(worktree: run.worktree.id.value.uuidString.lowercased(), run: run.id, after: $0)) else {
                    throw HostConnectionError.unexpected("worktreeChanges")
                }
                return result
            }
            guard let all else { throw GitSnapshot.Failure.refused("The files changed while they were read.") }
            return all
        }
    }

    /// The Changed files card for `session`'s turn `record`. `sessions` are the project's chats: a file only
    /// another one's agent reported editing stays off the card.
    public func review(of record: HostTaskRecord, in session: ChatSession, among sessions: [ChatSession]) async -> RunReview {
        let messageID = session.messages.last?.id
        // Agents report edits while they run, so one since this turn began is this turn's.
        let reported = Set(session.hostEdits.filter { $0.value >= record.startedAt }.keys)
        let elsewhere = Set(sessions.filter { other in other.id != session.id && session.place.map { other.place?.sharesFiles(with: $0) == true } == true }
            .flatMap { $0.hostEdits.filter { $0.value >= record.startedAt }.keys })
        let changes = try? await chatChanges(record.run)
        let review = await Task.detached(priority: .userInitiated) {
            changes.map { RunReview(host: $0, afterMessageID: messageID, reported: reported, elsewhere: elsewhere) }
        }.value
        return review ?? RunReview(afterMessageID: messageID, changes: [], changesUnavailable: true)
    }
}
