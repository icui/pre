#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

/// POSIX calls whose names clash with methods where they're used, under one name on every platform.
enum Sys {
    static func close(_ fd: Int32) { _ = systemClose(fd) }
    static func read(_ fd: Int32, _ buffer: UnsafeMutableRawPointer, _ count: Int) -> Int { systemRead(fd, buffer, count) }
    static func write(_ fd: Int32, _ buffer: UnsafeRawPointer, _ count: Int) -> Int { systemWrite(fd, buffer, count) }
    static func kill(_ pid: pid_t, _ signal: Int32) -> Int32 { systemKill(pid, signal) }
    static func waitpid(_ pid: pid_t, _ status: UnsafeMutablePointer<Int32>, _ options: Int32) -> pid_t {
        systemWaitpid(pid, status, options)
    }

    /// A pipe no child inherits by accident. Linux opens it close-on-exec in one step, because
    /// another thread may spawn between two calls and a leaked write end never reports end of file.
    static func pipe() -> (readFD: Int32, writeFD: Int32)? {
        var fds: [Int32] = [-1, -1]
        #if canImport(Darwin)
        guard Darwin.pipe(&fds) == 0 else { return nil }
        _ = fcntl(fds[0], F_SETFD, FD_CLOEXEC)
        _ = fcntl(fds[1], F_SETFD, FD_CLOEXEC)
        #else
        guard pipe2(&fds, O_CLOEXEC) == 0 else { return nil }
        #endif
        return (fds[0], fds[1])
    }
}

private func systemClose(_ fd: Int32) -> Int32 { close(fd) }
private func systemRead(_ fd: Int32, _ buffer: UnsafeMutableRawPointer, _ count: Int) -> Int { read(fd, buffer, count) }
private func systemWrite(_ fd: Int32, _ buffer: UnsafeRawPointer, _ count: Int) -> Int { write(fd, buffer, count) }
private func systemKill(_ pid: pid_t, _ signal: Int32) -> Int32 { kill(pid, signal) }
private func systemWaitpid(_ pid: pid_t, _ status: UnsafeMutablePointer<Int32>, _ options: Int32) -> pid_t {
    waitpid(pid, status, options)
}
