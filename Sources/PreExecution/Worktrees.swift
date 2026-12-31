#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif
import Foundation
import PreCore

public enum ManagedWorktreeError: Error, LocalizedError, Equatable {
    /// Nothing recorded under this ID (it was removed or never existed).
    case unknown(String)
    case inUse(String)
    /// It holds work that only an explicit confirmation may delete.
    case needsConfirmation(String)
    case refused(String)

    public var errorDescription: String? {
        switch self {
        case .unknown: "That worktree no longer exists."
        case .inUse: "Something is still running in this folder. Stop its tasks and replies and close its terminals first."
        case .needsConfirmation(let message), .refused(let message): message
        }
    }
}

/// A lock on one worktree, held as an open file so the system drops it when its holder exits.
/// Runs and shells share it. Removing needs it alone. A shell passes the open file
/// to everything it starts, so the lease lasts until the last of them exits.
public final class WorktreeLease: @unchecked Sendable {
    private let descriptor: Int32

    private init(_ descriptor: Int32) { self.descriptor = descriptor }
    deinit { close(descriptor) }

    /// For handing the hold to a child process.
    public var fileDescriptor: Int32 { descriptor }

    /// Nil when the lock is taken in a conflicting way or the worktree is going away.
    public static func take(on worktree: String, exclusive: Bool = false, inherited: Bool = false) -> WorktreeLease? {
        let path = worktree + ".lock"
        let fd = open(path, O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { return nil }
        var held = stat(), current = stat()
        // The file may have been deleted with its worktree between opening and locking it.
        guard flock(fd, (exclusive ? LOCK_EX : LOCK_SH) | LOCK_NB) == 0,
              fstat(fd, &held) == 0, lstat(path, &current) == 0, held.st_ino == current.st_ino, held.st_dev == current.st_dev else {
            close(fd)
            return nil
        }
        if inherited { _ = fcntl(fd, F_SETFD, 0) }
        return WorktreeLease(fd)
    }

    public static func isHeld(on worktree: String) -> Bool {
        guard WorktreeFiles.isRegular(worktree + ".lock") else { return false }
        return take(on: worktree, exclusive: true) == nil
    }
}

/// Checks that never follow a link at the final component.
public enum WorktreeFiles {
    public static func exists(_ path: String) -> Bool { mode(path) != nil }
    public static func isDirectory(_ path: String) -> Bool { mode(path) == S_IFDIR }
    public static func isRegular(_ path: String) -> Bool { mode(path) == S_IFREG }

    private static func mode(_ path: String) -> mode_t? {
        var info = stat()
        return lstat(path, &info) == 0 ? info.st_mode & S_IFMT : nil
    }

    public static func canonical(_ path: String) -> String? {
        guard let resolved = realpath(path, nil) else { return nil }
        defer { free(resolved) }
        return String(cString: resolved)
    }
}

extension GitBaselines {
    /// The blob contains a Git LFS reference, not the bytes of the working file.
    public static func isLFSPointer(_ data: Data) -> Bool {
        data.starts(with: "version https://git-lfs.github.com/spec/v1".utf8)
            || data.starts(with: "version https://hawser.github.com/spec/v1".utf8)
    }

    public struct FilePair: Sendable {
        public let path: String
        public let modes: [String]
        public let hashes: [String]

        public var regular: Bool { modes.allSatisfy { ["100644", "000000", "100755"].contains($0) } }
    }

    /// List paths before deciding which versions can be displayed locally or sent over the wire.
    public static func filePairs(from base: String, to tree: String, in checkout: String, git: GitRunner) async throws -> [FilePair] {
        let raw = try await git.data(["diff-tree", "--raw", "--no-abbrev", "--no-renames", "-r", "-z", base, tree], in: checkout)
        var fields = raw.split(separator: 0).makeIterator()
        var pairs: [FilePair] = []
        while let header = fields.next(), let bytes = fields.next() {
            let parts = String(decoding: header, as: UTF8.self).dropFirst().split(separator: " ")
            guard parts.count == 5, let path = String(data: bytes, encoding: .utf8), !isPrivate(path) else { continue }
            pairs.append(FilePair(path: path, modes: parts.prefix(2).map(String.init), hashes: parts[2...3].map(String.init)))
        }
        return pairs
    }

