import Foundation

// MARK: - Three-way merge

/// Which side an overlapping region keeps.
public enum MergeSide: Equatable, Sendable {
    /// The file as it is now (`mine`).
    case mine
    /// The version being restored (`theirs`).
    case theirs
}

/// One region both sides changed differently from `base`, as whole lines (each ending in `\n`
/// except possibly a file's last).
public struct MergeConflict: Equatable, Sendable {
    public let base: [String]
    public let mine: [String]
    public let theirs: [String]
    /// 1-based line in `mine` where the region starts, for showing it in the file.
    public let mineLine: Int

    public var baseText: String { base.joined() }
    public var mineText: String { mine.joined() }
    public var theirsText: String { theirs.joined() }
}

public enum MergeChunk: Equatable, Sendable {
    case resolved([String])
    case conflict(MergeConflict)
}

/// A line-based three-way merge (diff3): changes from `base` to `mine` and from `base` to
/// `theirs` are combined; regions both sides changed, touching ones included, conflict unless
/// both made the same change.
public struct ThreeWayMerge: Equatable, Sendable {
    public let chunks: [MergeChunk]

    public var conflicts: [MergeConflict] {
        chunks.compactMap { if case let .conflict(conflict) = $0 { conflict } else { nil } }
    }

    public var hasConflicts: Bool { !conflicts.isEmpty }

    /// The merged text, taking `choices[i]` (default `.mine`) for the i-th conflict.
    public func text(choosing choices: [MergeSide] = []) -> String {
        var index = 0
        var result = ""
        for chunk in chunks {
            switch chunk {
            case let .resolved(lines): result += lines.joined()
            case let .conflict(conflict):
                let side = index < choices.count ? choices[index] : .mine
                result += (side == .mine ? conflict.mine : conflict.theirs).joined()
                index += 1
            }
        }
        return result
    }

    /// One side's change: `base[baseStart..<baseEnd]` became `side[sideStart..<sideEnd]`.
    struct Edit {
        var baseStart: Int, baseEnd: Int, sideStart: Int, sideEnd: Int
    }

    static func edits(base: [String], side: [String]) -> [Edit] {
        var removed = Set<Int>()
        var inserted = Set<Int>()
        for change in side.difference(from: base) {
            switch change {
            case let .remove(offset, _, _): removed.insert(offset)
            case let .insert(offset, _, _): inserted.insert(offset)
            }
        }
        var edits: [Edit] = []
        var i = 0, j = 0
        while i < base.count || j < side.count {
            if (i < base.count && removed.contains(i)) || (j < side.count && inserted.contains(j)) {
                var edit = Edit(baseStart: i, baseEnd: i, sideStart: j, sideEnd: j)
                while (i < base.count && removed.contains(i)) || (j < side.count && inserted.contains(j)) {
                    if i < base.count, removed.contains(i) { i += 1 } else { j += 1 }
                }
                edit.baseEnd = i
                edit.sideEnd = j
                edits.append(edit)
            } else {
                i += 1
                j += 1
            }
        }
        return edits
    }

