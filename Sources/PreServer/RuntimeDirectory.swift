#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif
import Foundation

public enum RuntimeDirectoryError: Error, Equatable, CustomStringConvertible {
    case noAccountHome
    case notAbsolute(String)
    case unsafe(String, reason: String)
    case system(String, errno: Int32)

    public var description: String {
        switch self {
        case .noAccountHome: "no home directory for the current account"
        case .notAbsolute(let path): "\(path) is not an absolute path"
        case .unsafe(let path, let reason): "refusing \(path): \(reason)"
        case .system(let call, let code): "\(call) failed: \(String(cString: strerror(code)))"
        }
    }
}

/// Where the owner keeps its lock and socket. Every path is derived from the account, never
/// from the working directory, environment or arguments, so a repository can't redirect it.
public struct RuntimeDirectory: Sendable, Equatable {
    public let path: String
    public var socketPath: String { path + "/server.sock" }
    public var lockPath: String { path + "/server.lock" }
    public var logPath: String { path + "/server.log" }

    /// `sun_path` holds this many bytes before the terminating NUL (103 on macOS, 107 on Linux).
    public static let maxSocketPathLength = MemoryLayout.size(ofValue: sockaddr_un().sun_path) - 1

    /// The authenticated account's home from the password database, not `$HOME`.
    public static func accountHome(uid: uid_t = getuid()) throws -> String {
        guard let entry = getpwuid(uid), let dir = entry.pointee.pw_dir else { throw RuntimeDirectoryError.noAccountHome }
        let home = String(cString: dir)
        guard home.hasPrefix("/") else { throw RuntimeDirectoryError.notAbsolute(home) }
        return home
    }

    /// Create or verify `<home>/.pre/server/runtime`. If its socket path would not fit `sun_path`,
    /// use a short private per-user directory instead, with the same checks.
    public static func prepare(home: String, uid: uid_t = getuid(), fallbackBase: String? = nil) throws -> RuntimeDirectory {
        guard home.hasPrefix("/") else { throw RuntimeDirectoryError.notAbsolute(home) }
        let trimmed = home.count > 1 && home.hasSuffix("/") ? String(home.dropLast()) : home
        let primary = RuntimeDirectory(path: trimmed + "/.pre/server/runtime")
        if primary.socketPath.utf8.count <= maxSocketPathLength {
            try ensurePrivate(base: trimmed, components: [".pre", "server", "runtime"], uid: uid, verifyBase: true)
            return primary
        }
        let (base, verifyBase) = try fallbackBase.map { ($0, true) } ?? defaultFallbackBase(uid: uid)
        let name = "pre-\(uid)-\(fnv1a(trimmed))"
        let trimmedBase = base.count > 1 && base.hasSuffix("/") ? String(base.dropLast()) : base
        let fallback = RuntimeDirectory(path: trimmedBase + "/" + name)
        guard fallback.socketPath.utf8.count <= maxSocketPathLength else {
            throw RuntimeDirectoryError.unsafe(fallback.socketPath, reason: "socket path is too long")
        }
        try ensurePrivate(base: trimmedBase, components: [name], uid: uid, verifyBase: verifyBase)
        return fallback
    }

    /// macOS: the account's private temporary directory. Linux: `/run/user/<uid>` when the
    /// account owns it, otherwise sticky `/tmp`, where only the created directory is trusted.
    private static func defaultFallbackBase(uid: uid_t) throws -> (String, Bool) {
        #if os(macOS)
        var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
        guard confstr(_CS_DARWIN_USER_TEMP_DIR, &buffer, buffer.count) > 0 else {
            throw RuntimeDirectoryError.system("confstr", errno: errno)
        }
        return (buffer.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }, true)
        #else
        let run = "/run/user/\(uid)"
        var info = stat()
        if stat(run, &info) == 0, info.st_uid == uid, info.st_mode & 0o077 == 0 { return (run, true) }
        return ("/tmp", false)
        #endif
    }

    /// Walk `components` below `base` with `O_NOFOLLOW`, creating each as 0700. Every created
    /// level must belong to `uid` and be unwritable by others; the last must be exactly private.
    private static func ensurePrivate(base: String, components: [String], uid: uid_t, verifyBase: Bool) throws {
        var fd = open(base, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard fd >= 0 else { throw RuntimeDirectoryError.system("open \(base)", errno: errno) }
        defer { close(fd) }
        if verifyBase { try verify(fd, path: base, uid: uid, isPrivate: false) }
        var path = base
        for (index, name) in components.enumerated() {
            path += "/" + name
            if mkdirat(fd, name, 0o700) != 0, errno != EEXIST {
                throw RuntimeDirectoryError.system("mkdir \(path)", errno: errno)
            }
            let next = openat(fd, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard next >= 0 else {
                let code = errno
                if code == ELOOP || code == ENOTDIR { throw RuntimeDirectoryError.unsafe(path, reason: "not a real directory") }
                throw RuntimeDirectoryError.system("open \(path)", errno: code)
            }
            close(fd)
            fd = next
            try verify(fd, path: path, uid: uid, isPrivate: index == components.count - 1)
        }
    }

    private static func verify(_ fd: Int32, path: String, uid: uid_t, isPrivate: Bool) throws {
        var info = stat()
        guard fstat(fd, &info) == 0 else { throw RuntimeDirectoryError.system("stat \(path)", errno: errno) }
        guard info.st_uid == uid else { throw RuntimeDirectoryError.unsafe(path, reason: "owned by uid \(info.st_uid)") }
        let forbidden: mode_t = isPrivate ? 0o077 : 0o022
        guard info.st_mode & forbidden == 0 else {
            throw RuntimeDirectoryError.unsafe(path, reason: String(format: "mode %o", info.st_mode & 0o777))
        }
    }

    /// Verify the socket entry before connecting: a socket owned by `uid`, not a link.
    public func verifySocket(uid: uid_t = getuid()) throws {
        var info = stat()
        guard lstat(socketPath, &info) == 0 else { throw RuntimeDirectoryError.system("stat \(socketPath)", errno: errno) }
        guard info.st_mode & S_IFMT == S_IFSOCK else { throw RuntimeDirectoryError.unsafe(socketPath, reason: "not a socket") }
        guard info.st_uid == uid else { throw RuntimeDirectoryError.unsafe(socketPath, reason: "owned by uid \(info.st_uid)") }
    }

    private static func fnv1a(_ text: String) -> String {
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in text.utf8 { hash = (hash ^ UInt64(byte)) &* 0x100000001b3 }
        return String(hash, radix: 16)
    }
}
