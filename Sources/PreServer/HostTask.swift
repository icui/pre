#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif
import Dispatch
import Foundation
import PreExecution

/// Captures the host account's login-shell environment once per owner process so remote builds
/// find tools installed on the user's PATH (Swift, Cargo, Node, Go, Homebrew, ~/.local/bin)
/// on both macOS and Linux.
enum HostEnvironment {
    private static let startMarker = "__PRE_HOST_ENV_START__"
    private static let endMarker = "__PRE_HOST_ENV_END__"

    static func userShell() -> String {
        let account = getpwuid(getuid()).flatMap { $0.pointee.pw_shell }.map { String(cString: $0) } ?? ""
        return account.isEmpty ? "/bin/sh" : account
    }

    /// Synchronous capture with a short timeout; call off the main queue or once at startup.
    static func capture(home: String) -> [String: String] {
        captureLogin(home: home) ?? fallback(home: home, shell: userShell())
    }

    /// Nil when the login shell fails or takes too long.
    static func captureLogin(home: String) -> [String: String]? {
        let shell = userShell()
        guard let probed = probeLoginShell(shell: shell, home: home) else { return nil }
        // A login shell doesn’t set session variables such as USER or TMPDIR itself.
        var base = fallback(home: home, shell: shell).merging(probed) { $1 }
        for key in ["SSH_CLIENT", "SSH_CONNECTION", "SSH_TTY", "SSH_ORIGINAL_COMMAND", "SHLVL", "OLDPWD", "_"] {
            base[key] = nil
        }
        base["HOME"] = home
        base["SHELL"] = shell
        if base["LANG"]?.isEmpty ?? true { base["LANG"] = "en_US.UTF-8" }
        base["PATH"] = augmentedPath(base["PATH"], home: home)
        return base
    }

    static func fallback(home: String, shell: String) -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        for key in ["SSH_CLIENT", "SSH_CONNECTION", "SSH_TTY", "SSH_ORIGINAL_COMMAND", "SHLVL", "OLDPWD", "_"] {
            env[key] = nil
        }
        env["HOME"] = home
        env["SHELL"] = shell
        env["PATH"] = augmentedPath(env["PATH"], home: home)
        if env["LANG"]?.isEmpty ?? true { env["LANG"] = "en_US.UTF-8" }
        return env
    }

    private static func augmentedPath(_ current: String?, home: String) -> String {
        let existing = (current ?? "").split(separator: ":").map(String.init)
        let extras = [
            "/opt/homebrew/bin",
            "/usr/local/bin",
            home + "/.local/bin",
            home + "/.cargo/bin",
            "/usr/bin",
            "/bin",
            "/usr/sbin",
            "/sbin"
        ]
        var result: [String] = []
        var seen: Set<String> = []
        for dir in existing + extras where !dir.isEmpty && seen.insert(dir).inserted {
            result.append(dir)
        }
        return result.joined(separator: ":")
    }

    private static func probeLoginShell(shell: String, home: String) -> [String: String]? {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("pre-env-\(UUID().uuidString)").path
        guard mkdir(folder, 0o700) == 0 else { return nil }
        defer { try? FileManager.default.removeItem(atPath: folder) }
        let outPath = folder + "/out"
        let cmd = "printf '\(startMarker)'; /usr/bin/env -0; printf '\(endMarker)'"

        #if canImport(Darwin)
        var actions: posix_spawn_file_actions_t?
        var attributes: posix_spawnattr_t?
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
        posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_addopen(&actions, 1, outPath, O_WRONLY | O_CREAT | O_TRUNC, 0o600)
        posix_spawn_file_actions_addopen(&actions, 2, "/dev/null", O_WRONLY, 0)
        posix_spawnattr_setpgroup(&attributes, 0)
        var flags = Int32(POSIX_SPAWN_SETPGROUP)
        #if canImport(Darwin)
        flags |= Int32(POSIX_SPAWN_CLOEXEC_DEFAULT)
        #endif
        posix_spawnattr_setflags(&attributes, Int16(flags))

        let argv: [UnsafeMutablePointer<CChar>?] = [shell, "-l", "-c", cmd].map { strdup($0) } + [nil]
        let envMap = ["HOME": home, "SHELL": shell, "PATH": "/usr/bin:/bin:/usr/local/bin:/opt/homebrew/bin"]
        let envp: [UnsafeMutablePointer<CChar>?] = envMap.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer { (argv + envp).forEach { free($0) } }

        var pid = pid_t()
        guard posix_spawn(&pid, shell, &actions, &attributes, argv, envp) == 0 else { return nil }
        let deadline = Date().addingTimeInterval(3.0)
        var status: Int32 = 0
        while true {
            let waited = waitpid(pid, &status, WNOHANG)
            if waited == pid { break }
            if waited < 0 && errno != EINTR { return nil }
            if Date() >= deadline {
                kill(-pid, SIGKILL)
                _ = waitpid(pid, &status, 0)
                return nil
            }
            usleep(10_000)
        }
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: outPath)) else { return nil }
        let startBytes = Data(startMarker.utf8)
        let endBytes = Data(endMarker.utf8)
        guard let startRange = data.range(of: startBytes),
              let endRange = data.range(of: endBytes, in: startRange.upperBound..<data.endIndex) else { return nil }
        let payload = data[startRange.upperBound..<endRange.lowerBound]
        var parsed: [String: String] = [:]
        for entry in payload.split(separator: 0) {
            guard let eq = entry.firstIndex(of: UInt8(ascii: "=")) else { continue }
            let key = String(decoding: entry[entry.startIndex..<eq], as: UTF8.self)
            let value = String(decoding: entry[entry.index(after: eq)..<entry.endIndex], as: UTF8.self)
            if !key.isEmpty { parsed[key] = value }
        }
        return parsed.isEmpty ? nil : parsed
    }

    /// Resolve `command` against `environment["PATH"]` (or relative to `workingDirectory` when it
    /// contains `/`).
    static func resolveExecutable(_ command: String, in environment: [String: String], workingDirectory: String) -> String? {
        guard !command.isEmpty else { return nil }
        if command.contains("/") {
            let candidate: String
            if command.hasPrefix("/") {
                candidate = command
            } else {
                let base = workingDirectory.hasSuffix("/") ? String(workingDirectory.dropLast()) : workingDirectory
                candidate = base + "/" + command
            }
            return isExecutableFile(candidate) ? candidate : nil
        }
        let pathValue = environment["PATH"] ?? "/usr/bin:/bin"
        for dir in pathValue.split(separator: ":") where !dir.isEmpty {
            let base = dir.hasSuffix("/") ? String(dir.dropLast()) : String(dir)
            let candidate = base + "/" + command
            if isExecutableFile(candidate) { return candidate }
        }
        return nil
    }

    private static func isExecutableFile(_ path: String) -> Bool {
        var info = stat()
        guard stat(path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return false }
        return access(path, X_OK) == 0
    }
}

