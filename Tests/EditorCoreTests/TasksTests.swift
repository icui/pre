@testable import EditorCore
import Foundation
import Testing

@Suite("Tasks and Running-Build Entries")
struct TasksTests {

    private func makeTempDir(_ suffix: String = "pre tasks test") throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(suffix) \(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return FileNode.canonical(dir)
    }

    @Test("Loads JSONC tasks with comments, trailing commas, and field aliases")
    func loadsJSONCWithAliases() throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let url = TasksFile.workspaceURL(mainFolder: root)
        try PreFolder.prepare(main: root, keepOutOfGit: true)
        let jsonc = """
        {
          // Workspace tasks
          "version": 1,
          "tasks": [
            {
              "label": "Build",
              "command": "swift",
              "args": ["build"],
              "cwd": ".",
              "env": { "FOO": "bar", },
              "shell": false,
            },
            {
              /* Aliased keys */
              "label": "Lint",
              "command": "/usr/bin/env",
              "arguments": ["echo", "${file}"],
              "workingDirectory": "sub dir",
              "environment": { "MODE": "strict" },
            },
          ],
        }
        """
        try Data(jsonc.utf8).write(to: url)

        let layer = TasksFile.load(url: url, source: .workspace)
        #expect(layer.fileExists)
        #expect(!layer.isMalformed)
        #expect(layer.diagnostics.isEmpty)
        #expect(layer.tasks.count == 2)
        #expect(layer.tasks[0].label == "Build")
        #expect(layer.tasks[0].args == ["build"])
        #expect(layer.tasks[0].env == ["FOO": "bar"])
        #expect(layer.tasks[0].source == .workspace)
        #expect(layer.tasks[1].label == "Lint")
        #expect(layer.tasks[1].args == ["echo", "${file}"])
        #expect(layer.tasks[1].cwd == "sub dir")
        #expect(layer.tasks[1].env == ["MODE": "strict"])
    }

    @Test("Example template parses cleanly with zero diagnostics")
    func exampleTemplateIsValid() throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let url = TasksFile.workspaceURL(mainFolder: root)
        let missing = TasksFile.load(url: url, source: .workspace)
        #expect(!missing.fileExists)
        #expect(missing.tasks.isEmpty)

        try TasksFile.ensureExists(at: url, createPreFolder: root, keepOutOfGit: true)

        let layer = TasksFile.load(url: url, source: .workspace)
        #expect(layer.fileExists)
        #expect(!layer.isMalformed)
        #expect(layer.diagnostics.isEmpty)
        #expect(!layer.tasks.isEmpty)
        // `.pre/.gitignore` keeps `.pre/` out of Git by default.
        #expect(FileManager.default.fileExists(atPath: PreFolder.url(main: root).appending(path: ".gitignore").path))
    }

    @Test("Duplicate labels: workspace wins over global, source preserved, intra-file duplicate warns")
    func duplicateLabelPrecedence() throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let workspaceURL = TasksFile.workspaceURL(mainFolder: root)
        let globalURL = root.appending(path: "global-tasks.json")
        try PreFolder.prepare(main: root)

        try Data("""
        {
          "version": 1,
          "tasks": [
            { "label": "Test", "command": "echo", "args": ["workspace"] },
            { "label": "Test", "command": "echo", "args": ["duplicate"] },
            { "label": "Workspace Only", "command": "echo", "args": ["ws"] }
          ]
        }
        """.utf8).write(to: workspaceURL)

        try Data("""
        {
          "version": 1,
          "tasks": [
            { "label": "Test", "command": "echo", "args": ["global"] },
            { "label": "Global Only", "command": "echo", "args": ["gl"] }
          ]
        }
        """.utf8).write(to: globalURL)

        let wsLayer = TasksFile.load(url: workspaceURL, source: .workspace)
        let glLayer = TasksFile.load(url: globalURL, source: .global)
        let catalog = TasksCatalog(workspace: wsLayer, global: glLayer)

        #expect(wsLayer.diagnostics.count == 1)
        #expect(wsLayer.diagnostics[0].severity == .warning)
        #expect(catalog.tasks.map(\.label) == ["Test", "Workspace Only", "Global Only"])
        #expect(catalog.task(labeled: "Test")?.source == .workspace)
        #expect(catalog.task(labeled: "Test")?.args == ["workspace"])
        #expect(catalog.task(labeled: "Global Only")?.source == .global)
    }

    @Test("Malformed file reports error while other file and valid sibling tasks stay usable")
    func faultIsolation() throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let brokenWS = TasksFile.workspaceURL(mainFolder: root)
        let partialGlobal = root.appending(path: "global-tasks.json")
        try PreFolder.prepare(main: root)

        try Data("{ invalid json".utf8).write(to: brokenWS)
        try Data("""
        {
          "version": 1,
          "tasks": [
            { "label": "Broken No Command" },
            { "label": "Bad Args", "command": "echo", "args": [123] },
            { "label": "Good Global", "command": "echo", "args": ["ok"] }
          ]
        }
        """.utf8).write(to: partialGlobal)

        let wsLayer = TasksFile.load(url: brokenWS, source: .workspace)
        let glLayer = TasksFile.load(url: partialGlobal, source: .global)
        let catalog = TasksCatalog(workspace: wsLayer, global: glLayer)

        #expect(wsLayer.fileExists)
        #expect(wsLayer.isMalformed)
        #expect(wsLayer.tasks.isEmpty)
        #expect(wsLayer.diagnostics.count == 1)

        #expect(!glLayer.isMalformed)
        #expect(glLayer.tasks.map(\.label) == ["Good Global"])
        #expect(glLayer.diagnostics.count == 2)

        #expect(catalog.tasks.map(\.label) == ["Good Global"])
        #expect(catalog.problemMessages.count == 3)
    }

    @Test("TasksFile validate, encode, save round-trip, and malformed-file overwrite protection")
    func saveValidationAndRoundTrip() throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let wsURL = TasksFile.workspaceURL(mainFolder: root)
        let tasks = [
            TaskDefinition(
                label: "Build Pre",
                command: "scripts/build-app.sh",
                args: ["--debug", "my arg"],
                cwd: ".",
                env: ["B_VAR": "2", "A_VAR": "1"],
                shell: false,
                source: .workspace
            ),
            TaskDefinition(
                label: "Shell Check",
                command: "echo ${workspaceRoot}",
                shell: true,
                source: .workspace
            ),
        ]

        try TasksFile.save(tasks, to: wsURL, source: .workspace, createPreFolder: root, keepOutOfGit: true)
        let reloaded = TasksFile.load(url: wsURL, source: .workspace)
        #expect(reloaded.fileExists)
        #expect(!reloaded.isMalformed)
        #expect(reloaded.diagnostics.isEmpty)
        #expect(reloaded.tasks.count == 2)
        #expect(reloaded.tasks[0].label == "Build Pre")
        #expect(reloaded.tasks[0].args == ["--debug", "my arg"])
        #expect(reloaded.tasks[0].env == ["A_VAR": "1", "B_VAR": "2"])
        #expect(reloaded.tasks[0].commandPreview == "scripts/build-app.sh --debug 'my arg'")
        #expect(reloaded.tasks[1].shell == true)

        // Validation catches empty label, empty command, and duplicate labels.
        #expect(throws: TasksSaveError.emptyLabel(index: 0)) {
            try TasksFile.validate([TaskDefinition(label: "   ", command: "echo")])
        }
        #expect(throws: TasksSaveError.emptyCommand(label: "Broken")) {
            try TasksFile.validate([TaskDefinition(label: "Broken", command: "  ")])
        }
        #expect(throws: TasksSaveError.duplicateLabel("Dup")) {
            try TasksFile.validate([
                TaskDefinition(label: "Dup", command: "echo"),
                TaskDefinition(label: "Dup", command: "ls"),
            ])
        }

        // Refuses to silently overwrite a malformed file unless explicitly requested.
        try Data("{ broken json".utf8).write(to: wsURL)
        do {
            try TasksFile.save(tasks, to: wsURL, source: .workspace)
            Issue.record("Expected malformedExistingFile error")
        } catch let error as TasksSaveError {
            if case .malformedExistingFile = error {} else { Issue.record("Wrong error: \(error)") }
        }
        try TasksFile.save(tasks, to: wsURL, source: .workspace, allowOverwriteMalformed: true)
        #expect(!TasksFile.load(url: wsURL, source: .workspace).isMalformed)
    }

    @Test("Persistent configured task entries and Configure Task entry IDs, swipe actions, and ID reuse")
    func configuredBuildEntriesAndReuse() throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let task = TaskDefinition(label: "Build App", command: "swift", args: ["build"], source: .workspace)
        let configuredEntry = SmartEntry.configuredTask(task, pinned: true)
        #expect(configuredEntry.id == "task:Build App")
        #expect(SmartEntry.isConfiguredTaskID(configuredEntry.id))
        #expect(SmartEntry.configuredTaskLabel(from: configuredEntry.id) == "Build App")
        #expect(configuredEntry.kind == .build)
        #expect(configuredEntry.isPersistent)
        #expect(configuredEntry.badge == nil)
        #expect(configuredEntry.detail == nil)

        // Idle configured build hides with confirmation; running configured build stops with confirmation.
        #expect(SidebarSwipeActions.for(configuredEntry, isUnsaved: false, isBusy: false) == .confirm("Hide"))
        #expect(SidebarSwipeActions.for(configuredEntry, isUnsaved: false, isBusy: true) == .confirm("Stop"))

        // Configure Task entry is persistent with .tasksEditor kind and hides with confirmation.
        let configureEntry = SmartEntry.configureBuild(pinned: true, hasError: true)
        #expect(configureEntry.id == SmartEntry.configureBuildID)
        #expect(configureEntry.title == "Configure Task")
        #expect(configureEntry.kind == .tasksEditor)
        #expect(configureEntry.isPersistent)
        #expect(configureEntry.badge == .exited(code: 1))
        #expect(configureEntry.detail == "Invalid tasks.json")
        #expect(SidebarSwipeActions.for(configureEntry, isUnsaved: false, isBusy: false) == .confirm("Hide"))

        // TaskRuns reuses the explicit configured task ID in place without numbering, while a
        // concurrent run gets an ad-hoc build:N ID that closes cleanly once finished.
        var runs = TaskRuns()
        let primary = runs.add(id: configuredEntry.id, runID: ProcessRunID(), host: .thisMac, task: task, resolvedCommand: "swift build", workingDirectory: root)
        #expect(primary.id == "task:Build App")
        #expect(primary.title == "Build App")
        #expect(primary.entry.badge == .running)

        let concurrent = runs.add(runID: ProcessRunID(), host: .thisMac, task: task, resolvedCommand: "swift build", workingDirectory: root)
        #expect(concurrent.id == "build:1")
        #expect(concurrent.title == "Build App 2")
        #expect(!SmartEntry.isConfiguredTaskID(concurrent.id))

        _ = runs.finish(primary.runID, outcome: .exited(0))
        _ = runs.finish(concurrent.runID, outcome: .exited(0))
        #expect(SidebarSwipeActions.for(runs.run(primary.id)!.entry, isUnsaved: false, isBusy: false) == .confirm("Hide"))
        #expect(SidebarSwipeActions.for(runs.run(concurrent.id)!.entry, isUnsaved: false, isBusy: false) == nil)
    }

    @Test("Variable substitution handles paths with spaces, reference folders, direct vs shell quoting")
    func variableSubstitutionAndQuoting() throws {
        let root = try makeTempDir("workspace with spaces")
        let refDir = try makeTempDir("ref folder with spaces")
        defer {
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: refDir)
        }
        let subDir = root.appendingPathComponent("sub dir", isDirectory: true)
        try FileManager.default.createDirectory(at: subDir, withIntermediateDirectories: true)
        let refFile = refDir.appendingPathComponent("My File.swift")
        try Data("let x = 1\n".utf8).write(to: refFile)

        let vars = TaskVariables(
            workspaceRoot: root,
            file: refFile,
            line: 14,
            column: 7,
            selection: "hello 'world' $HOME"
        )
        let env = ["PATH": "/usr/bin:/bin", "SHELL": "/bin/zsh"]

        // Direct execution (shell: false): arguments keep spaces verbatim without shell parsing.
        let directTask = TaskDefinition(
            label: "Direct",
            command: "echo",
            args: ["${workspaceRoot}", "${file}:${line}:${column}", "${selection}"],
            cwd: "sub dir",
            env: ["ACTIVE_FILE": "${file}"],
            shell: false
        )
        let directResolved = try TaskResolver.resolve(directTask, variables: vars, environment: env)
        #expect(!directResolved.usesShell)
        #expect(directResolved.workingDirectory == FileNode.canonical(subDir))
        #expect(directResolved.launch.executable == "/bin/echo")
        #expect(directResolved.launch.arguments == [
            root.path,
            "\(refFile.path):14:7",
            "hello 'world' $HOME"
        ])
        #expect(directResolved.environmentAdditions["ACTIVE_FILE"] == refFile.path)

        // Shell execution (shell: true): substituted values are single-quoted safely.
        let shellTask = TaskDefinition(
            label: "Shell",
            command: "echo ${file} ${selection}",
            shell: true
        )
        let shellResolved = try TaskResolver.resolve(shellTask, variables: vars, environment: env)
        #expect(shellResolved.usesShell)
        #expect(shellResolved.launch.executable == "/bin/zsh")
        #expect(shellResolved.launch.arguments.first == "-c")
        let shellCmd = shellResolved.displayCommand
        #expect(shellCmd.contains("'\(refFile.path)'"))
        #expect(shellCmd.contains("'hello '\\''world'\\'' $HOME'"))
    }

    @Test("Unset variables, missing working directory, and missing executable report clear errors")
    func resolutionErrors() throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let env = ["PATH": "/usr/bin:/bin"]
        let noFileVars = TaskVariables(workspaceRoot: root)

        let needsFile = TaskDefinition(label: "Lint", command: "echo", args: ["${file}", "${line}"])
        do {
            _ = try TaskResolver.resolve(needsFile, variables: noFileVars, environment: env)
            Issue.record("Expected unsetVariables error")
        } catch let error as TaskResolutionError {
            #expect(error == .unsetVariables(["${file}", "${line}"]))
        }

        let badCwd = TaskDefinition(label: "BadCwd", command: "echo", cwd: "does-not-exist")
        do {
            _ = try TaskResolver.resolve(badCwd, variables: noFileVars, environment: env)
            Issue.record("Expected missingWorkingDirectory error")
        } catch let error as TaskResolutionError {
            if case .missingWorkingDirectory = error {} else { Issue.record("Wrong error: \(error)") }
        }

        let missingExe = TaskDefinition(label: "Missing", command: "definitely-not-a-real-binary-xyz")
        do {
            _ = try TaskResolver.resolve(missingExe, variables: noFileVars, environment: env)
            Issue.record("Expected missingExecutable error")
        } catch let error as TaskResolutionError {
            if case .missingExecutable(let cmd, _) = error {
                #expect(cmd == "definitely-not-a-real-binary-xyz")
            } else {
                Issue.record("Wrong error: \(error)")
            }
        }
    }

    @Test("Workspace task trust requires re-approval when command changes; global tasks stay trusted")
    func taskTrustStore() throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let trustURL = root.appending(path: "trusted-tasks.json")

        let globalTask = TaskDefinition(label: "G", command: "echo", args: ["hi"], source: .global)
        let wsTaskV1 = TaskDefinition(label: "Build", command: "scripts/build.sh", args: [], source: .workspace)
        let wsTaskV2 = TaskDefinition(label: "Build", command: "scripts/build.sh", args: ["--release"], source: .workspace)

        let exe = "/repo/scripts/build.sh"
        var store = TaskTrustStore()
        #expect(store.isTrusted(globalTask, executable: "/bin/echo", host: .thisMac, workspaceRoot: root))
        #expect(!store.isTrusted(wsTaskV1, executable: exe, host: .thisMac, workspaceRoot: root))

        store.trust(wsTaskV1, executable: exe, host: .thisMac, workspaceRoot: root)
        try store.save(to: trustURL)

        let reloaded = TaskTrustStore.load(from: trustURL)
        #expect(reloaded.isTrusted(wsTaskV1, executable: exe, host: .thisMac, workspaceRoot: root))
        #expect(!reloaded.isTrusted(wsTaskV2, executable: exe, host: .thisMac, workspaceRoot: root))
        // Scoped to the resolved executable, the host and the project.
        #expect(!reloaded.isTrusted(wsTaskV1, executable: "/elsewhere/build.sh", host: .thisMac, workspaceRoot: root))
        let host = TaskHost.remote(id: UUID(), name: "box")
        #expect(!reloaded.isTrusted(wsTaskV1, executable: exe, host: host, workspaceRoot: root))
        #expect(!reloaded.isTrusted(wsTaskV1, executable: exe, host: .thisMac, workspaceRoot: root.appending(path: "other")))

        // Remote approval persists across host renames and relocated app containers (iPad updates).
        let container1 = root.appending(path: "container-1", directoryHint: .isDirectory)
        let container2 = root.appending(path: "container-2", directoryHint: .isDirectory)
        let project1 = container1.appending(path: "Documents/App", directoryHint: .isDirectory)
        let project2 = container2.appending(path: "Documents/App", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: project1, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: project2, withIntermediateDirectories: true)

        var remoteStore = TaskTrustStore()
        let key1 = HostProjectIDs.key(for: project1, containerHome: container1.path)
        let key2 = HostProjectIDs.key(for: project2, containerHome: container2.path)
        #expect(key1 == "~/Documents/App")
        #expect(key2 == "~/Documents/App")
        remoteStore.trust(wsTaskV1, executable: nil, host: host, workspaceKey: key1)
        try remoteStore.save(to: trustURL)

        let reloadedRemote = TaskTrustStore.load(from: trustURL)
        let renamedHost = TaskHost.remote(id: host.hostID!, name: "box-renamed")
        #expect(reloadedRemote.isTrusted(wsTaskV1, executable: nil, host: renamedHost, workspaceKey: key2))
        #expect(!reloadedRemote.isTrusted(wsTaskV2, executable: nil, host: renamedHost, workspaceKey: key2))
    }

    @Test("OutputLinkDetector strips ANSI, detects path:line[:column] including spaces, ignores timestamps/URLs")
    func outputLinkDetection() throws {
        let root = try makeTempDir("folder with spaces")
        defer { try? FileManager.default.removeItem(at: root) }
        let srcDir = root.appendingPathComponent("Sources/My Module", isDirectory: true)
        try FileManager.default.createDirectory(at: srcDir, withIntermediateDirectories: true)
        let fileA = srcDir.appendingPathComponent("App File.swift")
        let fileB = root.appendingPathComponent("main.swift")
        try Data("line1\nline2\n".utf8).write(to: fileA)
        try Data("line1\n".utf8).write(to: fileB)

        // ANSI-colored relative path with spaces
        let ansiLine = "\u{1B}[1;31mSources/My Module/App File.swift:12:5:\u{1B}[0m error: cannot find 'foo'"
        let stripped = OutputLinkDetector.stripANSI(ansiLine)
        #expect(stripped == "Sources/My Module/App File.swift:12:5: error: cannot find 'foo'")

        let relLinks = OutputLinkDetector.detect(in: stripped, workingDirectory: root)
        #expect(relLinks.count == 1)
        #expect(relLinks[0].fileURL == fileA)
        #expect(relLinks[0].line == 12)
        #expect(relLinks[0].column == 5)
        #expect(relLinks[0].severity == .error)
        #expect(relLinks[0].message == "error: cannot find 'foo'")

        // Column hit testing
        #expect(OutputLinkDetector.link(atColumn: 4, in: stripped, workingDirectory: root)?.fileURL == fileA)
        #expect(OutputLinkDetector.link(atColumn: stripped.count - 1, in: stripped, workingDirectory: root) == nil)

        // Absolute path with spaces and line-only (no column), wrapped in parens
        let absLine = "warning in (\(fileA.path):7) unused value"
        let absLinks = OutputLinkDetector.detect(in: absLine, workingDirectory: root)
        #expect(absLinks.count == 1)
        #expect(absLinks[0].fileURL == fileA)
        #expect(absLinks[0].line == 7)
        #expect(absLinks[0].column == nil)
        #expect(absLinks[0].severity == .warning)

        // Timestamps and URLs do not produce false positives
        let noise = "12:34:56 Listening on http://localhost:8080/api and https://example.com:443/main.swift:1"
        #expect(OutputLinkDetector.detect(in: noise, workingDirectory: root).isEmpty)

        // Incremental scanner handles split chunks and missing trailing newline
        var scanner = IncrementalOutputScanner()
        let first = scanner.append(Array("main.sw".utf8)[...])
        #expect(first.isEmpty)
        let second = scanner.append(Array("ift:3:1: note\nmain.swift:9".utf8)[...])
        #expect(second == ["main.swift:3:1: note"])
        let tail = scanner.finish()
        #expect(tail == ["main.swift:9"])
        #expect(OutputLinkDetector.detect(in: tail[0], workingDirectory: root).first?.fileURL == fileB)
    }

    @Test("Scanner joins indented continuation lines onto a location ending in a colon, but not source excerpts")
    func scannerJoinsContinuationLines() {
        var scanner = IncrementalOutputScanner()
        let cmake = """
        CMake Deprecation Warning at build/_deps/cli11-src/CMakeLists.txt:1 (cmake_minimum_required):
          Compatibility with CMake < 3.10 will be removed from a future version of
          CMake.

          Update the VERSION argument <min> value.

        CMake Warning (dev) at cmake/vtk.cmake:8 (find_package):
          Policy CMP0144 is not set.
        Call Stack (most recent call first):
          CMakeLists.txt:189 (include)
        a.cpp:81:51: warning: implicit conversion [-Wfoo]
           81 |   x = y:
              |   ^~~

        """
        // Split mid-line to cover held lines across chunks.
        let bytes = Array(cmake.utf8)
        let lines = scanner.append(bytes[..<60]) + scanner.append(bytes[60...]) + scanner.finish()
        #expect(lines == [
            "CMake Deprecation Warning at build/_deps/cli11-src/CMakeLists.txt:1 (cmake_minimum_required): "
                + "Compatibility with CMake < 3.10 will be removed from a future version of CMake."
                + "\nUpdate the VERSION argument <min> value.",
            "",
            "CMake Warning (dev) at cmake/vtk.cmake:8 (find_package): Policy CMP0144 is not set.",
            "Call Stack (most recent call first):",
            "  CMakeLists.txt:189 (include)",
            "a.cpp:81:51: warning: implicit conversion [-Wfoo]",
            "   81 |   x = y:",
            "      |   ^~~",
        ])
    }

    @Test("WindowProblems groups by file, deduplicates, records build-error signals, and isolates TaskRun run IDs")
    func problemsAndTaskRunsLifecycle() throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("Foo.swift")

        let task = TaskDefinition(label: "Build", command: "swift", args: ["build"])
        var runs = TaskRuns()
        let run1 = runs.add(runID: ProcessRunID(), host: .thisMac, task: task, resolvedCommand: "swift build", workingDirectory: root)
        #expect(run1.id == "build:1")
        #expect(run1.entry.kind == .build)
        #expect(run1.entry.isPersistent)
        #expect(run1.entry.badge == .running)
        #expect(SidebarSwipeActions.for(run1.entry, isUnsaved: false, isBusy: true) == .confirm("Stop"))

        // Second concurrent run with same label gets numbered
        let run2 = runs.add(runID: ProcessRunID(), host: .thisMac, task: task, resolvedCommand: "swift build", workingDirectory: root)
        #expect(run2.title == "Build 2")

        // Rerun binds a new run ID; a late exit from the first run cannot overwrite the rerun
        let preparedRerun = runs.prepareRerun(run1.id, runID: ProcessRunID(), host: .thisMac, resolvedCommand: "swift build", workingDirectory: root)
        let rerun = try #require(preparedRerun)
        #expect(rerun.runID != run1.runID)
        let staleFinish = runs.finish(run1.runID, outcome: .exited(1))
        #expect(!staleFinish)
        #expect(runs.run(run1.id)?.state == .running)

        let freshFinish = runs.finish(rerun.runID, outcome: .exited(2))
        #expect(freshFinish)
        #expect(runs.run(run1.id)?.entry.badge == .exited(code: 2))
        #expect(SidebarSwipeActions.for(runs.run(run1.id)!.entry, isUnsaved: false, isBusy: false) == nil)

        // Stopped state
        let stopped = runs.markStopped(run2.runID)
        #expect(stopped)
        #expect(runs.run(run2.id)?.entry.badge == .stopped)

        // Problems collection + build-error signals + agent snapshot
        var problems = WindowProblems()
        let p1 = TaskProblem(
            id: "1", taskRunID: run1.id, taskLabel: run1.title, fileURL: file,
            displayPath: "Foo.swift", line: 10, column: 3, severity: .error,
            message: "expected ';'", rawLine: "Foo.swift:10:3: error: expected ';'"
        )
        let p2 = TaskProblem(
            id: "2", taskRunID: run1.id, taskLabel: run1.title, fileURL: file,
            displayPath: "Foo.swift", line: 10, column: 3, severity: .error,
            message: "expected ';'", rawLine: "Foo.swift:10:3: error: expected ';'"
        )
        let p3 = TaskProblem(
            id: "3", taskRunID: run1.id, taskLabel: run1.title, fileURL: file,
            displayPath: "Foo.swift", line: 4, column: nil, severity: .warning,
            message: "unused var", rawLine: "Foo.swift:4: warning: unused var"
        )
        problems.append([p1, p2, p3], for: run1.id, taskLabel: run1.title)
        #expect(problems.totalCount == 2) // p2 deduplicated
        #expect(problems.errorCount == 1)
        #expect(problems.warningCount == 1)
        #expect(problems.byFile.count == 1)
        #expect(problems.buildErrorSignals.count == 1)
        #expect(problems.buildErrorSignals[0].firstLine == 4)
        #expect(problems.buildErrorSignals[0].errorCount == 1)
        #expect(problems.buildErrorSignals[0].warningCount == 1)

        let snapshot = problems.snapshotForAgent()
        #expect(snapshot.totalCount == 2)
        #expect(snapshot.buildErrorSignals.count == 1)

        problems.removeRun(run1.id)
        #expect(problems.isEmpty)
        #expect(problems.buildErrorSignals.isEmpty)
    }
}
