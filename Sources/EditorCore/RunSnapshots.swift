import Foundation
import PreCore
import PreExecution
import PreHostClient

/// How much a run snapshot may hold. A file past `maxFileBytes`, a binary file, or one read
/// after `maxTotalBytes` is spent is still listed (size and modification date), so a change
/// to it is reported, but without an earlier version to diff against.
public struct RunSnapshotLimits: Equatable, Sendable {
    public var maxFiles: Int
    public var maxFileBytes: Int
    public var maxTotalBytes: Int

    public init(maxFiles: Int = 20_000, maxFileBytes: Int = 1 << 20, maxTotalBytes: Int = 64 << 20) {
        self.maxFiles = maxFiles
        self.maxFileBytes = maxFileBytes
        self.maxTotalBytes = maxTotalBytes
    }

    public static let standard = RunSnapshotLimits()
}

/// One file as a snapshot saw it.
public struct RunFileState: Equatable, Sendable {
    public var size: Int
    public var modified: Date
    public var inode: UInt64?
    /// The text, or nil for a binary file or one over the limits.
    public var text: String?

    public init(size: Int, modified: Date, inode: UInt64? = nil, text: String? = nil) {
        self.size = size
        self.modified = modified
        self.inode = inode
        self.text = text
    }

    /// Same size, date and inode: the file wasn't written since.
    func isUnchanged(from other: RunFileState) -> Bool {
        size == other.size && modified == other.modified && inode == other.inode
    }
}

/// The workspace's files at one moment, kept in memory. Taken at a run's start and end so
/// review compares the run with what was there before it, in any folder (Git or not), and
/// edits made before the prompt aren't counted as the run's. Walks the folder like Find in
/// Files without Git: `.git`, `.pre` and `.gitignore`d paths are left out.
public struct RunSnapshot: Equatable, Sendable {
    public let root: URL
    public private(set) var files: [String: RunFileState] = [:]
    /// The folder had more than `maxFiles` files; later ones aren't watched.
    public private(set) var isTruncated = false

    public init(root: URL, files: [String: RunFileState] = [:], isTruncated: Bool = false) {
        self.root = root
        self.files = files
        self.isTruncated = isTruncated
    }

    /// Reads the folder. Files unchanged since `previous` (same size, date and inode) reuse
    /// its text instead of being read again, so a snapshot after a run costs a directory walk
    /// plus the files that changed.
    public static func capture(root: URL, reusing previous: RunSnapshot? = nil,
                               limits: RunSnapshotLimits = .standard) -> RunSnapshot {
        let base = root.resolvingSymlinksInPath().standardizedFileURL
        let reuse = previous?.root == root ? previous : nil
        var paths = WorkspaceSearchEngine.discoverWithWalk(root: base, respectGitignore: true)
        var snapshot = RunSnapshot(root: root)
        if paths.count > limits.maxFiles {
            // Keep every path the previous snapshot watched, so a new file sorting earlier can't
            // push an existing one past the cap (it would look deleted); new files fill what's left.
            let known = paths.filter { reuse?.files[$0] != nil }
            let added = paths.filter { reuse?.files[$0] == nil }
            paths = Array(known.prefix(limits.maxFiles)) + added.prefix(max(0, limits.maxFiles - known.count))
            snapshot.isTruncated = true
        }
        var budget = limits.maxTotalBytes
        for path in paths {
            let url = base.appending(path: path, directoryHint: .notDirectory)
            guard var state = Self.state(of: url) else { continue }
            if let old = reuse?.files[path], old.isUnchanged(from: state) {
                state.text = old.text
            } else if state.size <= limits.maxFileBytes, state.size <= budget {
                state.text = Self.text(at: url)
            }
            if let text = state.text { budget -= text.utf8.count }
            snapshot.files[path] = state
        }
        return snapshot
    }

