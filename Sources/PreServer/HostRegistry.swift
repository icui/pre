#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif
import Foundation
import PreExecution

/// `~/.pre/workspaces.json`: the account's registered host checkouts. Pre Server adds the
/// checkouts it makes for transferred projects (with the client's workspace identity);
/// `scripts/register-host-project.py` adds existing ones for Clone Repository. Each entry pins
/// the checkout's Git directory (`device:inode`), so a moved or replaced checkout stops matching.
///
///     {"projects": [{"path": "/home/me/Pre Workspaces/app", "git": "2049:131", "workspace": "<uuid>",
///                    "worktrees": ["/home/me/Pre Workspaces/app-worktrees/.pre"]}]}
///
/// The file is private (0600 in a 0700 `~/.pre`) and never part of a transfer.
struct HostRegistry: Codable, Equatable {
    struct Entry: Codable, Equatable {
        var path: String
        var git: String
        /// The client workspace this checkout holds, for checkouts Pre Server made.
        var workspace: UUID?
        /// Folder chosen on the host for this project's managed worktrees; beside the checkout when nil.
        var worktreeParent: String?
        /// Managed worktree folders this project has used, current first, so copies stay findable
        /// after the location or the checkout changes.
        var worktrees: [String]?
    }

    var projects: [Entry] = []

    static func url(home: String) -> URL { URL(fileURLWithPath: home + "/.pre/workspaces.json") }

    static func load(home: String) throws -> HostRegistry {
        let url = url(home: home)
        guard FileManager.default.fileExists(atPath: url.path) else { return HostRegistry() }
        try HostPaths.check(url.path, directory: false)
        return try JSONDecoder().decode(HostRegistry.self, from: Data(contentsOf: url))
    }

    func save(home: String, uid: uid_t) throws {
        try RuntimeDirectory.ensurePrivate(base: home, components: [".pre"], uid: uid, verifyBase: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try HostPaths.writePrivate(encoder.encode(self), to: Self.url(home: home).path)
    }

    /// The checkout registered for `workspace`, if any.
    func entry(for workspace: Identity<Workspace>) -> Entry? {
        projects.first { $0.workspace == workspace.value }
    }

    mutating func register(_ entry: Entry) {
        projects.removeAll { $0.path == entry.path || (entry.workspace != nil && $0.workspace == entry.workspace) }
        projects.append(entry)
        projects.sort { $0.path < $1.path }
    }
}

/// Checks for folders and files Pre Server reads or writes in the account's home.
enum HostPaths {
    static let refused = ServerFailure.git(message: "Use an accessible, account-owned checkout with a local branch. Check its path and registration.")

    /// A canonical, account-owned, accessible directory (or regular file). Returns its
    /// `device:inode` identity.
    @discardableResult
    static func check(_ path: String, directory: Bool = true) throws -> String {
        guard path.hasPrefix("/"), !path.utf8.contains(0), let canonical = realpath(path, nil) else { throw refused }
        defer { free(canonical) }
        var info = stat()
        guard String(cString: canonical) == path,
              lstat(path, &info) == 0, info.st_uid == getuid(),
              info.st_mode & S_IFMT == (directory ? S_IFDIR : S_IFREG),
              access(path, directory ? R_OK | X_OK : R_OK) == 0 else { throw refused }
        return "\(info.st_dev):\(info.st_ino)"
    }

    /// Whether anything (even a dangling link) is at `path`.
    static func exists(_ path: String) -> Bool {
        var info = stat()
        return lstat(path, &info) == 0
    }

    /// Write `data` to a 0600 file atomically, replacing only a regular file.
    static func writePrivate(_ data: Data, to path: String) throws {
        var info = stat()
        if lstat(path, &info) == 0, info.st_mode & S_IFMT != S_IFREG {
            throw RuntimeDirectoryError.unsafe(path, reason: "not a regular file")
        }
        let temporary = path + ".tmp-" + UUID().uuidString
        let fd = open(temporary, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw RuntimeDirectoryError.system("open \(temporary)", errno: errno) }
        let written = UnixSocket.writeAll(fd, data)
        close(fd)
        guard written, rename(temporary, path) == 0 else {
            let code = errno
            unlink(temporary)
            throw RuntimeDirectoryError.system("write \(path)", errno: code)
        }
    }
}