    public init(base: String, mine: String, theirs: String) {
        let b = LineDiff.lines(base), m = LineDiff.lines(mine), t = LineDiff.lines(theirs)
        let mineEdits = Self.edits(base: b, side: m)
        let theirEdits = Self.edits(base: b, side: t)
        var chunks: [MergeChunk] = []
        var position = 0 // in base
        var mi = 0, ti = 0
        // Offsets mapping a base line to each side, outside any edit.
        var mineShift = 0, theirShift = 0
        func appendResolved(_ lines: ArraySlice<String>) {
            guard !lines.isEmpty else { return }
            if case let .resolved(previous)? = chunks.last {
                chunks[chunks.count - 1] = .resolved(previous + lines)
            } else {
                chunks.append(.resolved(Array(lines)))
            }
        }
        while mi < mineEdits.count || ti < theirEdits.count {
            // Start a group at the earliest edit, then absorb every edit touching it on either side.
            let startsWithMine = ti >= theirEdits.count
                || (mi < mineEdits.count && mineEdits[mi].baseStart <= theirEdits[ti].baseStart)
            var lo = startsWithMine ? mineEdits[mi].baseStart : theirEdits[ti].baseStart
            var hi = startsWithMine ? mineEdits[mi].baseEnd : theirEdits[ti].baseEnd
            let firstMine = mi, firstTheirs = ti
            var grew = true
            while grew {
                grew = false
                if mi < mineEdits.count, mineEdits[mi].baseStart <= hi, mineEdits[mi].baseEnd >= lo {
                    lo = min(lo, mineEdits[mi].baseStart); hi = max(hi, mineEdits[mi].baseEnd); mi += 1; grew = true
                }
                if ti < theirEdits.count, theirEdits[ti].baseStart <= hi, theirEdits[ti].baseEnd >= lo {
                    lo = min(lo, theirEdits[ti].baseStart); hi = max(hi, theirEdits[ti].baseEnd); ti += 1; grew = true
                }
            }
            appendResolved(b[position..<lo])
            let mineRange = Self.range(of: mineEdits[firstMine..<mi], lo: lo, hi: hi, shift: mineShift)
            let theirRange = Self.range(of: theirEdits[firstTheirs..<ti], lo: lo, hi: hi, shift: theirShift)
            let mineLines = Array(m[mineRange]), theirLines = Array(t[theirRange])
            let mineChanged = mi > firstMine, theirsChanged = ti > firstTheirs
            if !theirsChanged || mineLines == theirLines {
                appendResolved(mineLines[...])
            } else if !mineChanged {
                appendResolved(theirLines[...])
            } else {
                chunks.append(.conflict(MergeConflict(base: Array(b[lo..<hi]), mine: mineLines, theirs: theirLines,
                                                      mineLine: mineRange.lowerBound + 1)))
            }
            mineShift = mineRange.upperBound - hi
            theirShift = theirRange.upperBound - hi
            position = hi
        }
        appendResolved(b[position...])
        self.chunks = chunks
    }

    /// The side's lines standing for `base[lo..<hi]`, given the side's edits in that range and
    /// the side's offset from base before it.
    private static func range(of edits: ArraySlice<Edit>, lo: Int, hi: Int, shift: Int) -> Range<Int> {
        guard let first = edits.first, let last = edits.last else { return (lo + shift)..<(hi + shift) }
        return (first.sideStart - (first.baseStart - lo))..<(last.sideEnd + (hi - last.baseEnd))
    }
}

// MARK: - Revert

/// What reverting one file of a run would do, worked out against the file as it is now. The
/// pre-run version is restored; edits made after the run are kept by a three-way merge (base:
/// post-run, mine: current, theirs: pre-run), and lines both the run and later edits touched
/// are overlaps the person resolves.
public struct RunRevertPlan: Equatable, Sendable {
    public enum Status: Equatable, Sendable {
        /// Still as the run left it: the pre-run version is restored as is.
        case clean
        /// Edited since the run, away from the run's lines: those edits are kept.
        case merged
        /// Edited since the run on lines the run changed: needs a choice per overlap.
        case overlaps
        /// Already matches the pre-run version.
        case alreadyReverted
        /// Can't be reverted; the reason is shown to the person.
        case unavailable(String)
    }

    public enum Action: Equatable, Sendable {
        case write(String)
        case delete
    }

    public let path: String
    public let status: Status
    /// What the file held when the plan was made (nil: missing), so applying can check it
    /// wasn't changed again in between.
    public let current: String?
    public let merge: ThreeWayMerge?
    /// The pre-run text, or nil if the file didn't exist before the run.
    let restore: String?
    /// The pre-run version didn't exist, so an empty result removes the file.
    let restoresMissing: Bool
    /// The file is missing now, so an empty result leaves it missing.
    let currentMissing: Bool

