import Foundation
import PreHostClient

/// How a terminal's process is started on its PTY: the user's login shell in the main folder,
/// with the captured login-shell environment (process-runner skill) and terminal variables.
public struct TerminalLaunch: Equatable, Sendable {
    public let executable: String
    public let arguments: [String]
    /// `argv[0]`. A leading `-` makes the shell a login shell, as Terminal does.
    public let execName: String
    /// `KEY=value` pairs, sorted by key.
    public let environment: [String]
    public let workingDirectory: String

    /// Runs `command` (a shell command line the person typed, or one built with `quote`)
    /// with `<shell> -c` as a login shell, so it sees the same `PATH` as an interactive terminal.
    public static func command(
        _ command: String,
        environment: [String: String],
        workingDirectory: URL,
        fallbackShell: String = "/bin/zsh"
    ) -> TerminalLaunch {
        let shell = Self.shell(environment: environment, workingDirectory: workingDirectory, fallbackShell: fallbackShell)
        return TerminalLaunch(executable: shell.executable, arguments: ["-c", command], execName: shell.execName,
                              environment: shell.environment, workingDirectory: shell.workingDirectory)
    }

    /// Runs `executable` directly on a PTY with `arguments` (no shell interpretation),
    /// with the same terminal environment preparation as `shell(...)`. Used by tasks (`shell: false`).
    public static func direct(
        executable: String,
        arguments: [String],
        environment: [String: String],
        workingDirectory: URL,
        fallbackShell: String = "/bin/zsh"
    ) -> TerminalLaunch {
        let prepared = preparedEnvironment(environment, workingDirectory: workingDirectory, fallbackShell: fallbackShell)
        return TerminalLaunch(
            executable: executable,
            arguments: arguments,
            execName: (executable as NSString).lastPathComponent,
            environment: prepared.environment,
            workingDirectory: workingDirectory.path
        )
    }

    /// A command line that runs `executable` with `arguments` exactly, for callers with an
    /// argument array (tasks, agent sign-in): each word is single-quoted unless it is plainly safe.
    public static func quote(_ words: [String]) -> String {
        words.map { word in
            let safe = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_./=:@%+,")
            if !word.isEmpty, word.unicodeScalars.allSatisfy(safe.contains) { return word }
            return "'" + word.replacingOccurrences(of: "'", with: "'\\''") + "'"
        }.joined(separator: " ")
    }

    /// `environment` is the window's effective environment (captured login shell plus the
    /// `PATH` override). `SHELL` there names the shell; otherwise `fallbackShell`.
    public static func shell(
        environment: [String: String],
        workingDirectory: URL,
        fallbackShell: String = "/bin/zsh"
    ) -> TerminalLaunch {
        let prepared = preparedEnvironment(environment, workingDirectory: workingDirectory, fallbackShell: fallbackShell)
        let name = (prepared.shell as NSString).lastPathComponent
        return TerminalLaunch(
            executable: prepared.shell,
            arguments: [],
            execName: "-" + name,
            environment: prepared.environment,
            workingDirectory: workingDirectory.path
        )
    }

    private static func preparedEnvironment(
        _ environment: [String: String],
        workingDirectory: URL,
        fallbackShell: String
    ) -> (shell: String, environment: [String]) {
        let shell = environment["SHELL"].flatMap { $0.isEmpty ? nil : $0 } ?? fallbackShell
        var values = environment
        values["SHELL"] = shell
        values["TERM"] = "xterm-256color"
        values["COLORTERM"] = "truecolor"
        values["TERM_PROGRAM"] = "Pre"
        values["PWD"] = workingDirectory.path
        // Finder-launched apps often have no locale; without one, shells mangle UTF-8 input.
        if values["LANG"]?.isEmpty ?? true { values["LANG"] = "en_US.UTF-8" }
        // Captured from the probe shell, they would describe the wrong process or terminal.
        for key in ["SHLVL", "_", "OLDPWD", "TERM_SESSION_ID", "TERM_PROGRAM_VERSION", "ITERM_SESSION_ID"] {
            values.removeValue(forKey: key)
        }
        return (shell, values.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" })
    }
}

/// One terminal in a window: a shell on a PTY, listed as a persistent terminal-session entry
/// while it runs (DESIGN.md Terminal lifetime).
public struct TerminalSession: Identifiable, Equatable, Sendable {
    public enum State: Equatable, Sendable {
        /// At the shell prompt.
        case idle
        /// A foreground command (`vim`, a build) is running; closing asks first.
        case busy
        /// A command terminal whose command ended on its own; it stays until closed.
        case exited(Int32)
    }

