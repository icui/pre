import Foundation
import Testing
@testable import EditorCore

@Suite struct TerminalSessionsTests {
    private let folder = URL(filePath: "/Users/someone/My Project", directoryHint: .isDirectory)

    @Test func shellCommandsFollowPromptAcrossDirectoryChanges() {
        func commands(_ transcript: String) -> [String] {
            TerminalHistory(title: "zsh", command: nil, shell: "/bin/zsh", directory: folder, started: Date(),
                            exitCode: 0, buffer: Data(transcript.utf8)).shellCommands
        }
        // Default zsh prompt; the directory changes after cd; progress and df output aren't commands.
        #expect(commands("""
            Last login: Sat Dec  5 on ttys001
            me@mac pre % pwd
            /Users/me/pre
            me@mac pre % git clone x
            Receiving objects: 100% (5/5), done.
            me@mac pre % cd ..
            me@mac Documents % df -h
            /dev/disk3s1   460Gi   11Gi   45%    /
            me@mac Documents % 
            """) == ["pwd", "git clone x", "cd ..", "df -h"])
        // Single-symbol prompts (starship) and bash's default.
        #expect(commands("~/pre\n❯ ls\nREADME.md\n~/\n❯ cd ..\n~\n❯ ") == ["ls", "cd .."])
        #expect(commands("bash-3.2$ make\nok 100% \nbash-3.2$ ") == ["make"])
        #expect(commands("") == [])
    }

    @Test func historyRoundTripsAndPrunesOldestFirst() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        func record(_ title: String) -> TerminalHistory {
            TerminalHistory(title: title, command: nil, shell: "/bin/zsh", directory: root, started: Date(),
                            exitCode: 3, buffer: Data(String(repeating: "€", count: 30_000).utf8))
        }
        let first = record("first"), second = record("second")
        #expect(first.output.utf8.count <= 65536)
        #expect(!first.output.contains("�"))
        _ = try TerminalHistory.update(main: root, adding: first, limit: 1, keepOutOfGit: true)
        _ = try TerminalHistory.update(main: root, adding: second, limit: 1, keepOutOfGit: true)
        #expect(try TerminalHistory.load(main: root) == [second])
        #expect(try TerminalHistory.update(main: root, removing: "other", limit: 1, keepOutOfGit: true).map(\.id) == [second.id])
        #expect(try TerminalHistory.update(main: root, removing: second.id, limit: 1, keepOutOfGit: true).isEmpty)
        _ = try TerminalHistory.update(main: root, adding: second, limit: 1, keepOutOfGit: true)
        #expect(try TerminalHistory.update(main: root, limit: 0, keepOutOfGit: true).isEmpty)
    }

    @Test func launchUsesTheLoginShellInTheFolderWithTerminalVariables() {
        let launch = TerminalLaunch.shell(
            environment: ["SHELL": "/opt/homebrew/bin/fish", "PATH": "/opt/homebrew/bin:/usr/bin",
                          "SHLVL": "2", "_": "/usr/bin/env", "TERM": "dumb", "LANG": "fr_FR.UTF-8"],
            workingDirectory: folder)
        #expect(launch.executable == "/opt/homebrew/bin/fish")
        #expect(launch.execName == "-fish")
        #expect(launch.arguments.isEmpty)
        #expect(launch.workingDirectory == "/Users/someone/My Project")
        let env = Dictionary(uniqueKeysWithValues: launch.environment.map { pair -> (String, String) in
            let parts = pair.split(separator: "=", maxSplits: 1)
            return (String(parts[0]), parts.count > 1 ? String(parts[1]) : "")
        })
        #expect(env["TERM"] == "xterm-256color")
        #expect(env["COLORTERM"] == "truecolor")
        #expect(env["TERM_PROGRAM"] == "Pre")
        #expect(env["PATH"] == "/opt/homebrew/bin:/usr/bin")
        #expect(env["PWD"] == "/Users/someone/My Project")
        #expect(env["LANG"] == "fr_FR.UTF-8")
        #expect(env["SHLVL"] == nil && env["_"] == nil)
        #expect(launch.environment == launch.environment.sorted())
    }

    @Test func launchFallsBackToZshAndAUTF8Locale() {
        let launch = TerminalLaunch.shell(environment: ["SHELL": ""], workingDirectory: folder)
        #expect(launch.executable == "/bin/zsh")
        #expect(launch.execName == "-zsh")
        #expect(launch.environment.contains("LANG=en_US.UTF-8"))
        #expect(launch.environment.contains("SHELL=/bin/zsh"))
    }

    @Test func sessionsAreNumberedPersistentEntries() {
        var sessions = TerminalSessions()
        let first = sessions.add(shell: "/bin/zsh", workingDirectory: URL(filePath: NSHomeDirectory() + "/pre"))
        let second = sessions.add(shell: "/bin/zsh", workingDirectory: folder)
        #expect(first.title == "zsh" && second.title == "zsh 2")
        #expect(first.id != second.id && TerminalSessions.isTerminalID(first.id))
        #expect(!TerminalSessions.isTerminalID("file:/x"))
        let entry = sessions.entries[0]
        #expect(entry.kind == .terminal && entry.isPersistent && entry.badge == nil)
        #expect(entry.detail == nil)
        // A closed title is reused; IDs never are.
        sessions.remove(first.id)
        let third = sessions.add(shell: "zsh", workingDirectory: folder)
        #expect(third.title == "zsh")
        #expect(third.id != first.id)
    }

    @Test func busyTerminalsShowRunningAndConfirmBeforeClosing() {
        var sessions = TerminalSessions()
        let session = sessions.add(shell: "/bin/zsh", workingDirectory: folder)
        #expect(SidebarSwipeActions.for(session.entry, isUnsaved: false, isBusy: false) == nil)
        let changed = sessions.setState(.busy, for: session.id)
        let changedAgain = sessions.setState(.busy, for: session.id)
        #expect(changed && !changedAgain)
        let busy = sessions.entries[0]
        #expect(busy.badge == .running)
        #expect(sessions.busy.map(\.id) == [session.id])
        #expect(SidebarSwipeActions.for(busy, isUnsaved: false, isBusy: true) == .confirm("Terminate"))
    }

    @Test func foregroundGroupDecidesBusy() {
        #expect(TerminalSession.State.from(foregroundGroup: 100, shellPid: 100) == .idle)
        #expect(TerminalSession.State.from(foregroundGroup: 140, shellPid: 100) == .busy)
        #expect(TerminalSession.State.from(foregroundGroup: -1, shellPid: 100) == .idle)
    }
}

@Suite struct TerminalCommandTests {
    private let folder = URL(filePath: "/tmp/build dir", directoryHint: .isDirectory)

    @Test func commandRunsThroughTheLoginShell() {
        let launch = TerminalLaunch.command("swift build && echo done", environment: ["SHELL": "/bin/zsh"],
                                            workingDirectory: folder)
        #expect(launch.executable == "/bin/zsh")
        #expect(launch.execName == "-zsh")
        #expect(launch.arguments == ["-c", "swift build && echo done"])
        #expect(launch.workingDirectory == "/tmp/build dir")
    }

    @Test func quotingKeepsEachArgumentWhole() {
        #expect(TerminalLaunch.quote(["swift", "build", "-c", "release"]) == "swift build -c release")
        #expect(TerminalLaunch.quote(["echo", "a b", "it's", "$HOME", ""]) == #"echo 'a b' 'it'\''s' '$HOME' ''"#)
    }

    @Test func commandTerminalsStayExitedWithTheirCode() {
        var sessions = TerminalSessions()
        let command = sessions.add(shell: "/bin/zsh", workingDirectory: folder, command: "swift   build\n -v")
        #expect(command.title == "swift build -v")
        #expect(command.state == .busy && command.entry.badge == .running)
        #expect(!command.removedOnExit)
        sessions.setState(.exited(1), for: command.id)
        #expect(sessions.session(command.id)?.entry.badge == .exited(code: 1))
        #expect(sessions.busy.isEmpty)
        let exited = sessions.session(command.id)!.entry
        #expect(SidebarSwipeActions.for(exited, isUnsaved: false, isBusy: false) == nil)
        let shell = sessions.add(shell: "/bin/zsh", workingDirectory: folder)
        #expect(shell.removedOnExit)
        let long = String(repeating: "x", count: 60)
        #expect(TerminalSessions.title(forCommand: long).count == 40)
    }

    @Test func waitStatusBecomesAnExitCode() {
        #expect(TerminalExit.code(waitStatus: 0) == 0)
        #expect(TerminalExit.code(waitStatus: 2 << 8) == 2)
        #expect(TerminalExit.code(waitStatus: SIGINT) == 130)
    }
}

@Suite struct TerminalLauncherTests {
    @Test func terminalEntryShowsOnlyWhileNoTerminalRuns() {
        var sessions = TerminalSessions()
        let folder = URL(filePath: "/tmp", directoryHint: .isDirectory)
        #expect(sessions.sidebarEntries.map(\.id) == [SmartEntry.terminalLauncherID])
        #expect(SmartEntry.terminalLauncher.isPersistent && SmartEntry.terminalLauncher.kind == .terminal)
        let command = sessions.add(shell: "/bin/zsh", workingDirectory: folder, command: "make")
        #expect(sessions.sidebarEntries.map(\.id) == [command.id])
        // A finished command isn't active: the Terminal entry comes back beside it.
        sessions.setState(.exited(0), for: command.id)
        #expect(sessions.sidebarEntries.map(\.id) == [SmartEntry.terminalLauncherID, command.id])
        let shell = sessions.add(shell: "/bin/zsh", workingDirectory: folder)
        #expect(sessions.sidebarEntries.map(\.id) == [command.id, shell.id])
        #expect(!TerminalSessions.isTerminalID(SmartEntry.terminalLauncherID))
    }
}
