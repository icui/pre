#if os(macOS)
import Foundation
import PreExecution

/// A private tree for the lifetime of a direct comparison. RunReview owns the
/// actual versions once captured, so it never has to reread a moving checkout.
public final class DirectComparison: Sendable {
    private let root: URL
    private let tree: String?
    private let ref: String
    private let snapshot: RunSnapshot?

    private init(root: URL, tree: String?, ref: String, snapshot: RunSnapshot?) {
        self.root = root
        self.tree = tree
        self.ref = ref
        self.snapshot = snapshot
    }

    private static func capture(_ root: URL) async throws -> String {
        try await GitBaselines.workingTree(at: root.path, head: GitSnapshot.head(root), untracked: .all, git: GitSnapshot.runner)
    }

    // Closing the app can end the main loop before deinit's asynchronous cleanup.
    // Keep only our own refs here, including those still being released.
    @MainActor private static var pinned: [String: (root: URL, tree: String)] = [:]

    @MainActor public static var hasPins: Bool { !pinned.isEmpty }

    @MainActor private static func release(_ ref: String) async {
        guard let pin = pinned[ref] else { return }
        if (try? await GitSnapshot.git(["update-ref", "-d", ref, pin.tree], in: pin.root)) != nil {
            pinned[ref] = nil
        }
    }

    @MainActor public static func releaseForQuit() async {
        for ref in Array(pinned.keys) { await release(ref) }
    }

    public static func begin(root: URL) async -> DirectComparison {
        let ref = "refs/pre/direct/\(UUID())"
        if WorktreeFiles.exists(root.appendingPathComponent(".git").path),
           let tree = try? await capture(root),
           // A gitlink tracks only a commit. Walk the workspace to see edits inside it.
           let modes = try? await GitSnapshot.gitData(["ls-tree", "-r", "-z", "--format=%(objectmode)", tree], in: root),
           !modes.split(separator: 0).contains(Data("160000".utf8)),
           (try? await GitSnapshot.git(["update-ref", ref, tree], in: root)) != nil {
            await MainActor.run { pinned[ref] = (root, tree) }
            return DirectComparison(root: root, tree: tree, ref: ref, snapshot: nil)
        }
        return DirectComparison(root: root, tree: nil, ref: ref, snapshot: RunSnapshot.capture(root: root))
    }

    deinit {
        if tree != nil {
            let ref = ref
            Task { await Self.release(ref) }
        }
    }

    public func review(reported: Set<String> = []) async -> RunReview {
        if let snapshot {
            let end = RunSnapshot.capture(root: root, reusing: snapshot)
            let changes = snapshot.changes(to: end, reported: reported)
            return RunReview(afterMessageID: nil, changes: changes, isTruncated: end.isTruncated || snapshot.isTruncated)
        }
        guard let tree, let after = try? await Self.capture(root),
              let pairs = try? await GitBaselines.filePairs(from: tree, to: after, in: root.path, git: GitSnapshot.runner),
              let texts = try? await readBlobs(pairs)
        else { return RunReview(afterMessageID: nil, changes: [], changesUnavailable: true) }
        let changes = pairs.map { pair in
            func version(_ side: Int) -> RunFileChange.Content? {
                guard pair.modes[side] != "000000" else { return nil }
                guard pair.regular, pair.hashes[0] != pair.hashes[1], let text = texts[pair.hashes[side]] else { return .unavailable }
                return .text(text)
            }
            return RunFileChange(path: pair.path, kind: pair.modes[0] == "000000" ? .created : pair.modes[1] == "000000" ? .deleted : .modified,
                                 before: version(0), after: version(1), isReported: reported.contains(pair.path))
        }
        return RunReview(afterMessageID: nil, changes: changes)
    }

    /// Check sizes before requesting contents, so a large binary never fills the output buffer.
    /// Read each object once, splitting large turns into bounded batches.
    private func readBlobs(_ pairs: [GitBaselines.FilePair]) async throws -> [String: String] {
        let limits = RunSnapshotLimits.standard
        let files = pairs.filter { $0.regular && $0.hashes[0] != $0.hashes[1] }
        let hashes = Set(files.flatMap(\.hashes).filter { !$0.allSatisfy { $0 == "0" } })
        guard !hashes.isEmpty else { return [:] }
        let query = Data((hashes.joined(separator: "\n") + "\n").utf8)
        let info = try await GitSnapshot.git(["cat-file", "--batch-check"], in: root, stdin: query)
        var sizes: [String: Int] = [:]
        for line in info.split(separator: "\n") {
            let fields = line.split(separator: " ")
            if fields.count == 3, fields[1] == "blob", let size = Int(fields[2]), size <= limits.maxFileBytes {
                sizes[String(fields[0])] = size
            }
        }

        var remaining = [limits.maxTotalBytes, limits.maxTotalBytes]
        var batch: [String] = []
        var bytes = 0
        var texts: [String: String] = [:]
        for file in files {
            for (side, hash) in file.hashes.enumerated() {
                guard let size = sizes[hash], size <= remaining[side] else { continue }
                sizes.removeValue(forKey: hash)
                remaining[side] -= size
                batch.append(hash)
                bytes += size
                if bytes >= 8 << 20 {
                    try await readBatch(batch, into: &texts)
                    batch.removeAll(keepingCapacity: true)
                    bytes = 0
                }
            }
        }
        if !batch.isEmpty { try await readBatch(batch, into: &texts) }
        return texts
    }

    private func readBatch(_ hashes: [String], into texts: inout [String: String]) async throws {
        let query = Data((hashes.joined(separator: "\n") + "\n").utf8)
        let output = try await GitSnapshot.gitData(["cat-file", "--batch"], in: root, stdin: query)
        var offset = output.startIndex
        let invalid = GitSnapshot.Failure.git("Incomplete Git batch response.")
        for hash in hashes {
            guard let end = output[offset...].firstIndex(of: 10) else { throw invalid }
            let header = String(decoding: output[offset..<end], as: UTF8.self).split(separator: " ")
            offset = end + 1
            guard header.count == 3, header[0] == hash, header[1] == "blob",
                  let count = Int(header[2]), count >= 0, count < output.endIndex - offset,
                  output[offset + count] == 10 else { throw invalid }
            let data = output[offset..<(offset + count)]
            offset += count + 1
            if !data.contains(0), !GitBaselines.isLFSPointer(data) {
                texts[hash] = String(data: data, encoding: .utf8)
            }
        }
    }
}
#endif