    /// A shell on its way to a host, listed right away so its pane or popup can show progress.
    public struct HostStart: Equatable, Sendable {
        public let hostID: UUID
        public let hostName: String
        /// The folder on the host to open in; nil for the workspace's synced folder.
        public let directory: String?
        /// The worktree to open in instead of the synced folder.
        public let worktree: ChosenWorktree?
        /// Why it couldn't be opened.
        public fileprivate(set) var failure: String?
    }

    public let id: SmartEntry.ID
    /// The shell's name ("zsh"), numbered when several are open ("zsh 2").
    public let historyID = TerminalHistory.idPrefix + UUID().uuidString
    public fileprivate(set) var requestedTitle = false
    public var title: String
    /// The folder the terminal started in. For a host terminal, a path there.
    public let workingDirectory: URL
    /// Set for a shell on a host. That host's Pre Server owns it.
    public var host: HostTerminalRecord?
    /// Set for a shell still being started on a host, until its record replaces it.
    public fileprivate(set) var starting: HostStart?
    public var state: State
    /// The command line of a command terminal (`$ swift build`); nil for an interactive shell.
    public let command: String?

    public var entry: SmartEntry {
        if let starting {
            return SmartEntry(id: id, kind: .terminal, title: title,
                              detail: starting.failure == nil ? "Opening…" : "Couldn’t open",
                              badge: starting.failure == nil ? .running : nil, isPersistent: true)
        }
        let badge: SmartEntry.Badge? = switch state {
        case .idle: nil
        case .busy: .running
        case .exited(let code): .exited(code: code)
        }
        // Only host terminals that were renamed or are in a worktree need a detail; local paths stay in the pane header.
        let place = host.flatMap { record in
            let parts = [title.hasPrefix(record.hostName) ? nil : record.hostName, record.worktree?.branch].compactMap { $0 }
            return parts.isEmpty ? nil : parts.joined(separator: " · ")
        }
        return SmartEntry(id: id, kind: .terminal, title: title, detail: place,
                          badge: badge, isPersistent: true)
    }

    public var isRunning: Bool { state == .busy }
    /// Its process still exists, also while a shell waits at its prompt.
    public var isAlive: Bool { if case .exited = state { false } else { true } }

    /// When the process ends: a shell the user ends leaves the sidebar; a command that ends
    /// on its own stays, marked Exited with its code (DESIGN.md Terminal lifetime).
    public var removedOnExit: Bool { command == nil }

    /// `~/pre` for a folder in the home directory.
    public static func abbreviate(_ url: URL, home: String = NSHomeDirectory()) -> String {
        let path = url.path
        if path == home { return "~" }
        if path.hasPrefix(home + "/") { return "~" + path.dropFirst(home.count) }
        return path
    }

