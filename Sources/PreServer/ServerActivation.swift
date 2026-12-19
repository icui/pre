#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif
import Foundation
import PreCore

/// What `bridge` and `mcp` do before carrying any client bytes: find or start an owner from their
/// own release, one activation per account at a time.
///
/// - Same release running: use it.
/// - Another release, idle: ask it to retire, wait for its lock, start this one.
/// - Another release, busy: leave it and report `busy`.
/// - No answer, an unknown reply, or a lock held by an owner that isn't listening: leave it and
///   report `uncertain`. Nothing here ever signals or kills an owner.
public enum ServerActivation {
    public static func activate(runtime: RuntimeDirectory, release: String, executable: String,
                                timeout: TimeInterval = 10) -> (ActivationReport, Int32?) {
        let deadline = Date().addingTimeInterval(timeout)
        let lock = open(runtime.path + "/activation.lock", O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard lock >= 0 else { return (.failed(reason: "cannot open the activation lock: \(String(cString: strerror(errno)))"), nil) }
        defer { close(lock) }
        while flock(lock, LOCK_EX | LOCK_NB) != 0 {
            guard errno == EWOULDBLOCK || errno == EINTR, Date() < deadline else {
                return (.uncertain(reason: "another connection is still starting Pre Server"), nil)
            }
            usleep(50_000)
        }
        var spawned = false
        while true {
            let fd: Int32
            do { fd = try ServerBridge.connectVerified(runtime) } catch let error as RuntimeDirectoryError {
                guard case .system(_, let code) = error, code == ENOENT || code == ECONNREFUSED else {
                    return (.failed(reason: error.description), nil)
                }
                if Date() >= deadline {
                    return (.uncertain(reason: spawned ? "the new server did not start listening" : "a server holds the lock but isn't listening"), nil)
                }
                // Start one only when nobody holds the owner lock; otherwise one is starting or stuck.
                if !spawned, !ownerLockHeld(runtime) {
                    do { try ServerBridge.spawnOwner(executable, runtime: runtime) } catch {
                        return (.failed(reason: String(describing: error)), nil)
                    }
                    spawned = true
                }
                usleep(50_000)
                continue
            } catch {
                return (.failed(reason: String(describing: error)), nil)
            }
            guard case .status(let owner)? = request(.status, on: fd, deadline: deadline) else {
                close(fd)
                return (.uncertain(reason: "the running server did not report its release"), nil)
            }
            if owner.release == release { return (.ready(owner: owner), fd) }
            guard !spawned else {
                close(fd)
                return (.uncertain(reason: "a server from \(owner.release) answered instead of the one just started"), nil)
            }
            if owner.isBusy {
                close(fd)
                return (.busy(owner: owner, requested: release), nil)
            }
            let answer = request(.retire, on: fd, deadline: deadline)
            close(fd)
            switch answer {
            case .retiring?:
                while ownerLockHeld(runtime) {
                    guard Date() < deadline else { return (.uncertain(reason: "the previous server did not exit"), nil) }
                    usleep(50_000)
                }
            case .status(let busy)? where busy.isBusy:
                return (.busy(owner: busy, requested: release), nil)
            default:
                return (.uncertain(reason: "the previous server did not agree to retire"), nil)
            }
        }
    }

    /// Whether some process holds `server.lock` (an owner, live or starting).
    static func ownerLockHeld(_ runtime: RuntimeDirectory) -> Bool {
        let fd = open(runtime.lockPath, O_RDWR | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { return errno != ENOENT }
        defer { close(fd) }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { return true }
        flock(fd, LOCK_UN)
        return false
    }

    /// One bootstrap request and its reply, read a byte at a time so nothing past the reply line
    /// is consumed before the socket is handed to the bridge.
    static func request(_ op: ServerRequest.Operation, on fd: Int32, deadline: Date) -> ServerMessage.Reply? {
        guard let line = try? LineCodec.encode(ServerRequest(id: 0, op: op)), UnixSocket.writeAll(fd, line) else { return nil }
        var reply = Data()
        var byte: UInt8 = 0
        while reply.count < 64 * 1024 {
            var poller = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let remaining = Int32(max(0, deadline.timeIntervalSinceNow) * 1000)
            let ready = poll(&poller, 1, remaining)
            if ready < 0, errno == EINTR { continue }
            guard ready > 0 else { return nil }
            let count = read(fd, &byte, 1)
            if count < 0, errno == EINTR { continue }
            guard count == 1 else { return nil }
            if byte == 0x0A {
                guard case .reply(0, let answer)? = try? JSONDecoder().decode(ServerMessage.self, from: reply) else { return nil }
                return answer
            }
            reply.append(byte)
        }
        return nil
    }
}