    static func state(of url: URL) -> RunFileState? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              attributes[.type] as? FileAttributeType == .typeRegular else { return nil }
        return RunFileState(size: (attributes[.size] as? NSNumber)?.intValue ?? 0,
                            modified: attributes[.modificationDate] as? Date ?? .distantPast,
                            inode: (attributes[.systemFileNumber] as? NSNumber)?.uint64Value)
    }

    /// UTF-8 text without NUL bytes; nil for anything else (treated as binary).
    static func text(at url: URL) -> String? {
        guard let data = try? Data(contentsOf: url), !data.contains(0), !GitBaselines.isLFSPointer(data) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// What changed between this snapshot (before) and `after`, sorted by path. Paths in
    /// `reported` (the agent's own edit events, relative to the root) count as the agent's;
    /// every other change is `observed`, since a shell command, a build or the person could
    /// have made it. A file rewritten with the same text isn't a change.
    public func changes(to after: RunSnapshot, reported: Set<String> = []) -> [RunFileChange] {
        var result: [RunFileChange] = []
        for path in Set(files.keys).union(after.files.keys).sorted() {
            let old = files[path]
            let new = after.files[path]
            let kind: RunFileChange.Kind
            switch (old, new) {
            case (nil, nil): continue
            case (nil, _): kind = .created
            case (_, nil): kind = .deleted
            case let (old?, new?):
                if let a = old.text, let b = new.text {
                    guard a != b else { continue }
                } else if old.isUnchanged(from: new) {
                    continue
                }
                kind = .modified
            }
            result.append(RunFileChange(path: path, kind: kind,
                                        before: old.map { $0.text.map(RunFileChange.Content.text) ?? .unavailable },
                                        after: new.map { $0.text.map(RunFileChange.Content.text) ?? .unavailable },
                                        isReported: reported.contains(path)))
        }
        return result
    }
}

/// One file a run changed, with its text before and after when the snapshot kept it. Saved
/// with the chat (step 20e), hunks included.
public struct RunFileChange: Identifiable, Equatable, Codable, Sendable {
    public enum Kind: String, Equatable, Codable, Sendable {
        case created, modified, deleted

        /// The status letter shown beside the path.
        public var code: String {
            switch self {
            case .created: "A"
            case .modified: "M"
            case .deleted: "D"
            }
        }
    }

    public enum Content: Equatable, Codable, Sendable {
        case text(String)
        /// Binary, or over the snapshot limits.
        case unavailable

        public var text: String? {
            if case let .text(text) = self { return text }
            return nil
        }
    }

    public var id: String { path }
    /// Relative to the workspace's main folder.
    public let path: String
    public let kind: Kind
    /// Nil when the file didn't exist before (`created`).
    public let before: Content?
    /// Nil when the file is gone (`deleted`).
    public let after: Content?
    /// The agent reported editing this file; otherwise the change was only observed on disk.
    public let isReported: Bool
    /// Saved with the chat too, so a restored card doesn't rework a large diff on the main thread.
    public let hunks: [DiffHunk]

    public init(path: String, kind: Kind, before: Content?, after: Content?, isReported: Bool) {
        self.path = path
        self.kind = kind
        self.before = before
        self.after = after
        self.isReported = isReported
        if before != .unavailable, after != .unavailable {
            hunks = LineDiff.hunks(old: before?.text ?? "", new: after?.text ?? "")
        } else {
            hunks = []
        }
    }

    /// A diff can be shown: both sides were kept (a missing side counts as empty).
    public var hasDiff: Bool { before != .unavailable && after != .unavailable }

    public var added: Int { hunks.reduce(0) { $0 + $1.lines.filter { $0.kind == .added }.count } }
    public var removed: Int { hunks.reduce(0) { $0 + $1.lines.filter { $0.kind == .removed }.count } }
}

/// The files one run (one turn, from Send until it ends) changed, kept with the chat. Its
/// review state is separate from whether a run is going: a stopped or failed run keeps its
/// changes until the person marks them reviewed. Saved with the chat (step 20e).
public struct RunReview: Identifiable, Equatable, Codable, Sendable {
    /// What to do when a host couldn't say what a turn changed.
    public static func unavailable(on host: String, branch: String?) -> String {
        "Pre couldn’t get this turn’s changes from \(host). " + "Changes shows what’s uncommitted there" + (branch.map { " while \($0) is checked out here." } ?? ".")
    }

