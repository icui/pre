#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif
import Foundation
import PreExecution

/// `pre-server worktrees`, `path`, `shell`… for someone at the host's own terminal. They work on
/// the account's registered projects, with or without a running owner: file locks and one
/// writer per record keep them and the owner apart. Nothing here reaches a client's files.
@MainActor
public struct WorktreeCommands {
    public static let usage = """
        usage: pre-server worktrees                      list managed worktrees and their runs
               pre-server path <id>                      print a worktree's folder
               pre-server shell <id> [command…]          open a shell there (it's in use until the shell exits)
               pre-server open <id> [app]                open it in an app on a Mac (default: Pre) and hold it
               pre-server reveal <id>                    show it in Finder on a Mac and hold it
               pre-server keep <id>                      keep it until you remove it
               pre-server release <id>                   undo keep, open and reveal
               pre-server promote <id> <branch>          make it an ordinary worktree on a new branch
               pre-server remove <id> [--discard-changes]
               pre-server location <checkout> <folder>   put a project's new worktrees in <folder> (or: default)
        <id> is a worktree ID, the start of one, or the ID of a run that worked in it.
        """
    public static let names: Set<String> = ["worktrees", "path", "shell", "open", "reveal", "keep", "release", "promote", "remove", "location"]

    private struct Problem: Error { let message: String }
    private let store: ProjectStore
    private let output: (String) -> Void
    private let error: (String) -> Void

    public init(home: String, uid: uid_t = getuid(), output: @escaping (String) -> Void, error: @escaping (String) -> Void) {
        store = ProjectStore(home: home, uid: uid)
        self.output = output
        self.error = error
    }

    /// Run one command and return its exit status. `shell` replaces this process and returns only
    /// when that fails.
    public func run(_ arguments: [String]) async -> Int32 {
        do {
            try await perform(arguments)
            return 0
        } catch let problem as Problem { error(problem.message) }
        catch let failure as ServerFailure {
            switch failure {
            case .git(let message): error(message)
            case .worktreeHasWork(let message): error(message + " Add --discard-changes to delete it anyway.")
            default: error("\(failure)")
            }
        } catch let failure { error(failure.localizedDescription) }
        return 1
    }

    private func perform(_ arguments: [String]) async throws {
        let command = arguments[0], rest = Array(arguments.dropFirst())
        func expect(_ range: ClosedRange<Int>) throws {
            guard range.contains(rest.count) else { throw Problem(message: Self.usage) }
        }
        switch command {
        case "worktrees":
            try expect(0...0)
            try await list()
        case "path":
            try expect(1...1)
            output(try find(rest[0]).record.path)
        case "shell":
            guard !rest.isEmpty else { throw Problem(message: Self.usage) }
            try shell(find(rest[0]).record, command: Array(rest.dropFirst()))
        case "open", "reveal":
            try expect(command == "open" ? 1...2 : 1...1)
            #if os(macOS)
            let (manager, record) = try find(rest[0])
            // Held first: the app may start changing files at once, and never says when it's done.
            try manager.update(record.id) { $0.openedOutside = true }
            let status = Self.launch(["/usr/bin/open"] + (command == "reveal" ? ["-R"] : ["-a", rest.count > 1 ? rest[1] : "Pre"]) + [record.path])
            guard status == 0 else {
                if !record.openedOutside { _ = try? manager.update(record.id) { $0.openedOutside = false } }
                throw Problem(message: "Couldn’t open \(record.path).")
            }
            output("Opened \(record.path). It’s held until: pre-server release \(record.id)")
            #else
            throw Problem(message: "\(command) needs a Mac. Use: pre-server shell \(rest[0])")
            #endif
        case "keep", "release":
            try expect(1...1)
            let (manager, record) = try find(rest[0])
            try await store.keep(record.id, command == "keep", in: Identity(manager.project))
            output(command == "keep" ? "Keeping \(record.path)" : "Released \(record.path)")
        case "promote":
            try expect(2...2)
            let (manager, record) = try find(rest[0])
            let status = await manager.status(of: record)
            let path = try await store.promote(record.id, branch: rest[1], base: status.head, in: Identity(manager.project))
            output("Now an ordinary worktree on \(rest[1])" + (status.head.map { ", from \($0.value.prefix(9))" } ?? "") + ": \(path)")
        case "remove":
            try expect(1...2)
            guard rest.count == 1 || rest[1] == "--discard-changes" else { throw Problem(message: Self.usage) }
            let (manager, record) = try find(rest[0])
            try await store.remove(record.id, discardingChanges: rest.count == 2, in: Identity(manager.project))
            output("Removed \(record.path)")
        case "location":
            try expect(2...2)
            guard let project = try store.projects().first(where: { $0.path == WorktreeFiles.canonical(rest[0]) }) else {
                throw Problem(message: "\(rest[0]) isn’t a checkout Pre made for a project here.")
            }
            let parent = rest[1] == "default" ? nil : WorktreeFiles.canonical(rest[1])
            guard rest[1] == "default" || parent != nil else { throw Problem(message: "\(rest[1]) doesn’t exist.") }
            try store.setWorktreeParent(parent, for: project.workspace)
            output("New worktrees of \(project.path) go in \(parent ?? (project.path as NSString).deletingLastPathComponent)")
        default:
            throw Problem(message: Self.usage)
        }
    }