    public static func changes(from base: String, to tree: String, in checkout: String, git: GitRunner, limitingTo paths: Set<String>? = nil) async throws -> WorktreeChanges {
        guard let all = try await WorktreeChanges.collect({
            try await changesBatch(from: base, to: tree, after: $0, in: checkout, git: git, limitingTo: paths)
        }) else { throw GitBaselineError.refused("The files changed. Try again.") }
        return all
    }

    /// The changed files with line counts, for choosing which contents to read.
    public static func changeList(from base: String, to tree: String, in checkout: String, git: GitRunner) async throws -> HostChangeList {
        let pairs = try await filePairs(from: base, to: tree, in: checkout, git: git)
        let listed = pairs.prefix(HostChangeList.listed)
        let raw = try await git.data(["diff-tree", "--numstat", "--no-renames", "-r", "-z", base, tree], in: checkout)
        // "added TAB removed TAB path", with "-" for both counts of a binary file.
        var lines: [String: (added: Int?, removed: Int?)] = [:]
        for record in raw.split(separator: 0) {
            let fields = String(decoding: record, as: UTF8.self).split(separator: "\t", maxSplits: 2)
            if fields.count == 3 { lines[String(fields[2])] = (Int(fields[0]), Int(fields[1])) }
        }
        let regular = listed.filter(\.regular)
        let sizes = try await blobSizes(Set(regular.flatMap(\.hashes).filter { !$0.allSatisfy { $0 == "0" } }), in: checkout, git: git)
        return HostChangeList(baseline: base, revision: try CommitID(tree), entries: listed.map { pair in
            let counts = lines[pair.path]
            let omission: WorktreeChanges.Omission.Reason? =
                !WorktreeChanges.isSafe(pair.path) ? .path
                : !pair.regular ? .link
                : pair.hashes.contains { sizes[$0] ?? 0 > WorktreeChanges.maxFileBytes } ? .tooLarge
                : counts != nil && counts?.added == nil ? .binary : nil
            return .init(path: pair.path, before: "\(pair.modes[0]) \(pair.hashes[0])", after: "\(pair.modes[1]) \(pair.hashes[1])",
                         added: counts?.added ?? 0, removed: counts?.removed ?? 0, omission: omission)
        }, count: pairs.count)
    }

    /// The contents of `hashes` this repository has. Others are left out.
    public static func blobs(_ hashes: Set<String>, in checkout: String, git: GitRunner) async throws -> [String: Data] {
        guard !hashes.isEmpty else { return [:] }
        let query = Data((hashes.joined(separator: "\n") + "\n").utf8)
        let output = try await git.data(["cat-file", "--batch"], in: checkout, stdin: query)
        var blobs: [String: Data] = [:]
        var rest = output[...]
        while let end = rest.firstIndex(of: 10) {
            let header = String(decoding: rest[..<end], as: UTF8.self).split(separator: " ")
            rest = rest[(end + 1)...]
            if header.last == "missing" { continue }
            guard header.count == 3, let size = Int(header[2]), size >= 0, size < rest.count else {
                throw GitBaselineError.refused("Incomplete Git batch response.")
            }
            if header[1] == "blob" { blobs[String(header[0])] = Data(rest.prefix(size)) }
            rest = rest.dropFirst(size + 1)
        }
        return blobs
    }

