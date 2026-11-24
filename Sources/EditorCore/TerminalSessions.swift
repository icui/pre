import Foundation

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

    /// `environment` is the window's effective environment (captured login shell plus the
    /// `PATH` override). `SHELL` there names the shell; otherwise `fallbackShell`.
    public static func shell(
        environment: [String: String],
        workingDirectory: URL,
        fallbackShell: String = "/bin/zsh"
    ) -> TerminalLaunch {
        let shell = environment["SHELL"].flatMap { $0.isEmpty ? nil : $0 } ?? fallbackShell
        let name = (shell as NSString).lastPathComponent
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
        return TerminalLaunch(
            executable: shell,
            arguments: [],
            execName: "-" + name,
            environment: values.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" },
            workingDirectory: workingDirectory.path
        )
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
    }

    public let id: SmartEntry.ID
    /// The shell's name ("zsh"), numbered when several are open ("zsh 2").
    public var title: String
    /// The folder the terminal started in, shown as the row's detail.
    public let workingDirectory: URL
    public var state: State

    public var entry: SmartEntry {
        SmartEntry(id: id, kind: .terminal, title: title,
                   detail: TerminalSession.abbreviate(workingDirectory),
                   badge: state == .busy ? .running : nil, isPersistent: true)
    }

    /// `~/pre` for a folder in the home directory.
    static func abbreviate(_ url: URL, home: String = NSHomeDirectory()) -> String {
        let path = url.path
        if path == home { return "~" }
        if path.hasPrefix(home + "/") { return "~" + path.dropFirst(home.count) }
        return path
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
    @discardableResult
    public mutating func add(shell: String, workingDirectory: URL) -> TerminalSession {
        let name = (shell as NSString).lastPathComponent
        let taken = Set(sessions.map(\.title))
        var title = name
        var n = 2
        while taken.contains(title) { title = "\(name) \(n)"; n += 1 }
        let session = TerminalSession(id: Self.idPrefix + String(nextNumber), title: title,
                                      workingDirectory: workingDirectory, state: .idle)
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

    public mutating func remove(_ id: SmartEntry.ID) {
        sessions.removeAll { $0.id == id }
    }

    public var busy: [TerminalSession] { sessions.filter { $0.state == .busy } }
}

public extension TerminalSession.State {
    /// Busy while the PTY's foreground process group is not the shell's own (a job runs).
    /// `foregroundGroup` is `tcgetpgrp` on the PTY; a failed call (-1 or 0) counts as idle.
    static func from(foregroundGroup: pid_t, shellPid: pid_t) -> Self {
        foregroundGroup > 0 && foregroundGroup != shellPid ? .busy : .idle
    }
}
