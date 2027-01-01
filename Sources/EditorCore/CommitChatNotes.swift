import CryptoKit
import Foundation

/// What a chat turn behind a commit was asked and said it did, for drafting the commit message.
public struct CommitMessageNote: Equatable, Hashable, Sendable {
    /// Nil when the message says nothing by itself, such as "Yes" or a prompt Pre wrote.
    public let asked: String?
    public let reported: String?

    public init(asked: String?, reported: String?) {
        self.asked = asked
        self.reported = reported
    }
}

/// One file in a commit: its version in the last commit and the one being committed.
public struct CommitFileVersions: Equatable, Sendable {
    public enum Version: Equatable, Sendable {
        /// There's no file.
        case absent
        /// Git's blob ID, possibly abbreviated.
        case blob(String)
        case unknown

        init(mode: String, id: String) {
            self = mode == "000000" ? .absent : .blob(id)
        }

        func matches(_ other: Version) -> Bool {
            switch (self, other) {
            case (.absent, .absent): true
            case let (.blob(a), .blob(b)): a.hasPrefix(b) || b.hasPrefix(a)
            default: false
            }
        }
    }

    public let path: String
    public let committed: Version
    public let current: Version

    public init(path: String, committed: Version, current: Version) {
        self.path = path
        self.committed = committed
        self.current = current
    }

    public init(_ entry: HostChangeList.Entry) {
        func version(_ text: String) -> Version {
            let parts = text.split(separator: " ")
            return parts.count == 2 ? Version(mode: String(parts[0]), id: String(parts[1])) : .unknown
        }
        self.init(path: entry.path, committed: version(entry.before), current: version(entry.after))
    }

    /// The versions each `index old..new` line of a patch names.
    public static func parse(patch: String) -> [CommitFileVersions] {
        var result: [CommitFileVersions] = []
        var path: String?, isNew = false, isDeleted = false
        for line in patch.split(separator: "\n") {
            if line.hasPrefix("diff --git ") {
                path = line.range(of: " b/").map { String(line[$0.upperBound...]) }
                (isNew, isDeleted) = (false, false)
            } else if line.hasPrefix("new file mode ") {
                isNew = true
            } else if line.hasPrefix("deleted file mode ") {
                isDeleted = true
            } else if line.hasPrefix("index "), let file = path {
                let ids = line.dropFirst("index ".count).prefix { $0 != " " }.components(separatedBy: "..")
                guard ids.count == 2 else { continue }
                // Zeros can also mean Git didn't compute the worktree's ID.
                func version(_ id: String, isAbsent: Bool) -> Version {
                    isAbsent ? .absent : id.allSatisfy { $0 == "0" } ? .unknown : .blob(id)
                }
                result.append(CommitFileVersions(path: file, committed: version(ids[0], isAbsent: isNew),
                                                 current: version(ids[1], isAbsent: isDeleted)))
                path = nil
            }
        }
        return result
    }

    /// The blob ID Git gives `data`.
    static func blob(_ data: Data) -> Version {
        var hash = Insecure.SHA1()
        hash.update(data: Data("blob \(data.count)\0".utf8))
        hash.update(data: data)
        return .blob(hash.finalize().map { String(format: "%02x", $0) }.joined())
    }
}

/// Finds the chat turns whose edits are in a commit, by the file versions each turn saved. Turns
/// that were already committed or undone don't lead to the version being committed, so they're left out.
public enum CommitChatNotes {
    static let maxTurns = 3
    /// Shorter messages ("Yes", "Fix all") say nothing by themselves. In UTF-8 bytes, as
    /// a few Chinese characters say as much as a few English words.
    static let minAskedBytes = 25