    /// What a reviewer is asked, with the run's changes attached.
    public static let reviewPrompt = "Review changes. If you disagree with a decision the author’s reply states, name that decision and give a concrete reason. Don’t modify files or run commands that change the workspace; report findings only."

    public let id: UUID
    /// The transcript message the run ended after; the review card shows below it.
    public let afterMessageID: UUID?
    /// Where each run stacked under this one ended, oldest first; nil for a single run's card.
    public private(set) var stackedMessageIDs: [UUID]?
    public let changes: [RunFileChange]
    /// The folder had more files than a snapshot watches.
    public let isTruncated: Bool
    /// A failed comparison must not be presented as a successful turn with no edits.
    public let changesUnavailable: Bool
    /// Changed files a host names but doesn't send, such as binary or large ones; nil without any.
    public let omitted: [WorktreeChanges.Omission]?
    public var isReviewed = false
    /// Files reverted to their pre-run version from this card (step 20c).
    public var revertedPaths: Set<String> = []
    /// An inline auto-review run from this card's "Review in…" menu.
    public var agentReview: RunAgentReview?

    public init(id: UUID = UUID(), afterMessageID: UUID?, changes: [RunFileChange], isTruncated: Bool = false, changesUnavailable: Bool = false,
                omitted: [WorktreeChanges.Omission] = []) {
        self.id = id
        self.omitted = omitted.isEmpty ? nil : omitted
        self.afterMessageID = afterMessageID
        self.changes = changes
        self.changesUnavailable = changesUnavailable
        self.isTruncated = isTruncated
    }

    /// What a turn on a host changed in its worktree. Paths in `elsewhere` were reported by another
    /// chat's agent, so they're left out unless this one reported them too.
    public init(host changes: WorktreeChanges, afterMessageID: UUID?, reported: Set<String>, elsewhere: Set<String>) {
        func isOwn(_ path: String) -> Bool { reported.contains(path) || !elsewhere.contains(path) }
        let files = changes.files.filter { isOwn($0.key) }
        self.init(afterMessageID: afterMessageID, changes: files.sorted { $0.key < $1.key }.map { path, file in
            RunFileChange(path: path, kind: file.before == nil ? .created : file.after == nil ? .deleted : .modified,
                          before: file.before.map { .text(String(decoding: $0, as: UTF8.self)) },
                          after: file.after.map { .text(String(decoding: $0, as: UTF8.self)) }, isReported: reported.contains(path))
        }, omitted: changes.omitted.filter { isOwn($0.path) }.sorted { $0.path < $1.path })
    }

    /// The messages this card's runs ended after, oldest first.
    public var runEndMessageIDs: [UUID] {
        (stackedMessageIDs ?? []) + (afterMessageID.map { [$0] } ?? [])
    }

    /// How many files changed, with or without a diff here.
    public var changedCount: Int { changes.count + (omitted?.count ?? 0) }

    /// Whether both runs' changes are known.
    public static func canStack(_ earlier: RunReview, under later: RunReview) -> Bool {
        [earlier, later].allSatisfy { !$0.changesUnavailable }
    }

    /// Files both runs changed that one card can't show correctly: the file changed between the
    /// runs (you or another chat edited it), so reverting the stack would undo that edit too, or
    /// one of the cards reverted it, so the outer versions no longer describe what's on disk. Also files
    /// only one card has a diff of because the host didn't send the other version.
    public static func stackConflicts(_ earlier: RunReview, under later: RunReview) -> [String] {
        let laterByPath = Dictionary(later.changes.map { ($0.path, $0) }, uniquingKeysWith: { a, _ in a })
        let omittedEarlier = Set(earlier.omitted?.map(\.path) ?? []), omittedLater = Set(later.omitted?.map(\.path) ?? [])
        let halfKnown = earlier.changes.map(\.path).filter(omittedLater.contains) + later.changes.map(\.path).filter(omittedEarlier.contains)
        return halfKnown + earlier.changes.compactMap { first in
            guard let last = laterByPath[first.path] else { return nil }
            let conflict = first.after != last.before
                || earlier.revertedPaths.contains(first.path) || later.revertedPaths.contains(first.path)
            return conflict ? first.path : nil
        }
    }