    /// Every project's manager; one whose checkout is gone or replaced is reported and skipped.
    private func managers(reporting: Bool = false) throws -> [ManagedWorktrees] {
        try store.projects().compactMap { project in
            do { return try store.manager(project.workspace) } catch {
                if reporting { self.error("\(project.path): its checkout is missing or was replaced. Its worktrees are left as they are.") }
                return nil
            }
        }
    }

    private func list() async throws {
        var any = false
        for manager in try managers(reporting: true) {
            let statuses = await manager.statuses()
            guard !statuses.isEmpty else { continue }
            any = true
            output(manager.checkout)
            for status in statuses {
                output("  \(status.id)  \(status.summary)")
                output("    \(status.path)")
                for use in status.uses {
                    let state = use.ended != nil ? "ended" : status.inUse ? "running" : "interrupted"
                    output("    run \(use.run)  \(use.label)  \(state)")
                }
            }
        }
        if !any { output("No managed worktrees.") }
    }

    private func find(_ token: String) throws -> (manager: ManagedWorktrees, record: RunWorktree) {
        let managers = try managers()
        if let run = UUID(uuidString: token).map({ ProcessRunID($0) }) {
            for manager in managers { if let record = manager.record(run: run) { return (manager, record) } }
        }
        let wanted = token.lowercased()
        let matches = managers.flatMap { manager in manager.records().filter { $0.id.hasPrefix(wanted) }.map { (manager, $0) } }
        guard wanted.count >= 4, let match = matches.first else { throw Problem(message: "No worktree or run \(token) on this host.") }
        guard matches.count == 1 else { throw Problem(message: "\(token) matches \(matches.count) worktrees. Use more of the ID.") }
        return (match.0, match.1)
    }

    /// Become the account's shell (or `command`) in the worktree. The lease's open file goes with
    /// it, so the worktree stays in use until the shell and all it started have exited.
    private func shell(_ record: RunWorktree, command: [String]) throws {
        guard let lease = WorktreeLease.take(on: record.path, inherited: true) else {
            throw Problem(message: "Worktree \(record.id) is being removed.")
        }
        guard chdir(record.path) == 0 else { throw Problem(message: "Couldn’t enter \(record.path).") }
        setenv("PWD", record.path, 1)
        setenv("PRE_WORKTREE", record.id, 1)
        let account = getpwuid(getuid()).flatMap { $0.pointee.pw_shell }.map { String(cString: $0) } ?? ""
        let shell = account.isEmpty ? "/bin/sh" : account
        let arguments = command.isEmpty ? ["-" + (shell as NSString).lastPathComponent] : command
        if command.isEmpty { error("Worktree \(record.id). It stays in use until you exit this shell.") }
        var argv: [UnsafeMutablePointer<CChar>?] = arguments.map { strdup($0) } + [nil]
        // Dispatch threads block signals, and a program keeps the mask it's started with (Control-C).
        var none = sigset_t()
        sigemptyset(&none)
        pthread_sigmask(SIG_SETMASK, &none, nil)
        if command.isEmpty { execv(shell, &argv) } else { execvp(arguments[0], &argv) }
        let code = errno
        withExtendedLifetime(lease) {}
        throw Problem(message: "Couldn’t start \(command.first ?? shell): \(String(cString: strerror(code)))")
    }

    #if os(macOS)
    private static func launch(_ arguments: [String]) -> Int32 {
        var argv: [UnsafeMutablePointer<CChar>?] = arguments.map { strdup($0) } + [nil]
        defer { argv.forEach { free($0) } }
        var pid = pid_t()
        guard posix_spawn(&pid, arguments[0], nil, nil, &argv, environ) == 0 else { return -1 }
        var status: Int32 = 0
        while waitpid(pid, &status, 0) < 0 { if errno != EINTR { return -1 } }
        return status
    }
    #endif
}
