#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif
import Foundation
import PreExecution

/// Reads a file a person opened from their device.
enum HostFileReader {
    /// Up to `limit` bytes from `offset` of the regular file at `path`, following links. `name` is
    /// how the person knows it.
    static func read(_ path: String, name: String, offset: Int64 = 0,
                     limit: Int = ServerProtocol.maxFileRead) throws -> (data: Data, isTruncated: Bool, stamp: HostFileStamp) {
        func refuse(_ message: String) -> ServerFailure { .invalidRequest(message: message) }
        guard path.hasPrefix("/"), !path.utf8.contains(0) else { throw refuse("\(name) isn’t a full path.") }
        // Not blocking, so a named pipe can't hold this up before its kind is known.
        let fd = open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else {
            switch errno {
            case ENOENT, ENOTDIR: throw refuse("There’s no file at \(name) on the host.")
            case EACCES, EPERM: throw refuse("Your account on the host can’t read \(name).")
            default: throw refuse("Can’t read \(name): \(String(cString: strerror(errno)))")
            }
        }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0 else { throw refuse("Can’t read \(name): \(String(cString: strerror(errno)))") }
        guard info.st_mode & S_IFMT == S_IFREG else {
            throw refuse(info.st_mode & S_IFMT == S_IFDIR ? "\(name) is a folder." : "\(name) isn’t a regular file.")
        }
        guard offset >= 0, offset == 0 || lseek(fd, off_t(offset), SEEK_SET) >= 0 else { throw refuse("Can’t read \(name) from there.") }
        // Read until the end instead of trusting the size: a log may be growing, and files in /proc say 0.
        var data = Data(), chunk = [UInt8](repeating: 0, count: 64 * 1024)
        while data.count <= limit {
            #if canImport(Darwin)
            let count = Darwin.read(fd, &chunk, chunk.count)
            #elseif canImport(Glibc)
            let count = Glibc.read(fd, &chunk, chunk.count)
            #else
            let count = Musl.read(fd, &chunk, chunk.count)
            #endif
            if count < 0, errno == EINTR { continue }
            guard count >= 0 else { throw refuse("Can’t read \(name): \(String(cString: strerror(errno)))") }
            if count == 0 { break }
            data.append(contentsOf: chunk[0..<count])
        }
        // The first piece reports the file before reading and later ones after, so a change at any
        // point between them shows.
        if offset > 0 { _ = fstat(fd, &info) }
        return (Data(data.prefix(limit)), data.count > limit, stamp(info))
    }

    private static func stamp(_ info: stat) -> HostFileStamp {
        #if canImport(Darwin)
        let time = info.st_mtimespec
        #else
        let time = info.st_mtim
        #endif
        return HostFileStamp(size: Int64(info.st_size), inode: UInt64(info.st_ino),
                             modified: Int64(time.tv_sec) * 1_000_000_000 + Int64(time.tv_nsec))
    }
}