    /// `later` with `earlier`'s changes stacked under it, as one card: each file goes from its
    /// version before `earlier` to its version after `later`. It keeps `later`'s ID and place.
    /// Only for runs that `canStack`, without `stackConflicts`. The inline agent reviews are dropped, because
    /// they reviewed only one part. Recomputes hunks, so call it off the main thread.
    public static func stacking(_ earlier: RunReview, under later: RunReview) -> RunReview {
        let laterByPath = Dictionary(later.changes.map { ($0.path, $0) }, uniquingKeysWith: { a, _ in a })
        let earlierPaths = Set(earlier.changes.map(\.path))
        var changes: [RunFileChange] = []
        var reverted = Set<String>()
        for first in earlier.changes {
            guard let last = laterByPath[first.path] else {
                changes.append(first)
                if earlier.revertedPaths.contains(first.path) { reverted.insert(first.path) }
                continue
            }
            let before = first.before
            let after = last.after
            let kind: RunFileChange.Kind
            switch (before, after) {
            case (nil, nil): continue
            case (nil, _): kind = .created
            case (_, nil): kind = .deleted
            default:
                if before == after, before != .unavailable { continue }
                kind = .modified
            }
            changes.append(RunFileChange(path: first.path, kind: kind, before: before, after: after,
                                         isReported: first.isReported || last.isReported))
        }
        for last in later.changes where !earlierPaths.contains(last.path) {
            changes.append(last)
            if later.revertedPaths.contains(last.path) { reverted.insert(last.path) }
        }
        let omitted = Dictionary(((earlier.omitted ?? []) + (later.omitted ?? [])).map { ($0.path, $0) }, uniquingKeysWith: { $1 })
        var stacked = RunReview(id: later.id, afterMessageID: later.afterMessageID, changes: changes,
                                isTruncated: earlier.isTruncated || later.isTruncated,
                                omitted: omitted.values.sorted { $0.path < $1.path })
        stacked.stackedMessageIDs = earlier.runEndMessageIDs + (later.stackedMessageIDs ?? [])
        stacked.isReviewed = earlier.isReviewed && later.isReviewed
        stacked.revertedPaths = reverted
        return stacked
    }
}

/// An inline code review run from a `RunReviewCard` ("Review in…" with auto-send back enabled).
/// Runs in an isolated read-only Plan session and hands its findings back to the origin chat.
public struct RunAgentReview: Identifiable, Equatable, Codable, Sendable {
    public enum Status: String, Codable, Equatable, Sendable {
        case running, completed, stopped, failed
    }

    public let id: UUID
    public let provider: ChatProvider
    /// Display label for the reviewer (e.g. "Codex · GPT-5.4").
    public let modelName: String
    public var status: Status
    /// Accumulated assistant review prose (Markdown).
    public var text: String
    /// Error message when `status == .failed`.
    public var error: String?
    /// Transient activity label while running (e.g. "Read: ChatsUI.swift").
    public var activity: String?
    /// True once the completed review has been sent (or queued) back to the origin chat.
    public var sentBack: Bool
    /// The review's run on a host while it goes on there, to follow it again after a relaunch.
    public var hostRecord: HostTaskRecord?

    public init(id: UUID = UUID(), provider: ChatProvider, modelName: String,
                status: Status = .running, text: String = "", error: String? = nil,
                activity: String? = nil, sentBack: Bool = false) {
        self.id = id
        self.provider = provider
        self.modelName = modelName
        self.status = status
        self.text = text
        self.error = error
        self.activity = activity
        self.sentBack = sentBack
    }

    /// The findings as a message to the chat whose changes were reviewed, or nil without any.
    public func feedback(permission: AgentPermissionLevel, skills: [String]) -> ChatDraft? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return ChatDraft(
            text: "Review feedback from \(modelName). Evaluate each finding and fix what matters. Where you disagree with a finding, don’t settle it yourself: ask the person with your interactive question tool, giving the finding, your reason, and the choice to fix it or keep it as is.",
            displayText: "Sent review from \(modelName)",
            attachments: [.agentReview(trimmed, reviewer: modelName)],
            permission: permission,
            skills: skills
        )
    }
}

