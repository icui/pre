import Foundation
import PreCore
import PreExecution

/// Reads and writes one file in a worktree for a revert a person confirmed. Never follows a
/// symbolic link out of the worktree. A hard link's other names change with it, as with any edit in place.
enum HostFileReverter {
    static func read(_ path: String, in folder: String) throws -> HostRevertTarget {
        guard WorktreeChanges.isSafe(path) else { return .unavailable(reason: "Pre doesn’t change files there.") }
        // Each folder on the way, as far as they exist.
        var place = folder
        for name in path.components(separatedBy: "/").dropLast() {
            place += "/" + name
            guard WorktreeFiles.exists(place) else { return .missing }
            guard WorktreeFiles.isDirectory(place) else { return .unavailable(reason: "Its folder is now a link or a file.") }
        }
        let full = folder + "/" + path
        guard WorktreeFiles.exists(full) else { return .missing }
        guard WorktreeFiles.isRegular(full) else { return .unavailable(reason: "It’s now a link or a folder.") }
        let file = try HostFileReader.read(full, name: path)
        return file.isTruncated ? .unavailable(reason: "It’s now larger than 1 MB.") : .contents(file.data)
    }

    /// Overwrites in place, keeping the file's permissions.
    static func write(_ contents: Data?, to path: String, expecting expected: Data?, in folder: String) throws {
        guard try read(path, in: folder) == expected.map(HostRevertTarget.contents) ?? .missing else {
            throw ServerFailure.git(message: "It changed again before the revert, so nothing was written.")
        }
        let file = URL(fileURLWithPath: folder + "/" + path)
        do {
            if let contents {
                try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                try contents.write(to: file)
            } else if expected != nil {
                try FileManager.default.removeItem(at: file)
            }
        } catch { throw ServerFailure.git(message: error.localizedDescription) }
    }
}