/// One noninteractive task running inside a verified managed worktree on macOS or Linux.
/// Runs in its own process group (`POSIX_SPAWN_SETPGROUP`) so cancellation terminates the entire
/// process tree cleanly. All callbacks run on the main queue, like `ServerOwner`.
@MainActor
final class HostTask {
    struct Failure: Error { let message: String }

    var onOutput: (ProcessStream, Data) -> Void = { _, _ in }
    var onExit: (ProcessOutcome) -> Void = { _ in }

    private let pid: pid_t
    private var stdoutFD: Int32
    private var stderrFD: Int32
    private var stdoutSource: DispatchSourceRead?
    private var stderrSource: DispatchSourceRead?
    private var stdoutDone = false
    private var stderrDone = false
    private var exitStatus: Int32?
    private var cancelling = false
    private var finished = false
    private var pollTimer: DispatchSourceTimer?
    private final class GroupEscalation { var groupGone = false }
    private let escalation = GroupEscalation()
    #if canImport(Darwin)
    private var processSource: DispatchSourceProcess?
    #endif

    init(spec: RemoteTaskSpec, worktreePath: String, home: String,
         baseEnvironment: [String: String], lease: WorktreeLease) throws {
        let workingDirectory = try Self.resolveWorkingDirectory(spec.cwd, in: worktreePath)
        var environment = baseEnvironment
        environment.merge(spec.env) { $1 }
        environment["PWD"] = workingDirectory

        let executable: String
        let argv: [String]
        if spec.shell {
            let shell = environment["SHELL"].flatMap { $0.isEmpty ? nil : $0 } ?? HostEnvironment.userShell()
            executable = shell
            let fullCommand = spec.args.isEmpty
                ? spec.command
                : spec.command + " " + Self.shellQuote(spec.args)
            argv = [shell, "-c", fullCommand]
        } else {
            guard let resolved = HostEnvironment.resolveExecutable(spec.command, in: environment, workingDirectory: workingDirectory) else {
                throw Failure(message: "Executable not found: \(spec.command)")
            }
            executable = resolved
            argv = [resolved] + spec.args
        }

        var outPipe: [Int32] = [-1, -1]
        var errPipe: [Int32] = [-1, -1]
        guard pipe(&outPipe) == 0 else { throw Self.sysFailure("Couldn’t create stdout pipe") }
        guard pipe(&errPipe) == 0 else {
            close(outPipe[0]); close(outPipe[1])
            throw Self.sysFailure("Couldn’t create stderr pipe")
        }
        for fd in [outPipe[0], outPipe[1], errPipe[0], errPipe[1]] {
            _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        }

        let spawned: pid_t
        do {
            spawned = try Self.spawn(executable: executable, argv: argv, workingDirectory: workingDirectory,
                                     environment: environment, stdoutFD: outPipe[1], stderrFD: errPipe[1], lease: lease)
        } catch {
            close(outPipe[0]); close(outPipe[1])
            close(errPipe[0]); close(errPipe[1])
            throw error
        }
        close(outPipe[1])
        close(errPipe[1])

        self.pid = spawned
        self.stdoutFD = outPipe[0]
        self.stderrFD = errPipe[0]
        _ = fcntl(stdoutFD, F_SETFL, fcntl(stdoutFD, F_GETFL) | O_NONBLOCK)
        _ = fcntl(stderrFD, F_SETFL, fcntl(stderrFD, F_GETFL) | O_NONBLOCK)

        stdoutSource = makeReader(fd: stdoutFD, stream: .stdout)
        stderrSource = makeReader(fd: stderrFD, stream: .stderr)
        startExitMonitor()
    }