/// Reduces streaming `AgentEvent`s from an isolated inline review turn into a `RunAgentReview`.
public struct RunAgentReviewReducer: Sendable {
    private var segments: [String] = []
    private var isStreamingSegment = false

    public init() {}

    public mutating func apply(_ event: AgentEvent, to review: inout RunAgentReview) {
        switch event {
        case let .assistantTextDelta(_, delta):
            if isStreamingSegment, !segments.isEmpty {
                segments[segments.count - 1] += delta
            } else {
                segments.append(delta)
                isStreamingSegment = true
            }
            review.activity = nil
            review.text = renderedText()
        case let .assistantMessage(_, text):
            if isStreamingSegment, !segments.isEmpty {
                segments[segments.count - 1] = text
            } else {
                segments.append(text)
                isStreamingSegment = true
            }
            review.activity = nil
            review.text = renderedText()
        case let .toolStarted(tool):
            isStreamingSegment = false
            review.activity = "\(tool.name): \(tool.summary)"
        case let .approvalRequested(request):
            isStreamingSegment = false
            review.activity = "Waiting for approval: \(request.summary)"
        case let .failed(_, message):
            isStreamingSegment = false
            review.status = .failed
            review.error = message
            review.activity = nil
        case .cancelled:
            isStreamingSegment = false
            review.status = .stopped
            review.activity = nil
        case .turnCompleted:
            isStreamingSegment = false
            if review.status == .running { review.status = .completed }
            review.activity = nil
        default:
            break
        }
    }

    private func renderedText() -> String {
        segments
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n\n")
    }
}

// MARK: - Line diff

public struct DiffLine: Equatable, Codable, Sendable {
    public enum Kind: Equatable, Codable, Sendable { case context, added, removed }
    public let kind: Kind
    public let text: String
    /// 1-based line in the earlier version (context and removed lines).
    public let oldLine: Int?
    /// 1-based line in the later version (context and added lines).
    public let newLine: Int?
    /// The file's last line, without a final newline (`\ No newline at end of file`).
    public var missingNewline = false
}

/// A run of changed lines with up to three unchanged lines around it, as in `git diff`.
public struct DiffHunk: Equatable, Codable, Sendable {
    public let lines: [DiffLine]

    public var oldStart: Int { lines.first { $0.oldLine != nil }?.oldLine ?? 0 }
    public var newStart: Int { lines.first { $0.newLine != nil }?.newLine ?? 0 }
    public var oldCount: Int { lines.filter { $0.oldLine != nil }.count }
    public var newCount: Int { lines.filter { $0.newLine != nil }.count }

    /// The line to open the later version at: the first added line, or for a pure removal the
    /// line that now sits where the removed text was.
    public var focusLine: Int {
        if let line = lines.first(where: { $0.kind == .added })?.newLine { return line }
        guard let index = lines.firstIndex(where: { $0.kind == .removed }) else { return max(1, newStart) }
        let next = lines[index...].first { $0.newLine != nil }?.newLine
        let previous = lines[..<index].last { $0.newLine != nil }?.newLine
        return max(1, next ?? previous.map { $0 + 1 } ?? 1)
    }

    /// The `@@ -a,b +c,d @@` header line.
    public var header: String {
        let old = oldCount == 0 ? "\(max(0, oldStart - 1)),0" : "\(oldStart),\(oldCount)"
        let new = newCount == 0 ? "\(max(0, newStart - 1)),0" : "\(newStart),\(newCount)"
        return "@@ -\(old) +\(new) @@"
    }

    /// The hunk as unified-diff text, header first.
    public var text: String {
        ([header] + lines.map { line in
            let prefix = switch line.kind {
            case .context: " "
            case .added: "+"
            case .removed: "-"
            }
            return prefix + line.text + (line.missingNewline ? "\n\\ No newline at end of file" : "")
        }).joined(separator: "\n")
    }
}