    /// Maps a kernel-resolved `directory` back under `workspaceRoot` when `workspaceRoot`
    /// goes through a symlink (for example `~/code/app` -> `/Volumes/Work/code/app`).
    public static func mappedDirectory(_ directory: URL, workspaceRoot: URL?) -> URL {
        let canonicalDir = FileNode.canonical(directory)
        guard let workspaceRoot else { return canonicalDir }
        let canonicalRoot = FileNode.canonical(workspaceRoot)
        if canonicalDir.path == canonicalRoot.path { return canonicalRoot }
        let canonicalPrefix = canonicalRoot.path == "/" ? "/" : canonicalRoot.path + "/"
        if canonicalDir.path.hasPrefix(canonicalPrefix) { return canonicalDir }

        let resolvedDir = canonicalDir.resolvingSymlinksInPath().standardizedFileURL
        let resolvedRoot = canonicalRoot.resolvingSymlinksInPath().standardizedFileURL
        if resolvedDir.path == resolvedRoot.path { return canonicalRoot }
        let resolvedPrefix = resolvedRoot.path == "/" ? "/" : resolvedRoot.path + "/"
        if resolvedDir.path.hasPrefix(resolvedPrefix) {
            let relative = String(resolvedDir.path.dropFirst(resolvedPrefix.count))
            return FileNode.canonical(canonicalRoot.appendingPathComponent(relative))
        }
        return canonicalDir
    }

    /// Short path postfix for a local terminal's pane header: omitted at the workspace root,
    /// relative inside the workspace, and `~`-abbreviated outside it.
    public static func headerPostfix(directory: URL, relativeTo workspaceRoot: URL?,
                                     home: String = NSHomeDirectory()) -> String? {
        let dir = mappedDirectory(directory, workspaceRoot: workspaceRoot)
        if let workspaceRoot {
            let root = FileNode.canonical(workspaceRoot)
            if dir.path == root.path { return nil }
            let prefix = root.path == "/" ? "/" : root.path + "/"
            if dir.path.hasPrefix(prefix) {
                return String(dir.path.dropFirst(prefix.count))
            }
        }
        return abbreviate(dir, home: home)
    }
}

/// The window's terminals, in the order they were opened.
public struct TerminalSessions: Equatable, Sendable {
    public private(set) var sessions: [TerminalSession] = []
    private var nextNumber = 1

    public init() {}

    public static let idPrefix = "terminal:"

    public static func isTerminalID(_ id: SmartEntry.ID) -> Bool { id.hasPrefix(idPrefix) }

    public var entries: [SmartEntry] { sessions.map(\.entry) }

    public func session(_ id: SmartEntry.ID) -> TerminalSession? {
        sessions.first { $0.id == id }
    }

    /// Adds a terminal for `shell` (a path or name). The first of a name is plain, later ones
    /// take the lowest free number.
    /// `command` makes a command terminal, titled by its command line and running from the start.
    @discardableResult
    public mutating func add(shell: String, workingDirectory: URL, command: String? = nil) -> TerminalSession {
        let name = command.map { Self.title(forCommand: $0) } ?? (shell as NSString).lastPathComponent
        let session = TerminalSession(id: Self.idPrefix + String(nextNumber), title: freeTitle(name),
                                      workingDirectory: workingDirectory,
                                      state: command == nil ? .idle : .busy, command: command)
        nextNumber += 1
        sessions.append(session)
        return session
    }

    /// True when the state changed.
    @discardableResult
    public mutating func setState(_ state: TerminalSession.State, for id: SmartEntry.ID) -> Bool {
        guard let index = sessions.firstIndex(where: { $0.id == id }), sessions[index].state != state else { return false }
        sessions[index].state = state
        return true
    }

    /// A command line on one row: whitespace collapsed, long ones cut with an ellipsis.
    static func title(forCommand command: String, limit: Int = 40) -> String {
        let flat = command.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return flat.count > limit ? String(flat.prefix(limit - 1)) + "…" : flat
    }

    /// Lists a host terminal under its host's name. Its record gives the ID, so panes find it after a relaunch.
    @discardableResult
    public mutating func add(host record: HostTerminalRecord) -> TerminalSession {
        if let known = session(record.id) { return known }
        let session = TerminalSession(id: record.id, title: freeTitle(record.hostName),
                                      workingDirectory: URL(filePath: record.path, directoryHint: .isDirectory),
                                      host: record, state: .idle, command: nil)
        sessions.append(session)
        return session
    }

