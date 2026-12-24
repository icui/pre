#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif
import Foundation
import PreCore

/// What `bridge` and `mcp` do before carrying any client bytes: find or start an owner that speaks
/// their protocol version, one activation per account at a time.
///
/// - Same release running: use it.
/// - Another release, idle: ask it to retire, wait for its lock, start this one.
/// - Another release, busy, same protocol version: use it, so its jobs stay reachable. It's
///   replaced once idle.
/// - Another protocol version, busy: leave it and report `busy`, unless the person confirmed
///   stopping everything on it (`stopping`). The owner checks that and ends its own runs.
/// - No answer, an unknown reply, or a lock held by an owner that isn't listening: leave it and
///   report `uncertain`. Nothing here ever signals or kills an owner.
public enum ServerActivation {
    public static func activate(runtime: RuntimeDirectory, release: String, executable: String,
                                protocolVersion: Int = ServerProtocol.version, stopping: OwnerStatus? = nil,
                                timeout: TimeInterval = 10) -> (ActivationReport, Int32?) {
        var deadline = Date().addingTimeInterval(timeout)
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
        var stopping = stopping
        var stopDeadline: Date?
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
                if owner.protocolVersion == protocolVersion { return (.ready(owner: owner), fd) }
                if let confirmed = stopping {
                    stopping = nil
                    let answer = request(.stopAll(confirmed: confirmed), on: fd, deadline: deadline)
                    close(fd)
                    switch answer {
                    case .ok?:
                        // Runs get 2 s to end before they're killed, then their results are captured.
                        stopDeadline = Date().addingTimeInterval(8)
                        deadline = Date().addingTimeInterval(8 + timeout)
                        continue
                    case .status(let current)?:
                        return (.busy(owner: current, requested: release), nil)
                    default:
                        return (.failed(reason: "the running server (\(owner.release)) didn't accept the request to stop its jobs"), nil)
                    }
                }
                close(fd)
                if let stopDeadline, Date() < stopDeadline {
                    usleep(100_000)
                    continue
                }
                return (.busy(owner: owner, requested: release), nil)
            }
            if stopDeadline != nil { deadline = Date().addingTimeInterval(timeout) }
            let answer = request(.retire, on: fd, deadline: deadline)
            close(fd)
            switch answer {
            case .retiring?:
                while ownerLockHeld(runtime) {
                    guard Date() < deadline else { return (.uncertain(reason: "the previous server did not exit"), nil) }
                    usleep(50_000)
                }
            case .status(let busy)? where busy.isBusy:
                // Work arrived in between: judge it again.
                if busy.protocolVersion == protocolVersion, Date() < deadline { continue }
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

    /// Forward a single MCP line over the helper’s private owner connection.
    public static func planRequest(token: UUID, line: String, on fd: Int32) -> Data? {
        guard case .planResult(let data)? = request(.planRequest(token: token, line: line), on: fd,
                                                    deadline: Date().addingTimeInterval(20)) else { return nil }
        return data
    }

    static func request(_ op: ServerRequest.Operation, on fd: Int32, deadline: Date) -> ServerMessage.Reply? {
        guard let line = try? LineCodec.encode(ServerRequest(id: 0, op: op)), UnixSocket.writeAll(fd, line) else { return nil }
        var reply = Data()
        // Never read ahead on a bootstrap socket that will be handed to the bridge.
        let isPlan: Bool
        if case .planRequest = op { isPlan = true } else { isPlan = false }
        var bytes = [UInt8](repeating: 0, count: isPlan ? 16384 : 1)
        while reply.count < (isPlan ? 4 * 1024 * 1024 : 64 * 1024) {
            var poller = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let remaining = Int32(max(0, deadline.timeIntervalSinceNow) * 1000)
            let ready = poll(&poller, 1, remaining)
            if ready < 0, errno == EINTR { continue }
            guard ready > 0 else { return nil }
            let count = read(fd, &bytes, bytes.count)
            if count < 0, errno == EINTR { continue }
            guard count > 0 else { return nil }
            reply.append(contentsOf: bytes.prefix(count))
            if reply.last == 0x0A {
                guard case .reply(0, let answer)? = try? JSONDecoder().decode(ServerMessage.self, from: reply) else { return nil }
                return answer
            }
        }
        return nil
    }
}
