#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif
import Foundation

/// `pre-server bridge`: what SSH runs. It copies standard input and output to the owner socket
/// and starts the owner if none is listening. Closing it leaves the owner and its runs alive.
public enum ServerBridge {
    /// Connect to a verified owner socket, starting `serve` from `executable` when none answers.
    public static func connect(runtime: RuntimeDirectory, starting executable: String?,
                               timeout: TimeInterval = 5) throws -> Int32 {
        do { return try connectVerified(runtime) } catch let error as RuntimeDirectoryError {
            guard case .system(_, let code) = error, code == ENOENT || code == ECONNREFUSED,
                  executable != nil else { throw error }
        }
        try spawnOwner(executable!, runtime: runtime)
        let deadline = Date().addingTimeInterval(timeout)
        while true {
            do { return try connectVerified(runtime) } catch {
                if Date() >= deadline { throw error }
                usleep(50_000)
            }
        }
    }

    /// The socket must be ours, and so must the process that accepted it.
    private static func connectVerified(_ runtime: RuntimeDirectory) throws -> Int32 {
        try runtime.verifySocket()
        let fd = try UnixSocket.connected(to: runtime.socketPath)
        guard UnixSocket.peerUID(fd) == getuid() else {
            close(fd)
            throw RuntimeDirectoryError.unsafe(runtime.socketPath, reason: "owner runs as another account")
        }
        return fd
    }

    /// Copy until the owner closes the connection. End of standard input half-closes the socket
    /// so the owner can flush its replies first.
    public static func pump(_ socket: Int32) -> Never {
        signal(SIGPIPE, SIG_IGN)
        Thread.detachNewThread {
            copy(from: STDIN_FILENO, to: socket)
            shutdown(socket, Int32(SHUT_WR))
        }
        copy(from: socket, to: STDOUT_FILENO)
        exit(0)
    }

    private static func copy(from source: Int32, to destination: Int32) {
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            let count = buffer.withUnsafeMutableBytes { read(source, $0.baseAddress, $0.count) }
            if count < 0, errno == EINTR { continue }
            guard count > 0, UnixSocket.writeAll(destination, Data(buffer[0..<count])) else { return }
        }
    }

    /// Start `serve` in its own session with no inherited descriptors besides /dev/null and the log.
    private static func spawnOwner(_ executable: String, runtime: RuntimeDirectory) throws {
        #if canImport(Darwin)
        var actions: posix_spawn_file_actions_t? = nil
        var attributes: posix_spawnattr_t? = nil
        #else
        var actions = posix_spawn_file_actions_t()
        var attributes = posix_spawnattr_t()
        #endif
        posix_spawn_file_actions_init(&actions)
        posix_spawnattr_init(&attributes)
        defer {
            posix_spawn_file_actions_destroy(&actions)
            posix_spawnattr_destroy(&attributes)
        }
        posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_addopen(&actions, STDOUT_FILENO, "/dev/null", O_WRONLY, 0)
        posix_spawn_file_actions_addopen(&actions, STDERR_FILENO, runtime.logPath,
                                         O_WRONLY | O_CREAT | O_APPEND | O_NOFOLLOW, 0o600)
        var flags = Int32(POSIX_SPAWN_SETSID)
        #if canImport(Darwin)
        flags |= Int32(POSIX_SPAWN_CLOEXEC_DEFAULT)
        #endif
        posix_spawnattr_setflags(&attributes, Int16(flags))
        let argv: [UnsafeMutablePointer<CChar>?] = [strdup(executable), strdup("serve"), nil]
        let environment: [UnsafeMutablePointer<CChar>?] = ProcessInfo.processInfo.environment
            .map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer { (argv + environment).forEach { free($0) } }
        var pid = pid_t()
        let result = posix_spawn(&pid, executable, &actions, &attributes, argv, environment)
        guard result == 0 else { throw RuntimeDirectoryError.system("spawn \(executable)", errno: result) }
    }
}