    /// Lists a shell that's about to be started on a host. `workingDirectory` is a local folder,
    /// for actions that need one meanwhile.
    public mutating func add(startingOn hostID: UUID, hostName: String, directory: String?, worktree: ChosenWorktree? = nil,
                             workingDirectory: URL) -> TerminalSession {
        let session = TerminalSession(id: Self.idPrefix + "starting:" + UUID().uuidString, title: freeTitle(hostName),
                                      workingDirectory: workingDirectory,
                                      starting: .init(hostID: hostID, hostName: hostName, directory: directory, worktree: worktree),
                                      state: .idle, command: nil)
        sessions.append(session)
        return session
    }

    /// Why a starting shell couldn't be opened; nil while trying (again).
    public mutating func setFailure(_ failure: String?, for id: SmartEntry.ID) {
        guard let index = sessions.firstIndex(where: { $0.id == id }) else { return }
        sessions[index].starting?.failure = failure
    }

    /// The starting shell `id` now runs as `record`, whose ID it takes; its place and title stay.
    public mutating func started(_ id: SmartEntry.ID, as record: HostTerminalRecord) -> TerminalSession? {
        guard let index = sessions.firstIndex(where: { $0.id == id && $0.starting != nil }) else { return nil }
        sessions[index] = TerminalSession(id: record.id, title: sessions[index].title,
                                          workingDirectory: URL(filePath: record.path, directoryHint: .isDirectory),
                                          host: record, state: .idle, command: nil)
        return sessions[index]
    }

    private func freeTitle(_ name: String) -> String {
        let taken = Set(sessions.map(\.title))
        var title = name
        var n = 2
        while taken.contains(title) { title = "\(name) \(n)"; n += 1 }
        return title
    }

    public mutating func markTitleRequested(_ id: SmartEntry.ID) {
        guard let index = sessions.firstIndex(where: { $0.id == id }) else { return }
        sessions[index].requestedTitle = true
    }

    public mutating func rename(historyID: String, title: String) -> Bool {
        guard let index = sessions.firstIndex(where: { $0.historyID == historyID }) else { return false }
        sessions[index].title = title
        return true
    }

    public mutating func remove(_ id: SmartEntry.ID) {
        sessions.removeAll { $0.id == id }
    }

    /// Running a command that ends with this app. Host terminals keep running without it.
    public var busyHere: [TerminalSession] { busy.filter { $0.host == nil } }

    public var busy: [TerminalSession] { sessions.filter { $0.state == .busy } }

    /// Sessions whose process still runs (a shell at its prompt, or a busy command).
    public var active: [TerminalSession] {
        sessions.filter { if case .exited = $0.state { false } else { true } }
    }

    /// The sidebar's terminal rows: each session, or, while none is running, the Terminal
    /// entry that starts one (like Home without a folder).
    public var sidebarEntries: [SmartEntry] {
        (active.isEmpty ? [SmartEntry.terminalLauncher] : []) + entries
    }
}

public enum TerminalExit {
    public static func code(_ outcome: ProcessOutcome) -> Int32 {
        switch outcome {
        case .exited(let code): code
        case .signaled(let signal): 128 + signal
        default: -1
        }
    }

    /// The exit code for a `waitpid` status: the exit status, or 128 + the signal number
    /// for a process killed by a signal, as shells report it.
    public static func code(waitStatus status: Int32) -> Int32 {
        let signal = status & 0x7f
        if signal == 0 { return (status >> 8) & 0xff }
        return 128 + signal
    }
}

public extension TerminalSession.State {
    /// Busy while the PTY's foreground process group is not the shell's own (a job runs).
    /// `foregroundGroup` is `tcgetpgrp` on the PTY; a failed call (-1 or 0) counts as idle.
    static func from(foregroundGroup: pid_t, shellPid: pid_t) -> Self {
        foregroundGroup > 0 && foregroundGroup != shellPid ? .busy : .idle
    }
}
