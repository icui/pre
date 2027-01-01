import EditorCore
import Foundation
import PreCore

/// What a commit box for a host's files drafts a message with: the on-device model, and the chats
/// kept on this device, so an ordinary draft asks the host for nothing.
public struct HostCommitDrafting: Sendable {
    /// What a draft was written from.
    struct Key: Equatable, Sendable {
        let baseline: String
        let revision: CommitID
        let leftOut: Set<String>
        let reviews: [UUID]
    }

    let provider: any InterfaceIntelligenceProvider
    /// Draft without being asked, and show the result as the placeholder.
    let isAutomatic: Bool
    let sessions: [ChatSession]

    public init(provider: any InterfaceIntelligenceProvider, isAutomatic: Bool, sessions: [ChatSession]) {
        self.provider = provider
        self.isAutomatic = isAutomatic
        self.sessions = sessions
    }

    var isAvailable: Bool { provider.availability().isAvailable }
    var reviews: [UUID] { sessions.flatMap { $0.reviews.map(\.id) } }

    /// A chat is still editing these files.
    func isWorking(in place: HostBranchPlace) -> Bool {
        sessions.contains { $0.isRunning && $0.place?.host.hostID == place.host && $0.place?.branch == place.branch }
    }

    func notes(for entries: [HostChangeList.Entry]) async -> [CommitMessageNote] {
        let sessions = sessions
        return await Task.detached(priority: .utility) {
            CommitChatNotes.notes(for: entries.map { CommitFileVersions($0) }, in: sessions)
        }.value
    }
}
