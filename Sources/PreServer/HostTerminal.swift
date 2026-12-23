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

/// One login shell on a pseudo-terminal, held by the owner so it survives every client. All
/// calls and callbacks are on the main queue, like the owner itself.
@MainActor
final class HostTerminal {
    struct Failure: Error { let message: String }

    private(set) var state: TerminalState
    var onOutput: (Data) -> Void = { _ in }
    var onState: (TerminalState) -> Void = { _ in }
    var onExit: (ProcessOutcome) -> Void = { _ in }
    /// Set while output waits for a slow client. The shell then blocks on a full terminal.
    private(set) var pausedSince: ContinuousClock.Instant?

    private var master: Int32
    private let pid: pid_t
    private var reader: DispatchSourceRead?
    private var writer: DispatchSourceWrite?
    private var input = Data()
    private var timer: DispatchSourceTimer?
    private var reachedEnd = false
    private var finished = false
    /// Unread input beyond this is refused rather than held for a program that isn't reading.
    private static let maxInput = 4 * 1024 * 1024

    /// Start the account's login shell in `directory`. When `lease` is provided, it is a second
    /// hold on the worktree that the shell and everything started from it inherit, so the copy
    /// stays in use until the last of them exits, even if the owner dies.
    init(directory: String, worktree: String?, home: String, columns: Int, rows: Int, lease: WorktreeLease?) throws {
        let master = posix_openpt(O_RDWR | O_NOCTTY)
        guard master >= 0 else { throw Self.failure("Couldn’t open a terminal") }
        guard grantpt(master) == 0, unlockpt(master) == 0, let name = ptsname(master) else {
            let error = Self.failure("Couldn’t open a terminal")
            close(master)
            throw error
        }
        let device = String(cString: name)
        _ = fcntl(master, F_SETFD, FD_CLOEXEC)
        // Held open while the shell starts, so the size sticks and reads don't end early.
        let slave = open(device, O_RDWR | O_NOCTTY | O_CLOEXEC)
        guard slave >= 0 else {
            let error = Self.failure("Couldn’t open \(device)")
            close(master)
            throw error
        }
        defer { close(slave) }
        Self.setSize(slave, columns: columns, rows: rows)
        do {
            pid = try Self.spawnShell(device: device, slave: slave, directory: directory, worktree: worktree, home: home, lease: lease)
        } catch {
            close(master)
            throw error
        }
        self.master = master
        state = TerminalState(columns: columns, rows: rows, directory: directory)
        _ = fcntl(master, F_SETFL, fcntl(master, F_GETFL) | O_NONBLOCK)

        let reader = DispatchSource.makeReadSource(fileDescriptor: master, queue: .main)
        reader.setEventHandler { [weak self] in MainActor.assumeIsolated { _ = self?.readAvailable() } }
        reader.resume()
        self.reader = reader
        // Neither a job taking the foreground nor (on Linux) a child's exit has an event here.
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + 0.5, repeating: 0.5, leeway: .milliseconds(100))
        timer.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.tick() } }
        timer.resume()
        self.timer = timer
    }

    private static func failure(_ what: String, _ code: Int32 = errno) -> Failure {
        Failure(message: "\(what): \(String(cString: strerror(code)))")
    }

    // MARK: Launch

    private static func spawnShell(device: String, slave: Int32, directory: String, worktree: String?, home: String, lease: WorktreeLease?) throws -> pid_t {
        let account = getpwuid(getuid()).flatMap { $0.pointee.pw_shell }.map { String(cString: $0) } ?? ""
        let shell = account.isEmpty ? "/bin/sh" : account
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
        // Handed over open, so the terminal never looks closed before the shell opens it itself.
        for descriptor in 0...2 as ClosedRange<Int32> { posix_spawn_file_actions_adddup2(&actions, slave, descriptor) }
        if let lease { posix_spawn_file_actions_adddup2(&actions, lease.fileDescriptor, 3) }
        #if canImport(Darwin)
        posix_spawn_file_actions_addchdir(&actions, directory)
        #else
        posix_spawn_file_actions_addchdir_np(&actions, directory)
        #endif
        // Dispatch blocks signals and the owner ignores some; a shell needs the defaults.
        var none = sigset_t(), all = sigset_t()
        sigemptyset(&none)
        sigfillset(&all)
        posix_spawnattr_setsigmask(&attributes, &none)
        posix_spawnattr_setsigdefault(&attributes, &all)
        var flags = Int32(POSIX_SPAWN_SETSID) | Int32(POSIX_SPAWN_SETSIGMASK) | Int32(POSIX_SPAWN_SETSIGDEF)
        #if canImport(Darwin)
        flags |= Int32(POSIX_SPAWN_CLOEXEC_DEFAULT)
        #endif
        posix_spawnattr_setflags(&attributes, Int16(flags))

        var environment = ProcessInfo.processInfo.environment
        // They describe the SSH session that happened to start the owner.
        for key in ["SSH_CLIENT", "SSH_CONNECTION", "SSH_TTY", "SSH_ORIGINAL_COMMAND", "SHLVL", "OLDPWD", "_"] { environment[key] = nil }
        environment.merge(["HOME": home, "SHELL": shell, "PWD": directory, "TERM": "xterm-256color", "COLORTERM": "truecolor",
                           "TERM_PROGRAM": "Pre"]) { $1 }
        if let worktree { environment["PRE_WORKTREE"] = worktree }
        if environment["LANG"]?.isEmpty ?? true { environment["LANG"] = "en_US.UTF-8" }
        // The leader of a new session gets a controlling terminal, and with it job control and
        // Control-C, by opening one itself. On macOS a spawn file action's open doesn't count.
        let argv: [UnsafeMutablePointer<CChar>?] = ["sh", "-c", "exec 0<>\"$1\" 1>&0 2>&0; exec \"$2\" -l", "sh", device, shell]
            .map { strdup($0) } + [nil]
        let env: [UnsafeMutablePointer<CChar>?] = environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer { (argv + env).forEach { free($0) } }
        var pid = pid_t()
        let result = posix_spawn(&pid, "/bin/sh", &actions, &attributes, argv, env)
        guard result == 0 else { throw failure("Couldn’t start \(shell)", result) }
        return pid
    }

    @discardableResult
    private static func setSize(_ fd: Int32, columns: Int, rows: Int) -> Bool {
        var size = winsize(ws_row: UInt16(rows), ws_col: UInt16(columns), ws_xpixel: 0, ws_ypixel: 0)
        #if canImport(Darwin)
        return ioctl(fd, TIOCSWINSZ, &size) == 0
        #else
        return ioctl(fd, numericCast(TIOCSWINSZ), &size) == 0
        #endif
    }

    // MARK: Input, size and output

    /// False when the terminal ended or isn't taking input; nothing was sent then.
    func write(_ data: Data) -> Bool {
        guard !finished, input.count + data.count <= Self.maxInput else { return false }
        input.append(data)
        flushInput()
        return true
    }

    private func flushInput() {
        while !input.isEmpty {
            let count = input.withUnsafeBytes { Self.systemWrite(master, $0.baseAddress!, min($0.count, 64 * 1024)) }
            if count > 0 { input = Data(input.dropFirst(count)); continue }
            if count < 0, errno == EINTR { continue }
            if count < 0, errno == EAGAIN {
                guard writer == nil else { return }
                let writer = DispatchSource.makeWriteSource(fileDescriptor: master, queue: .main)
                writer.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.flushInput() } }
                writer.resume()
                self.writer = writer
                return
            }
            input = Data()
        }
        writer?.cancel()
        writer = nil
    }

    private static func systemWrite(_ fd: Int32, _ bytes: UnsafeRawPointer, _ count: Int) -> Int {
        #if canImport(Darwin)
        Darwin.write(fd, bytes, count)
        #elseif canImport(Glibc)
        Glibc.write(fd, bytes, count)
        #else
        Musl.write(fd, bytes, count)
        #endif
    }

    func resize(columns: Int, rows: Int) {
        guard !finished, Self.setSize(master, columns: columns, rows: rows) else { return }
        state.columns = columns
        state.rows = rows
    }

    func pause() {
        guard pausedSince == nil, let reader, !finished else { return }
        pausedSince = .now
        reader.suspend()
    }

    func unpause() {
        guard pausedSince != nil else { return }
        pausedSince = nil
        reader?.resume()
    }

    /// Everything readable now, up to 64 KB, as one chunk.
    @discardableResult
    private func readAvailable() -> Bool {
        guard !reachedEnd else { return false }
        var chunk = Data()
        var buffer = [UInt8](repeating: 0, count: 16 * 1024)
        while chunk.count < 64 * 1024 {
            let count = buffer.withUnsafeMutableBytes { read(master, $0.baseAddress, $0.count) }
            if count > 0 { chunk.append(contentsOf: buffer[0..<count]); continue }
            if count < 0, errno == EINTR { continue }
            // Linux reports EIO once nothing has the terminal open any more.
            if count == 0 || errno != EAGAIN { reachedEnd = true }
            break
        }
        if !chunk.isEmpty { onOutput(chunk) }
        if reachedEnd, !finished {
            unpause()
            reader?.cancel()
            reader = nil
            reap(attempt: 0)
        }
        return !chunk.isEmpty
    }

    // MARK: State and exit

    private func tick() {
        reapIfExited()
        guard !finished else { return }
        var next = state
        let group = tcgetpgrp(master)
        next.foreground = group > 0 && group != pid ? Self.processName(group) : nil
        if let directory = Self.workingDirectory(pid) { next.directory = directory }
        if next != state {
            state = next
            onState(next)
        }
    }

    /// The terminal closed: the shell is about to be reapable.
    private func reap(attempt: Int) {
        guard !finished else { return }
        reapIfExited()
        guard !finished, attempt < 50 else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.02) { [weak self] in self?.reap(attempt: attempt + 1) }
    }

    private func reapIfExited() {
        guard !finished else { return }
        var status: Int32 = 0
        let result = waitpid(pid, &status, WNOHANG)
        guard result == pid || (result < 0 && errno == ECHILD) else { return }
        // Set before draining: reaching the end of the output there would reap again and lose the status.
        finished = true
        // A background job may keep the terminal open; the session still ends with its shell.
        for _ in 0..<64 where readAvailable() {}
        let signal = status & 0x7f
        let outcome: ProcessOutcome = result != pid ? .exitStatusUnavailable("The shell’s exit status was lost.")
            : signal == 0 ? .exited((status >> 8) & 0xff) : .signaled(signal)
        timer?.cancel()
        writer?.cancel()
        unpause()
        reader?.cancel()
        (timer, writer, reader) = (nil, nil, nil)
        close(master)
        master = -1
        onExit(outcome)
    }

    /// Hang up the shell and its foreground job, as closing a terminal window does, then kill
    /// what's left. Other jobs the person detached on purpose keep running.
    func hangUp() {
        guard !finished else { return }
        // A paused terminal could keep the shell from ever finishing its last write.
        unpause()
        let group = tcgetpgrp(master)
        if group > 0, group != pid { kill(-group, SIGHUP); kill(-group, SIGCONT) }
        kill(-pid, SIGHUP)
        kill(-pid, SIGCONT)
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
            guard let self, !self.finished else { return }
            if group > 0, group != self.pid { kill(-group, SIGKILL) }
            kill(-self.pid, SIGKILL)
        }
    }

    private static func workingDirectory(_ pid: pid_t) -> String? {
        #if canImport(Darwin)
        var info = proc_vnodepathinfo()
        let size = Int32(MemoryLayout.size(ofValue: info))
        guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size) == size else { return nil }
        let path = withUnsafeBytes(of: &info.pvi_cdir.vip_path) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        return path.isEmpty ? nil : path
        #else
        try? FileManager.default.destinationOfSymbolicLink(atPath: "/proc/\(pid)/cwd")
        #endif
    }

    private static func processName(_ pid: pid_t) -> String {
        #if canImport(Darwin)
        var name = [UInt8](repeating: 0, count: 256)
        let count = proc_name(pid, &name, UInt32(name.count))
        return count > 0 ? String(decoding: name.prefix(Int(count)), as: UTF8.self) : "a command"
        #else
        let name = (try? String(contentsOfFile: "/proc/\(pid)/comm", encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return name.isEmpty ? "a command" : name
        #endif
    }
}