    /// The changed files from `cursor` on, up to one reply's worth of contents. With `omitsBefore`, earlier
    /// versions are named by hash only; they still count toward the limits.
    public static func changesBatch(from base: String, to tree: String, after cursor: WorktreeChanges.Cursor?, in checkout: String,
                                    git: GitRunner, limitingTo paths: Set<String>? = nil,
                                    omitsBefore: Bool = false) async throws -> WorktreeChanges {
        var result = WorktreeChanges(baseline: base, revision: tree)
        let pairs = try await filePairs(from: base, to: tree, in: checkout, git: git)
            .filter { paths?.contains($0.path) ?? true }
        let start = cursor?.index ?? 0
        guard (0...pairs.count).contains(start) else { throw GitBaselineError.refused("The files changed. Try again.") }
        let candidates = pairs[start...].filter { $0.regular && WorktreeChanges.isSafe($0.path) }
        let hashes = Set(candidates.flatMap(\.hashes).filter { !$0.allSatisfy { $0 == "0" } })
        let sizes = try await blobSizes(hashes, in: checkout, git: git)
        var fileCount = cursor?.files ?? 0
        var total = cursor?.bytes ?? 0
        var batch = 0
        var blobs: [String: Data] = [:]
        for index in start..<pairs.count {
            let pair = pairs[index]
            func omit(_ reason: WorktreeChanges.Omission.Reason) { result.omitted.append(.init(path: pair.path, reason: reason)) }
            guard WorktreeChanges.isSafe(pair.path) else { omit(.path); continue }
            guard pair.regular else { omit(.link); continue }
            let counts = pair.hashes.map { sizes[$0] ?? 0 }
            let bytes = counts.reduce(0, +)
            guard counts.allSatisfy({ $0 <= WorktreeChanges.maxFileBytes }) else { omit(.tooLarge); continue }
            guard fileCount < WorktreeChanges.maxFiles, total + bytes <= WorktreeChanges.maxTotalBytes else { omit(.overLimit); continue }
            let sent = omitsBefore ? counts[1] : bytes
            if batch > 0, batch + sent > WorktreeChanges.maxBatchBytes {
                result.next = .init(revision: try CommitID(tree), index: index, files: fileCount, bytes: total)
                break
            }
            var versions: [Data?] = []
            var problem: WorktreeChanges.Omission.Reason?
            for hash in pair.hashes {
                if hash.allSatisfy({ $0 == "0" }) { versions.append(nil); continue }
                if blobs[hash] == nil {
                    blobs = try await readBlobs(pairs[index...], sizes: sizes, in: checkout, git: git)
                }
                guard let data = blobs[hash] else { throw GitBaselineError.refused("Incomplete Git batch response.") }
                if isLFSPointer(data) { problem = .lfs; break }
                guard !data.contains(0), String(data: data, encoding: .utf8) != nil else { problem = .binary; break }
                versions.append(data)
            }
            if let problem { omit(problem); continue }
            fileCount += 1
            total += bytes
            batch += sent
            result.files[pair.path] = .init(before: omitsBefore ? nil : versions[0], after: versions[1],
                                            beforeExecutable: pair.modes[0] == "100755", afterExecutable: pair.modes[1] == "100755",
                                            beforeHash: omitsBefore && versions[0] != nil ? pair.hashes[0] : nil)
        }
        return result
    }

    /// Check sizes before asking Git for contents so oversized blobs never enter the batch.
    static func blobSizes(_ hashes: Set<String>, in checkout: String, git: GitRunner) async throws -> [String: Int] {
        guard !hashes.isEmpty else { return [:] }
        let query = Data((hashes.joined(separator: "\n") + "\n").utf8)
        let info = try await git.text(["cat-file", "--batch-check"], in: checkout, stdin: query)
        var sizes: [String: Int] = [:]
        for line in info.split(separator: "\n") {
            let fields = line.split(separator: " ")
            guard fields.count == 3, fields[1] == "blob", let size = Int(fields[2]), size >= 0 else {
                throw GitBaselineError.refused("Couldn’t check Git blob sizes.")
            }
            sizes[String(fields[0])] = size
        }
        return sizes
    }

    /// Bound each read even when many binary files are rejected after inspection.
    private static func readBlobs(_ pairs: ArraySlice<FilePair>, sizes: [String: Int],
                                  in checkout: String, git: GitRunner) async throws -> [String: Data] {
        var hashes = Set<String>()
        var bytes = 0
        for pair in pairs {
            for hash in pair.hashes {
                if let size = sizes[hash], size <= WorktreeChanges.maxFileBytes, hashes.insert(hash).inserted { bytes += size }
            }
            if bytes >= WorktreeChanges.maxBatchBytes || hashes.count >= 1000 { break }
        }
        let query = Data((hashes.joined(separator: "\n") + "\n").utf8)
        let output = try await git.data(["cat-file", "--batch"], in: checkout, stdin: query)
        var offset = output.startIndex
        var blobs: [String: Data] = [:]
        let invalid = GitBaselineError.refused("Incomplete Git batch response.")
        for hash in hashes {
            guard let count = sizes[hash] else { throw invalid }
            let header = "\(hash) blob \(count)\n".utf8
            guard output[offset...].starts(with: header) else { throw invalid }
            offset += header.count
            guard count < output.endIndex - offset, output[offset + count] == 10 else { throw invalid }
            blobs[hash] = output.subdata(in: offset..<(offset + count))
            offset += count + 1
        }
        return blobs
    }
}