    /// `current` is the file's text now (nil if missing); `currentIsText` false means it's
    /// binary or unreadable.
    public init(change: RunFileChange, current: String?, currentIsText: Bool = true) {
        path = change.path
        self.current = current
        restore = change.before?.text
        restoresMissing = change.before == nil
        currentMissing = current == nil
        guard change.hasDiff else {
            status = .unavailable("Binary or over 1 MB, so the version from before the run wasn’t kept.")
            merge = nil
            return
        }
        guard currentIsText else {
            status = .unavailable("It’s no longer a text file.")
            merge = nil
            return
        }
        let before = change.before?.text, after = change.after?.text
        if current == before {
            status = .alreadyReverted
            merge = nil
        } else if current == after {
            status = .clean
            merge = nil
        } else {
            let merge = ThreeWayMerge(base: after ?? "", mine: current ?? "", theirs: before ?? "")
            self.merge = merge
            status = merge.hasConflicts ? .overlaps : .merged
        }
    }

    public var conflicts: [MergeConflict] { merge?.conflicts ?? [] }

    /// What to do to the file, given a side for each overlap in order (default: keep yours).
    /// Nil when there's nothing to do.
    public func action(choosing choices: [MergeSide] = []) -> Action? {
        switch status {
        case .alreadyReverted, .unavailable: return nil
        case .clean: return restore.map(Action.write) ?? .delete
        case .merged, .overlaps:
            guard let merge else { return nil }
            let text = merge.text(choosing: choices)
            if text.isEmpty, restoresMissing || currentMissing { return currentMissing ? nil : .delete }
            return text == current ? nil : .write(text)
        }
    }
}

extension RunRevertPlan {
    /// A file that can't be reverted for a reason found outside the plan, such as unsaved edits.
    public init(path: String, unavailable reason: String) {
        self.path = path
        status = .unavailable(reason)
        current = nil
        merge = nil
        restore = nil
        restoresMissing = false
        currentMissing = true
    }

    /// Plans a revert against the file on disk under `root`.
    public static func make(for change: RunFileChange, root: URL) -> RunRevertPlan {
        let url = root.appending(path: change.path, directoryHint: .notDirectory)
        guard isInside(url, root: root) else {
            return RunRevertPlan(path: change.path, unavailable: "Its folder is now a link to a place outside the workspace.")
        }
        guard FileManager.default.fileExists(atPath: url.path) else { return RunRevertPlan(change: change, current: nil) }
        let text = RunSnapshot.text(at: url)
        return RunRevertPlan(change: change, current: text, currentIsText: text != nil)
    }

    /// The file itself isn't a symbolic link and no folder on its path leads out of `root`, so
    /// writing or deleting it can't reach anything the snapshot didn't watch.
    static func isInside(_ url: URL, root: URL) -> Bool {
        if (try? FileManager.default.destinationOfSymbolicLink(atPath: url.path)) != nil { return false }
        let base = root.resolvingSymlinksInPath().standardizedFileURL.path
        var folder = url.deletingLastPathComponent()
        // Missing folders (a deleted file being recreated) resolve from their nearest existing parent.
        while !FileManager.default.fileExists(atPath: folder.path), folder.path.count > base.count {
            folder = folder.deletingLastPathComponent()
        }
        let resolved = folder.resolvingSymlinksInPath().standardizedFileURL.path
        return resolved == base || resolved.hasPrefix(base + "/")
    }

    public enum ApplyError: Error, Equatable {
        /// The file changed again after the plan was made.
        case changedSincePlanned
    }

    /// Writes the reverted file under `root`, byte for byte as the snapshot read it. An
    /// existing file is overwritten in place, keeping its permissions. Returns false when
    /// there was nothing to do.
    @discardableResult
    public func apply(choosing choices: [MergeSide] = [], root: URL) throws -> Bool {
        guard let action = action(choosing: choices) else { return false }
        let url = root.appending(path: path, directoryHint: .notDirectory)
        guard Self.isInside(url, root: root) else { throw ApplyError.changedSincePlanned }
        let exists = FileManager.default.fileExists(atPath: url.path)
        let now = exists ? RunSnapshot.text(at: url) : nil
        guard exists != currentMissing, now == current else { throw ApplyError.changedSincePlanned }
        switch action {
        case .delete:
            try FileManager.default.removeItem(at: url)
        case let .write(text):
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }
        return true
    }
}
