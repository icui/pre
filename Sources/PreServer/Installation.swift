#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif
import Foundation
import PreCore

/// Where this `pre-server` runs from. A deployed copy lives at
/// `<home>/.pre/server/versions/<release>/pre-server` (see `ServerBootstrap`); its folder name is
/// its release. `serve`, `bridge` and `mcp` all run from that one copy, never from a project.
public enum Installation {
    /// The release of a copy run from anywhere else (a build folder, a test).
    public static let unpackaged = "unpackaged"

    /// This process's executable with every link resolved.
    public static func executable() throws -> String {
        guard let path = Bundle.main.executablePath, let resolved = realpath(path, nil) else {
            throw RuntimeDirectoryError.system("locate own executable", errno: errno)
        }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    /// The release of `executable`. Inside the account's versions folder the folder and file must
    /// be real, owned by the account and unwritable by others, or this throws.
    public static func release(executable: String, home: String, uid: uid_t = getuid()) throws -> String {
        let base = resolved(home) + "/" + ServerBootstrap.versionsPath + "/"
        guard executable.hasPrefix(base) else { return unpackaged }
        let parts = executable.dropFirst(base.count).split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2, parts[1] == "pre-server", !parts[0].isEmpty, !parts[0].hasPrefix(".") else {
            throw RuntimeDirectoryError.unsafe(executable, reason: "not an installed server")
        }
        let release = String(parts[0])
        try RuntimeDirectory.ensurePrivate(base: resolved(home), components: [".pre", "server", "versions", release],
                                           uid: uid, verifyBase: true)
        var info = stat()
        guard lstat(executable, &info) == 0 else { throw RuntimeDirectoryError.system("stat \(executable)", errno: errno) }
        guard info.st_mode & S_IFMT == S_IFREG, info.st_uid == uid, info.st_mode & 0o022 == 0 else {
            throw RuntimeDirectoryError.unsafe(executable, reason: "not a private file of this account")
        }
        return release
    }

    /// A fixed path to the current release for people using the host's own shell
    /// (`~/.pre/server/pre-server worktrees`). Replaces only a link, never a file.
    public static func linkCurrent(home: String, executable: String, release: String) {
        guard release != unpackaged else { return }
        let link = resolved(home) + "/.pre/server/pre-server"
        var info = stat()
        if lstat(link, &info) == 0, info.st_mode & S_IFMT != S_IFLNK { return }
        let temporary = link + ".tmp-\(getpid())"
        unlink(temporary)
        guard symlink("versions/\(release)/pre-server", temporary) == 0 else { return }
        if rename(temporary, link) != 0 { unlink(temporary) }
    }

    /// Remove other releases' folders no client has connected through for a week (each connect
    /// touches the folder). Called by a fresh owner, which holds the owner lock, so no other
    /// release is serving.
    public static func pruneOtherReleases(home: String, keeping release: String, olderThan age: TimeInterval = 7 * 86_400) {
        guard release != unpackaged else { return }
        let folder = resolved(home) + "/" + ServerBootstrap.versionsPath
        let manager = FileManager.default
        guard let names = try? manager.contentsOfDirectory(atPath: folder) else { return }
        for name in names where name != release && !name.hasPrefix(".") {
            let path = folder + "/" + name
            var info = stat()
            guard lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else { continue }
            #if canImport(Darwin)
            let modified = TimeInterval(info.st_mtimespec.tv_sec)
            #else
            let modified = TimeInterval(info.st_mtim.tv_sec)
            #endif
            if Date().timeIntervalSince1970 - modified > age { try? manager.removeItem(atPath: path) }
        }
    }

    private static func resolved(_ path: String) -> String {
        guard let pointer = realpath(path, nil) else { return path }
        defer { free(pointer) }
        return String(cString: pointer)
    }
}
