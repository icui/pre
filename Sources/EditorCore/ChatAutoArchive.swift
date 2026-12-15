import Foundation

/// How long an idle minimized chat waits before Pre moves it to past chats.
public enum ChatAutoArchiveDelay: String, CaseIterable, Sendable {
    case off
    case fifteenMinutes = "15m"
    case thirtyMinutes = "30m"
    case oneHour = "1h"
    case fourHours = "4h"
    case oneDay = "24h"

    public var displayName: String {
        switch self {
        case .off: "Off"
        case .fifteenMinutes: "After 15 Minutes"
        case .thirtyMinutes: "After 30 Minutes"
        case .oneHour: "After 1 Hour"
        case .fourHours: "After 4 Hours"
        case .oneDay: "After 24 Hours"
        }
    }

    public var timeInterval: TimeInterval? {
        switch self {
        case .off: nil
        case .fifteenMinutes: 15 * 60
        case .thirtyMinutes: 30 * 60
        case .oneHour: 3600
        case .fourHours: 4 * 3600
        case .oneDay: 24 * 3600
        }
    }
}

/// Tracks when each idle minimized chat became eligible for auto-archiving and determines
/// which chats are due to move to past chats and when the next timer should fire.
public struct ChatAutoArchiveTracker: Equatable, Sendable {
    public struct Candidate: Equatable, Sendable {
        public var id: SmartEntry.ID
        public var isEligible: Bool

        public init(id: SmartEntry.ID, isEligible: Bool) {
            self.id = id
            self.isEligible = isEligible
        }
    }

    public struct Evaluation: Equatable, Sendable {
        public var dueIDs: [SmartEntry.ID]
        public var nextFireDate: Date?

        public init(dueIDs: [SmartEntry.ID] = [], nextFireDate: Date? = nil) {
            self.dueIDs = dueIDs
            self.nextFireDate = nextFireDate
        }
    }

    public private(set) var eligibleSince: [SmartEntry.ID: Date] = [:]

    public init() {}

    /// Only truly idle, hidden, unpinned chats with no pending work, unread replies,
    /// unreviewed edits, errors, or unsent drafts are eligible for auto-archiving.
    public static func isEligible(
        session: ChatSession,
        isShown: Bool,
        isPinned: Bool,
        hasDraft: Bool,
        hasBackgroundTasks: Bool,
        hasRunningReview: Bool
    ) -> Bool {
        guard !session.isFinished,
              !isShown,
              !isPinned,
              !session.isRunning,
              !hasBackgroundTasks,
              !hasRunningReview,
              session.queue.isEmpty,
              session.writeWait == nil,
              !session.isUnread,
              !session.run.hasUnreviewedEdits,
              session.run.badge == .idle || session.run.badge == .done,
              !hasDraft
        else { return false }
        return true
    }

    /// Updates tracked timestamps for eligible chats and returns any chats due now plus the
    /// earliest upcoming fire date.
    ///
    /// Keeps `eligibleSince` current even when `timeout` is `nil` (`Off`) so turning the
    /// setting on later uses the actual time each chat was minimized.
    public mutating func reconcile(
        candidates: [Candidate],
        timeout: TimeInterval?,
        now: Date = Date()
    ) -> Evaluation {
        var activeEligibleIDs: Set<SmartEntry.ID> = []
        for candidate in candidates where candidate.isEligible {
            activeEligibleIDs.insert(candidate.id)
            if eligibleSince[candidate.id] == nil {
                eligibleSince[candidate.id] = now
            }
        }
        for id in Array(eligibleSince.keys) where !activeEligibleIDs.contains(id) {
            eligibleSince.removeValue(forKey: id)
        }

        guard let timeout, timeout > 0 else {
            return Evaluation()
        }

        var due: [SmartEntry.ID] = []
        var earliestNext: Date?
        for candidate in candidates where candidate.isEligible {
            guard let since = eligibleSince[candidate.id] else { continue }
            let fireDate = since.addingTimeInterval(timeout)
            if fireDate <= now {
                due.append(candidate.id)
                eligibleSince.removeValue(forKey: candidate.id)
            } else if earliestNext == nil || fireDate < earliestNext! {
                earliestNext = fireDate
            }
        }
        return Evaluation(dueIDs: due, nextFireDate: earliestNext)
    }

    public mutating func reset() {
        eligibleSince.removeAll()
    }
}
