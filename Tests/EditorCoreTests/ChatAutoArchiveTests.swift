import Foundation
import Testing
@testable import EditorCore
@testable import PreAgents

struct ChatAutoArchiveTests {
    @Test func eligibilitySkipsNonIdleOrProtectedChats() {
        var base = ChatSession(id: "chat:1", title: "Test", provider: .claude)
        base.run.hasCompletedTurn = true

        #expect(ChatAutoArchiveTracker.isEligible(
            session: base, isShown: false, isPinned: false,
            hasDraft: false, hasBackgroundTasks: false, hasRunningReview: false
        ))

        // Shown, pinned, draft, background work, running review
        #expect(!ChatAutoArchiveTracker.isEligible(
            session: base, isShown: true, isPinned: false,
            hasDraft: false, hasBackgroundTasks: false, hasRunningReview: false
        ))
        #expect(!ChatAutoArchiveTracker.isEligible(
            session: base, isShown: false, isPinned: true,
            hasDraft: false, hasBackgroundTasks: false, hasRunningReview: false
        ))
        #expect(!ChatAutoArchiveTracker.isEligible(
            session: base, isShown: false, isPinned: false,
            hasDraft: true, hasBackgroundTasks: false, hasRunningReview: false
        ))
        #expect(!ChatAutoArchiveTracker.isEligible(
            session: base, isShown: false, isPinned: false,
            hasDraft: false, hasBackgroundTasks: true, hasRunningReview: false
        ))
        #expect(!ChatAutoArchiveTracker.isEligible(
            session: base, isShown: false, isPinned: false,
            hasDraft: false, hasBackgroundTasks: false, hasRunningReview: true
        ))

        // Unread
        var unread = base
        unread.isUnread = true
        #expect(!ChatAutoArchiveTracker.isEligible(
            session: unread, isShown: false, isPinned: false,
            hasDraft: false, hasBackgroundTasks: false, hasRunningReview: false
        ))

        // Unreviewed edits
        var unreviewed = base
        unreviewed.run.hasUnreviewedEdits = true
        #expect(!ChatAutoArchiveTracker.isEligible(
            session: unreviewed, isShown: false, isPinned: false,
            hasDraft: false, hasBackgroundTasks: false, hasRunningReview: false
        ))

        // Failed / needs approval / running
        var failed = base
        failed.run.lastFailure = (.protocolError, "Boom")
        #expect(!ChatAutoArchiveTracker.isEligible(
            session: failed, isShown: false, isPinned: false,
            hasDraft: false, hasBackgroundTasks: false, hasRunningReview: false
        ))

        var running = base
        running.run.isRunning = true
        #expect(!ChatAutoArchiveTracker.isEligible(
            session: running, isShown: false, isPinned: false,
            hasDraft: false, hasBackgroundTasks: false, hasRunningReview: false
        ))

        // Queued follow-up or finished
        var queued = base
        queued.queue = [ChatDraft(text: "next", attachments: [])]
        #expect(!ChatAutoArchiveTracker.isEligible(
            session: queued, isShown: false, isPinned: false,
            hasDraft: false, hasBackgroundTasks: false, hasRunningReview: false
        ))

        var finished = base
        finished.finished = Date()
        #expect(!ChatAutoArchiveTracker.isEligible(
            session: finished, isShown: false, isPinned: false,
            hasDraft: false, hasBackgroundTasks: false, hasRunningReview: false
        ))
    }

    @Test func liveReconcileResetsOnReopenAndSchedulesEarliestDeadline() {
        var tracker = ChatAutoArchiveTracker()
        let t0 = Date(timeIntervalSince1970: 10_000)

        // Chat A minimized at t0
        let eval1 = tracker.reconcile(
            candidates: [
                .init(id: "chat:a", isEligible: true),
                .init(id: "chat:b", isEligible: false)
            ],
            timeout: 3600,
            now: t0
        )
        #expect(eval1.dueIDs.isEmpty)
        #expect(eval1.nextFireDate == t0.addingTimeInterval(3600))

        // At t0 + 30m, chat B is minimized; earliest deadline is still A at t0 + 60m
        let t30 = t0.addingTimeInterval(1800)
        let eval2 = tracker.reconcile(
            candidates: [
                .init(id: "chat:a", isEligible: true),
                .init(id: "chat:b", isEligible: true)
            ],
            timeout: 3600,
            now: t30
        )
        #expect(eval2.dueIDs.isEmpty)
        #expect(eval2.nextFireDate == t0.addingTimeInterval(3600))

        // At t0 + 40m, user reopens chat A -> A is cleared; next fire date becomes B at t0 + 90m
        let t40 = t0.addingTimeInterval(2400)
        let eval3 = tracker.reconcile(
            candidates: [
                .init(id: "chat:a", isEligible: false),
                .init(id: "chat:b", isEligible: true)
            ],
            timeout: 3600,
            now: t40
        )
        #expect(eval3.dueIDs.isEmpty)
        #expect(eval3.nextFireDate == t30.addingTimeInterval(3600))

        // At t0 + 90m, chat B is due
        let t90 = t30.addingTimeInterval(3600)
        let eval4 = tracker.reconcile(
            candidates: [
                .init(id: "chat:a", isEligible: false),
                .init(id: "chat:b", isEligible: true)
            ],
            timeout: 3600,
            now: t90
        )
        #expect(eval4.dueIDs == ["chat:b"])
        #expect(eval4.nextFireDate == nil)
    }

    @Test func offStillTracksMinimizeTimeAndFreshTrackerStartsAtNow() {
        var tracker = ChatAutoArchiveTracker()
        let t0 = Date(timeIntervalSince1970: 50_000)

        // Fresh tracker on relaunch starts the delay from now, never archiving immediately
        let initial = tracker.reconcile(
            candidates: [.init(id: "chat:restored", isEligible: true)],
            timeout: 3600,
            now: t0
        )
        #expect(initial.dueIDs.isEmpty)
        #expect(initial.nextFireDate == t0.addingTimeInterval(3600))

        // Tracking while Off preserves minimize timestamp when later enabled
        var offTracker = ChatAutoArchiveTracker()
        let whileOff = offTracker.reconcile(
            candidates: [.init(id: "chat:c", isEligible: true)],
            timeout: nil,
            now: t0
        )
        #expect(whileOff.dueIDs.isEmpty)
        #expect(whileOff.nextFireDate == nil)

        let enabledLater = offTracker.reconcile(
            candidates: [.init(id: "chat:c", isEligible: true)],
            timeout: 3600,
            now: t0.addingTimeInterval(3700)
        )
        #expect(enabledLater.dueIDs == ["chat:c"])
    }
}
