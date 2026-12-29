import Foundation
import Testing
@testable import EditorCore
@testable import PreAgents
@testable import PreCore

@Suite struct RunSnapshotTests {
    private func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "run-snapshot-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func write(_ text: String, _ path: String, in root: URL) throws {
        let url = root.appending(path: path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    @Test func captureKeepsTextAndSkipsPreGitIgnoredAndBinary() throws {
        let root = try folder()
        try write("one\n", "a.txt", in: root)
        try write("nested\n", "src/b.swift", in: root)
        try write("chat\n", ".pre/chats/1.json", in: root)
        try write("build/\n", ".gitignore", in: root)
        try write("out\n", "build/out.o", in: root)
        try Data([0x00, 0x01]).write(to: root.appending(path: "image.bin"))
        let snapshot = RunSnapshot.capture(root: root)
        #expect(Set(snapshot.files.keys) == [".gitignore", "a.txt", "src/b.swift", "image.bin"])
        #expect(snapshot.files["a.txt"]?.text == "one\n")
        #expect(snapshot.files["image.bin"]?.text == nil)
        #expect(snapshot.files["image.bin"]?.size == 2)
    }

    @Test func limitsKeepTheFileListedWithoutText() throws {
        let root = try folder()
        try write("12345678", "big.txt", in: root)
        try write("1234", "small.txt", in: root)
        let snapshot = RunSnapshot.capture(root: root, limits: RunSnapshotLimits(maxFiles: 10, maxFileBytes: 5))
        #expect(snapshot.files["big.txt"]?.text == nil)
        #expect(snapshot.files["small.txt"]?.text == "1234")
        let few = RunSnapshot.capture(root: root, limits: RunSnapshotLimits(maxFiles: 1))
        #expect(few.files.count == 1)
        #expect(few.isTruncated)
    }

    /// A non-repo folder: created, modified and deleted files, diffed against the pre-run text.
    @Test func changesAgainstThePreRunVersionInAFolderWithoutGit() throws {
        let root = try folder()
        #expect(!FileManager.default.fileExists(atPath: root.appending(path: ".git").path))
        try write("one\ntwo\nthree\n", "edit.txt", in: root)
        try write("bye\n", "gone.txt", in: root)
        try write("same\n", "same.txt", in: root)
        let before = RunSnapshot.capture(root: root)
        try write("one\nTWO\nthree\n", "edit.txt", in: root)
        try FileManager.default.removeItem(at: root.appending(path: "gone.txt"))
        try write("new\n", "sub/new.txt", in: root)
        try write("same\n", "same.txt", in: root) // rewritten unchanged
        let after = RunSnapshot.capture(root: root, reusing: before)
        let changes = before.changes(to: after, reported: ["edit.txt"])
        #expect(changes.map(\.path) == ["edit.txt", "gone.txt", "sub/new.txt"])
        #expect(changes.map(\.kind) == [.modified, .deleted, .created])
        #expect(changes.map(\.isReported) == [true, false, false])
        let edit = changes[0]
        #expect(edit.before == .text("one\ntwo\nthree\n"))
        #expect(edit.hunks.count == 1)
        #expect(edit.hunks[0].text == "@@ -1,3 +1,3 @@\n one\n-two\n+TWO\n three")
        #expect(edit.hunks[0].focusLine == 2)
        #expect((edit.added, edit.removed) == (1, 1))
        #expect(changes[1].hunks[0].text == "@@ -1,1 +0,0 @@\n-bye")
        #expect(changes[2].hunks[0].text == "@@ -0,0 +1,1 @@\n+new")
    }

    /// Uncommitted edits made before the prompt are part of the pre-run snapshot, so only the
    /// run's own change is shown, unlike a diff against Git.
    @Test func fileEditedBeforeThePromptShowsOnlyTheRunsChange() throws {
        let root = try folder()
        try write("a\nb\nc\nd\ne\nf\ng\nh\ni\nj\n", "notes.txt", in: root)
        // The person edits line 1 before sending.
        try write("A (mine)\nb\nc\nd\ne\nf\ng\nh\ni\nj\n", "notes.txt", in: root)
        try write("untouched by the run\n", "other.txt", in: root)
        let before = RunSnapshot.capture(root: root)
        // The run edits line 10 only.
        try write("A (mine)\nb\nc\nd\ne\nf\ng\nh\ni\nJ (agent)\n", "notes.txt", in: root)
        let changes = before.changes(to: RunSnapshot.capture(root: root, reusing: before))
        #expect(changes.map(\.path) == ["notes.txt"])
        #expect(changes[0].hunks.map(\.text) == ["@@ -7,4 +7,4 @@\n g\n h\n i\n-j\n+J (agent)"])
        #expect(!changes[0].hunks[0].text.contains("mine"))
        #expect(changes[0].isReported == false)
    }

    @Test func binaryChangeIsListedWithoutADiff() throws {
        let root = try folder()
        try Data([0x00, 0x01]).write(to: root.appending(path: "image.bin"))
        let before = RunSnapshot.capture(root: root)
        try Data([0x00, 0x01, 0x02]).write(to: root.appending(path: "image.bin"))
        let changes = before.changes(to: RunSnapshot.capture(root: root))
        #expect(changes.map(\.kind) == [.modified])
        #expect(!changes[0].hasDiff)
        #expect(changes[0].hunks.isEmpty)
    }

    @Test func hunksSplitFarApartChanges() {
        let old = (1...20).map { "\($0)" }.joined(separator: "\n") + "\n"
        let new = old.replacingOccurrences(of: "\n2\n", with: "\ntwo\n").replacingOccurrences(of: "\n18\n", with: "\n")
        let hunks = LineDiff.hunks(old: old, new: new)
        #expect(hunks.count == 2)
        #expect(hunks[0].header == "@@ -1,5 +1,5 @@")
        #expect(hunks[1].header == "@@ -15,6 +15,5 @@")
        // A pure removal opens at the line now in its place.
        #expect(hunks[1].focusLine == 18)
        #expect(LineDiff.hunks(old: "x\n", new: "x\n").isEmpty)
    }

    @Test func finalNewlineChangeShowsInTheDiff() {
        let added = LineDiff.hunks(old: "a\nb", new: "a\nb\n")
        #expect(added.map(\.text) == ["@@ -1,2 +1,2 @@\n a\n-b\n\\ No newline at end of file\n+b"])
        let change = RunFileChange(path: "f", kind: .modified, before: .text("x"), after: .text("x\n"), isReported: true)
        #expect((change.added, change.removed) == (1, 1))
    }

    /// Over the file cap, a new file sorting first mustn't push a watched file out of the
    /// second snapshot, where it would look deleted.
    @Test func cutoffKeepsWatchedFiles() throws {
        let root = try folder()
        try write("b\n", "b.txt", in: root)
        try write("c\n", "c.txt", in: root)
        let limits = RunSnapshotLimits(maxFiles: 2)
        let before = RunSnapshot.capture(root: root, limits: limits)
        try write("a\n", "a.txt", in: root)
        try FileManager.default.removeItem(at: root.appending(path: "b.txt"))
        let after = RunSnapshot.capture(root: root, reusing: before, limits: limits)
        #expect(after.isTruncated == false)
        try write("b\n", "b.txt", in: root)
        try write("0\n", "0.txt", in: root)
        let full = RunSnapshot.capture(root: root, reusing: after, limits: limits)
        #expect(full.isTruncated)
        #expect(Set(full.files.keys) == ["a.txt", "c.txt"])
        #expect(before.changes(to: after).map { "\($0.kind) \($0.path)" } == ["created a.txt", "deleted b.txt"])
        #expect(after.changes(to: full).isEmpty)
    }

    @Test func reviewsMarkTheChatAndClearOnceAllAreReviewed() throws {
        var chat = ChatSession(id: "chat:1", title: "t", provider: .claude)
        chat.send(ChatDraft(text: "edit"))
        chat.apply(.turnCompleted(summary: nil, usage: nil))
        chat.addReview(changes: [])
        #expect(chat.reviews.isEmpty)
        #expect(chat.run.badge == .done)
        let change = RunFileChange(path: "a", kind: .created, before: nil, after: .text("x\n"), isReported: false)
        chat.addReview(changes: [change])
        chat.addReview(changes: [change])
        #expect(chat.reviews.first?.afterMessageID == chat.messages.last?.id)
        #expect(chat.run.badge == .review)
        chat.markReviewed(chat.reviews[0].id)
        #expect(chat.run.badge == .review)
        chat.markReviewed(chat.reviews[1].id)
        #expect(chat.run.badge == .done)
    }

    @Test func commitMarksRemoteReviewsOnlyOnceSettledOnHost() throws {
        let hostA = UUID(), hostB = UUID()
        let turnEnded = Date(timeIntervalSince1970: 1_000)

        var sessions = ChatSessions()
        func addRemoteChat(_ title: String, host: UUID, paths: [String], skipped: Int? = nil) -> String {
            let added = sessions.add(provider: .claude, title: title)
            sessions.update(added.id) { chat in
                chat.place = ChatPlace(host: .remote(id: host, name: "Host"))
                chat.apply(.turnCompleted(summary: nil, usage: nil))
                var review = RunReview(
                    afterMessageID: nil,
                    changes: paths.map { RunFileChange(path: $0, kind: .modified, before: .text("old\n"), after: .text("new\n"), isReported: true) },
                    skipped: skipped
                )
                review.hostTurnEnded = turnEnded.timeIntervalSince1970
                chat.addHostReview(review)
            }
            return added.id
        }

        let aSingle = addRemoteChat("a-single", host: hostA, paths: ["sub/a.swift"])
        let aTwo = addRemoteChat("a-two", host: hostA, paths: ["sub/a.swift", "sub/b.swift"])
        let aSkipped = addRemoteChat("a-skipped", host: hostA, paths: ["sub/a.swift"], skipped: 1)
        let bSingle = addRemoteChat("b-single", host: hostB, paths: ["sub/a.swift"])

        var recordA = HostSyncRecord()
        recordA.synced = Date(timeIntervalSince1970: 990)
        recordA.pausesSaves = true
        recordA.changes = HostChanges(files: [
            HostFile(path: "sub/a.swift", version: "100644 older", isConflict: false),
            HostFile(path: "sub/b.swift", version: "100644 bbb", isConflict: false),
        ], revision: "r1")

        var recordB = HostSyncRecord()
        recordB.synced = Date(timeIntervalSince1970: 1_010)
        recordB.changes = HostChanges(files: [
            HostFile(path: "sub/a.swift", version: "100644 ccc", isConflict: false),
        ], revision: "r2")

        // Committing a local edit while hostA still has unretrieved sub/a.swift marks nothing.
        let beforeRetrieve = sessions.markReviewedForCommit(
            committedPaths: ["/repo/sub/a.swift"],
            dirtyPaths: [],
            normalize: { "/repo/sub/\($0)" },
            normalizeHostPath: { "/repo/\($0)" },
            isPendingOnHost: { host, path, editedAt in
                (host == hostA ? recordA : recordB).hasUnretrievedChange(path, editedAt: editedAt)
            }
        )
        #expect(beforeRetrieve == 0)
        #expect(sessions.session(aSingle)?.run.badge == .review)

        // Retrieving sub/a.swift from hostA (even before background sync runs) settles it on hostA,
        // so committing it marks a-single reviewed, leaves a-two (b.swift still pending),
        // leaves a-skipped (unnamed binary/private file), and leaves b-single (different host).
        recordA.noteRetrieved(["sub/a.swift": "100644 aaa"], copiedAnyway: [])
        #expect(recordA.changes?.files.first?.version == "100644 older")
        #expect(!recordA.hasUnretrievedChange("sub/a.swift", editedAt: turnEnded))
        #expect(recordA.hasUnretrievedChange("sub/b.swift", editedAt: turnEnded))

        let afterRetrieve = sessions.markReviewedForCommit(
            committedPaths: ["/repo/sub/a.swift"],
            dirtyPaths: [],
            normalize: { "/repo/sub/\($0)" },
            normalizeHostPath: { "/repo/\($0)" },
            isPendingOnHost: { host, path, editedAt in
                (host == hostA ? recordA : recordB).hasUnretrievedChange(path, editedAt: editedAt)
            }
        )
        #expect(afterRetrieve == 1)
        #expect(sessions.session(aSingle)?.run.badge == .done)
        #expect(sessions.session(aTwo)?.run.badge == .review)
        #expect(sessions.session(aSkipped)?.run.badge == .review)
        #expect(sessions.session(bSingle)?.run.badge == .review)

        // Direct remote commit of sub/b.swift from hostA clears a-two even before noteRetrieved runs.
        let afterDirectCommit = sessions.markReviewedForCommit(
            committedPaths: ["/repo/sub/b.swift"],
            dirtyPaths: [],
            normalize: { "/repo/sub/\($0)" },
            normalizeHostPath: { "/repo/\($0)" },
            isPendingOnHost: { host, path, editedAt in
                if host == hostA, path == "sub/b.swift" { return false }
                return (host == hostA ? recordA : recordB).hasUnretrievedChange(path, editedAt: editedAt)
            }
        )
        #expect(afterDirectCommit == 1)
        #expect(sessions.session(aTwo)?.run.badge == .done)
        #expect(sessions.session(bSingle)?.run.badge == .review)

        // Unsynced host with no settled entry stays pending.
        let unsynced = HostSyncRecord()
        #expect(unsynced.hasUnretrievedChange("sub/a.swift", editedAt: turnEnded))

        // Pause Syncing: cached v1 is retired when live v2 is retrieved (isCurrent: true),
        // while retrieving an older saved run (isCurrent: false) keeps newer cached v2 pending.
        var paused = HostSyncRecord()
        paused.synced = Date(timeIntervalSince1970: 1_010)
        paused.changes = HostChanges(files: [
            HostFile(path: "sub/a.swift", version: "100644 v1", isConflict: false),
        ], revision: "r3")
        paused.noteRetrieved(["sub/a.swift": "100644 v0"], copiedAnyway: [], isCurrent: false)
        #expect(paused.hasUnretrievedChange("sub/a.swift", editedAt: Date(timeIntervalSince1970: 1_020)))
        paused.noteRetrieved(["sub/a.swift": "100644 v2"], copiedAnyway: [], isCurrent: true)
        #expect(paused.changes == nil)
        #expect(!paused.hasUnretrievedChange("sub/a.swift", editedAt: Date(timeIntervalSince1970: 1_020)))
    }
}