    /// Up to three turns, oldest first within each chat. `folder` is where local chats' paths
    /// start in the repository, such as `app/`; a host's chats use the repository's own paths.
    public static func notes(for files: [CommitFileVersions], in sessions: [ChatSession], folder: String = "") -> [CommitMessageNote] {
        let byPath = Dictionary(files.map { ($0.path, $0) }, uniquingKeysWith: { first, _ in first })
        var turns: [(session: ChatSession, review: RunReview)] = []
        var edits: [String: [(turn: Int, change: RunFileChange)]] = [:]
        for session in sessions {
            let prefix = session.place?.host.hostID == nil ? folder : ""
            for review in session.reviews {
                for change in review.changes where !review.revertedPaths.contains(change.path) {
                    let path = prefix + change.path
                    if byPath[path] != nil { edits[path, default: []].append((turns.count, change)) }
                }
                turns.append((session, review))
            }
        }
        var scores: [Int: Int] = [:]
        var editedSince: [(file: CommitFileVersions, edits: [(turn: Int, change: RunFileChange)])] = []
        for (path, candidates) in edits {
            guard let file = byPath[path], !file.current.matches(file.committed) else { continue }
            let turns = leading(candidates, to: file)
            if turns.isEmpty { editedSince.append((file, candidates)) }
            for turn in turns { scores[turn, default: 0] += 1 }
        }
        // A file edited by hand since a turn no longer has that turn's version, and neither does one whose
        // edits were discarded. Count it only for turns other files show are still there.
        let present = Set(scores.keys)
        for (file, candidates) in editedSince {
            for turn in starting(candidates, from: file).intersection(present) { scores[turn, default: 0] += 1 }
        }
        guard let best = scores.values.max() else { return [] }
        // A turn that touched only a few of the files describes other work.
        var found: [(turn: Int, notes: [CommitMessageNote])] = [], room = maxTurns
        for (turn, _) in scores.filter({ $0.value * 2 >= best }).sorted(by: { ($0.value, $0.key) > ($1.value, $1.key) }) where room > 0 {
            let (session, review) = turns[turn]
            // A stacked card has several turns, and doesn't say which one changed a file.
            let notes = review.runEndMessageIDs.compactMap { note(endingAt: $0, in: session) }.suffix(room)
            room -= notes.count
            found.append((turn, Array(notes)))
        }
        return found.sorted { $0.turn < $1.turn }.flatMap(\.notes)
    }

    private typealias Step = (turn: Int, near: CommitFileVersions.Version, far: CommitFileVersions.Version)

    /// The turns that lead back from the current version, as far as the committed one.
    private static func leading(_ edits: [(turn: Int, change: RunFileChange)], to file: CommitFileVersions) -> Set<Int> {
        follow(edits.map { ($0.turn, version($0.change.after), version($0.change.before)) }, from: file.current, committed: file.committed)
    }

    /// The turns that lead on from the committed version.
    private static func starting(_ edits: [(turn: Int, change: RunFileChange)], from file: CommitFileVersions) -> Set<Int> {
        follow(edits.map { ($0.turn, version($0.change.before), version($0.change.after)) }, from: file.committed, committed: file.committed)
    }

    private static func follow(_ steps: [Step], from start: CommitFileVersions.Version, committed: CommitFileVersions.Version) -> Set<Int> {
        var reached = [start], used = Set<Int>()
        while let version = reached.popLast() {
            for index in steps.indices where !used.contains(index) && steps[index].near.matches(version) {
                used.insert(index)
                if !steps[index].far.matches(committed) { reached.append(steps[index].far) }
            }
        }
        return Set(used.map { steps[$0].turn })
    }

    private static func version(_ content: RunFileChange.Content?) -> CommitFileVersions.Version {
        guard let content else { return .absent }
        return content.text.map { CommitFileVersions.blob(Data($0.utf8)) } ?? .unknown
    }

    private static func note(endingAt end: UUID, in session: ChatSession) -> CommitMessageNote? {
        guard let index = session.messages.firstIndex(where: { $0.id == end }) else { return nil }
        let message = session.messages[...index].last { $0.role == .user }
        let asked = message.flatMap { $0.displayText == nil && $0.text.utf8.count >= minAskedBytes ? sanitizeSingleLine($0.text, maxLength: 300) : nil }
        let reported = session.finalReply(endingAt: end).map { sanitizeSingleLine($0, maxLength: 450) }.flatMap { $0.isEmpty ? nil : $0 }
        return asked == nil && reported == nil ? nil : CommitMessageNote(asked: asked, reported: reported)
    }
}