public enum LineDiff {
    /// Splits after each `\n`, keeping it, so adding or removing a final newline is a change.
    static func lines(_ text: String) -> [String] {
        // Search the bytes: as Characters, "\r\n" is one grapheme that doesn't equal "\n".
        var lines: [String] = []
        let utf8 = text.utf8
        var start = utf8.startIndex
        while let newline = utf8[start...].firstIndex(of: UInt8(ascii: "\n")) {
            let end = utf8.index(after: newline)
            lines.append(String(text[start..<end]))
            start = end
        }
        if start < utf8.endIndex { lines.append(String(text[start...])) }
        return lines
    }

    private static func line(_ kind: DiffLine.Kind, _ raw: String, old: Int?, new: Int?) -> DiffLine {
        // As a Character, "\r\n" isn't "\n", so check both; dropLast removes the whole line ending.
        let ended = raw.hasSuffix("\n") || raw.hasSuffix("\r\n")
        return DiffLine(kind: kind, text: ended ? String(raw.dropLast()) : raw, oldLine: old, newLine: new,
                        missingNewline: !ended)
    }

    /// The changes from `old` to `new` grouped into hunks with `context` unchanged lines around each.
    public static func hunks(old: String, new: String, context: Int = 3) -> [DiffHunk] {
        let a = lines(old)
        let b = lines(new)
        let difference = b.difference(from: a)
        var removed = Set<Int>()
        var inserted = Set<Int>()
        for change in difference {
            switch change {
            case let .remove(offset, _, _): removed.insert(offset)
            case let .insert(offset, _, _): inserted.insert(offset)
            }
        }
        var all: [DiffLine] = []
        var i = 0, j = 0
        while i < a.count || j < b.count {
            if i < a.count, removed.contains(i) {
                all.append(line(.removed, a[i], old: i + 1, new: nil))
                i += 1
            } else if j < b.count, inserted.contains(j) {
                all.append(line(.added, b[j], old: nil, new: j + 1))
                j += 1
            } else {
                all.append(line(.context, b[j], old: i + 1, new: j + 1))
                i += 1
                j += 1
            }
        }
        let changed = all.indices.filter { all[$0].kind != .context }
        guard !changed.isEmpty else { return [] }
        var hunks: [DiffHunk] = []
        var start = max(0, changed[0] - context)
        var end = min(all.count - 1, changed[0] + context)
        for index in changed.dropFirst() {
            if index - context <= end + 1 {
                end = min(all.count - 1, index + context)
            } else {
                hunks.append(DiffHunk(lines: Array(all[start...end])))
                start = max(0, index - context)
                end = min(all.count - 1, index + context)
            }
        }
        hunks.append(DiffHunk(lines: Array(all[start...end])))
        return hunks
    }
}

public extension SmartEntry {
    static let runDiffPrefix = "run-diff/"
    static let runDiffDetail = "Run Changes"

    struct RunDiffRef: Equatable {
        public let chatID: SmartEntry.ID
        public let reviewID: UUID
        public let path: String
    }

    static func runDiff(chatID: SmartEntry.ID, reviewID: UUID, path: String) -> SmartEntry {
        SmartEntry(
            id: "\(runDiffPrefix)\(chatID)/\(reviewID.uuidString)/\(path)",
            kind: .diff,
            title: path,
            detail: runDiffDetail
        )
    }

    static func parseRunDiff(_ id: SmartEntry.ID) -> RunDiffRef? {
        guard id.hasPrefix(runDiffPrefix) else { return nil }
        let parts = id.split(separator: "/", maxSplits: 3, omittingEmptySubsequences: false)
        guard parts.count == 4, parts[0] == "run-diff",
              !parts[1].isEmpty,
              let reviewID = UUID(uuidString: String(parts[2])),
              !parts[3].isEmpty else { return nil }
        return RunDiffRef(chatID: String(parts[1]), reviewID: reviewID, path: String(parts[3]))
    }
}

public extension WorktreeChanges.Omission.Reason {
    /// Why a host didn't send a changed file.
    var label: String {
        switch self {
        case .path: "Private or unsupported path"
        case .link: "Link or submodule"
        case .lfs: "Git LFS pointer"
        case .binary: "Not UTF-8 text"
        case .tooLarge: "Larger than 1 MB"
        case .overLimit: "Too many large files to read at once"
        }
    }
}
