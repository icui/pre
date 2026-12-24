#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif
import Foundation
import PreExecution

/// Checks for folders and files Pre Server reads or writes in the account's home.
enum HostPaths {
    static let refused = ServerFailure.git(message: "Use an accessible, account-owned checkout with a local branch. Check its path.")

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