    /// POSIX single-quoting matching `TerminalLaunch.quote`, so `shell: true` tasks with `args`
    /// run the exact command shown in approval.
    private static func shellQuote(_ args: [String]) -> String {
        args.map { arg in
            if !arg.isEmpty && arg.unicodeScalars.allSatisfy({
                CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "._-/:@+,=")).contains($0)
            }) {
                return arg
            }
            return "'" + arg.replacingOccurrences(of: "'", with: "'\\''") + "'"
        }.joined(separator: " ")
    }

    /// Resolve an optional relative `cwd` inside `worktreePath`, refusing paths that escape it.
    static func resolveWorkingDirectory(_ cwd: String?, in worktreePath: String) throws -> String {
        guard let root = WorktreeFiles.canonical(worktreePath) else {
            throw Failure(message: "Worktree directory not found.")
        }
        guard let raw = cwd?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return root
        }
        guard !raw.hasPrefix("/") else {
            throw Failure(message: "Task working directory must be relative to the workspace.")
        }
        let safe = try RelativePath(raw).value
        let target = root + "/" + safe
        guard let resolved = WorktreeFiles.canonical(target),
              resolved == root || resolved.hasPrefix(root + "/"),
              WorktreeFiles.isDirectory(resolved) else {
            throw Failure(message: "Working directory not found inside worktree: \(raw)")
        }
        return resolved
    }

    private static func spawn(executable: String, argv: [String], workingDirectory: String,
                              environment: [String: String], stdoutFD: Int32, stderrFD: Int32,
                              lease: WorktreeLease) throws -> pid_t {
        #if canImport(Darwin)
        var actions: posix_spawn_file_actions_t?
        var attributes: posix_spawnattr_t?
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
        posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_adddup2(&actions, stdoutFD, 1)
        posix_spawn_file_actions_adddup2(&actions, stderrFD, 2)
        posix_spawn_file_actions_adddup2(&actions, lease.fileDescriptor, 3)
        #if canImport(Darwin)
        posix_spawn_file_actions_addchdir(&actions, workingDirectory)
        #else
        posix_spawn_file_actions_addchdir_np(&actions, workingDirectory)
        #endif

        var none = sigset_t(), all = sigset_t()
        sigemptyset(&none)
        sigfillset(&all)
        posix_spawnattr_setsigmask(&attributes, &none)
        posix_spawnattr_setsigdefault(&attributes, &all)
        posix_spawnattr_setpgroup(&attributes, 0)
        var flags = Int32(POSIX_SPAWN_SETPGROUP) | Int32(POSIX_SPAWN_SETSIGMASK) | Int32(POSIX_SPAWN_SETSIGDEF)
        #if canImport(Darwin)
        flags |= Int32(POSIX_SPAWN_CLOEXEC_DEFAULT)
        #endif
        posix_spawnattr_setflags(&attributes, Int16(flags))

        let cArgs: [UnsafeMutablePointer<CChar>?] = argv.map { strdup($0) } + [nil]
        let cEnv: [UnsafeMutablePointer<CChar>?] = environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer { (cArgs + cEnv).forEach { free($0) } }

        var pid = pid_t()
        let result = posix_spawn(&pid, executable, &actions, &attributes, cArgs, cEnv)
        guard result == 0 else {
            throw Failure(message: "Couldn’t start \(executable): \(String(cString: strerror(result)))")
        }
        return pid
    }

    private func makeReader(fd: Int32, stream: ProcessStream) -> DispatchSourceRead {
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.readChunk(fd: fd, stream: stream) }
        }
        source.resume()
        return source
    }

    private func readChunk(fd: Int32, stream: ProcessStream) {
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        let n = Self.systemRead(fd, &buffer, buffer.count)
        if n > 0 {
            onOutput(stream, Data(buffer[0..<n]))
        } else if n == 0 {
            closeStream(stream)
        } else if errno != EAGAIN && errno != EINTR {
            closeStream(stream)
        }
    }

    private func closeStream(_ stream: ProcessStream) {
        switch stream {
        case .stdout:
            guard !stdoutDone else { return }
            stdoutDone = true
            stdoutSource?.cancel()
            stdoutSource = nil
            if stdoutFD >= 0 { close(stdoutFD); stdoutFD = -1 }
        case .stderr:
            guard !stderrDone else { return }
            stderrDone = true
            stderrSource?.cancel()
            stderrSource = nil
            if stderrFD >= 0 { close(stderrFD); stderrFD = -1 }
        }
        reap()
        finishIfReady()
    }

    private func startExitMonitor() {
        #if canImport(Darwin)
        let source = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                self?.reap()
                if self?.exitStatus == nil { self?.startPollTimer(intervalMs: 10) }
            }
        }
        source.resume()
        processSource = source
        #else
        startPollTimer(intervalMs: 25)
        #endif
    }

    private func startPollTimer(intervalMs: Int) {
        guard pollTimer == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + .milliseconds(intervalMs), repeating: .milliseconds(intervalMs), leeway: .milliseconds(5))
        timer.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.reap() }
        }
        timer.resume()
        pollTimer = timer
    }

    private func drainPipe(_ stream: ProcessStream) {
        let fd = stream == .stdout ? stdoutFD : stderrFD
        guard fd >= 0 else { return }
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        for _ in 0..<64 {
            let n = Self.systemRead(fd, &buffer, buffer.count)
            if n > 0 {
                onOutput(stream, Data(buffer[0..<n]))
                continue
            }
            if n < 0 && errno == EINTR { continue }
            if n == 0 || (n < 0 && errno != EAGAIN) {
                closeStream(stream)
            }
            break
        }
    }

    private func reap() {
        guard exitStatus == nil else { return }
        var status: Int32 = 0
        let result = waitpid(pid, &status, WNOHANG)
        if result == pid || (result < 0 && errno == ECHILD) {
            exitStatus = result == pid ? status : 0
            pollTimer?.cancel()
            pollTimer = nil
            #if canImport(Darwin)
            processSource?.cancel()
            processSource = nil
            #endif
            // Drain both pipes now: on Linux, a pipe that closes with zero bytes written
            // (e.g. silent stderr) may not re-trigger DispatchSourceRead after exit.
            drainPipe(.stdout)
            drainPipe(.stderr)
            finishIfReady()
        }
    }

    /// Cancel the entire process group: `SIGTERM`, then `SIGKILL` after 2 s if any child survives.
    /// The escalation timer does not depend on `self` staying alive, so stubborn children that
    /// ignore `SIGTERM` are still killed even if the parent exits early and `ServerOwner` releases `HostTask`.
    func cancel() {
        guard !finished, !cancelling else { return }
        cancelling = true
        let pgid = self.pid
        let guardBox = self.escalation
        _ = kill(-pgid, SIGTERM)
        DispatchQueue.main.asyncAfter(deadline: .now() + .seconds(2)) {
            guard !guardBox.groupGone else { return }
            if kill(-pgid, 0) == 0 || errno != ESRCH {
                _ = kill(-pgid, SIGKILL)
            }
            guardBox.groupGone = true
        }
        startPollTimer(intervalMs: 20)
    }

    private func finishIfReady() {
        guard !finished, stdoutDone, stderrDone, let status = exitStatus else { return }
        finished = true
        // Only disarm escalation when the entire process group is already gone.
        if !cancelling || (kill(-pid, 0) != 0 && errno == ESRCH) {
            escalation.groupGone = true
        }
        let outcome: ProcessOutcome
        if cancelling {
            outcome = .cancelled
        } else if (status & 0x7f) == 0 {
            outcome = .exited((status >> 8) & 0xff)
        } else {
            outcome = .signaled(status & 0x7f)
        }
        onExit(outcome)
    }

    private static func systemRead(_ fd: Int32, _ buffer: UnsafeMutableRawPointer, _ count: Int) -> Int {
        #if canImport(Darwin)
        Darwin.read(fd, buffer, count)
        #elseif canImport(Glibc)
        Glibc.read(fd, buffer, count)
        #else
        Musl.read(fd, buffer, count)
        #endif
    }

    private static func sysFailure(_ what: String, _ code: Int32 = errno) -> Failure {
        Failure(message: "\(what): \(String(cString: strerror(code)))")
    }
}
