import CryptoKit
import Foundation

/// Where a task came from. On label collisions workspace tasks win, then global, then detected.
public enum TaskSource: String, Codable, Equatable, Hashable, Sendable {
    case workspace
    case global
    /// Found from the workspace's build files by `TaskDetector`.
    case detected

    public var displayName: String {
        switch self {
        case .workspace: "Workspace"
        case .global: "Global"
        case .detected: "Detected"
        }
    }

    /// Workspace and detected tasks run commands supplied by the repository, so Pre shows the
    /// resolved command and asks before the first run (and again when it changes).
    public var requiresTrust: Bool { self != .global }
}

/// One task loaded from `.pre/tasks.json` or the global tasks file, or detected from the
/// workspace's build files.
public struct TaskDefinition: Equatable, Hashable, Sendable {
    public let label: String
    public let command: String
    public let args: [String]
    /// Working directory relative to the workspace root (or absolute / `~`), nil for workspace root.
    public let cwd: String?
    public let env: [String: String]
    /// False (default) executes `command` directly with `args`; true runs via `<shell> -c`
    /// with substituted variable values quoted.
    public let shell: Bool
    /// Every run gets a separate copy of the files (`"worktree": true`).
    public let runsInNewWorktree: Bool
    public let source: TaskSource

    public init(
        label: String,
        command: String,
        args: [String] = [],
        cwd: String? = nil,
        env: [String: String] = [:],
        shell: Bool = false,
        runsInNewWorktree: Bool = false,
        source: TaskSource = .workspace
    ) {
        self.label = label
        self.command = command
        self.args = args
        self.cwd = cwd
        self.env = env
        self.shell = shell
        self.runsInNewWorktree = runsInNewWorktree
        self.source = source
    }

    /// Compact preview of the configured command and arguments (before variable substitution).
    public var commandPreview: String {
        if shell {
            return args.isEmpty ? command : command + " " + TerminalLaunch.quote(args)
        }
        return TerminalLaunch.quote([command] + args)
    }

    /// Deterministic SHA-256 fingerprint of the task's execution definition (`command`, `args`,
    /// `cwd`, `env`, `shell`). Any edit to those fields invalidates prior workspace trust.
    public var trustFingerprint: String {
        var payload = "v1\0"
        payload += command + "\0"
        payload += String(shell) + "\0"
        payload += (cwd ?? "") + "\0"
        payload += String(args.count) + "\0"
        for arg in args { payload += arg + "\0" }
        let sortedEnv = env.sorted { $0.key < $1.key }
        payload += String(sortedEnv.count) + "\0"
        for (key, value) in sortedEnv {
            payload += key + "=" + value + "\0"
        }
        let digest = SHA256.hash(data: Data(payload.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }
}

public struct TaskDiagnostic: Equatable, Hashable, Sendable, Identifiable {
    public enum Severity: String, Equatable, Hashable, Sendable {
        case warning
        case error
    }

    public var id: String {
        "\(sourceURL?.path ?? source.rawValue):\(taskIndex.map(String.init) ?? ""):\(severity.rawValue):\(message)"
    }

    public let sourceURL: URL?
    public let source: TaskSource
    public let taskIndex: Int?
    public let severity: Severity
    public let message: String

    public init(
        sourceURL: URL?,
        source: TaskSource,
        taskIndex: Int? = nil,
        severity: Severity,
        message: String
    ) {
        self.sourceURL = sourceURL
        self.source = source
        self.taskIndex = taskIndex
        self.severity = severity
        self.message = message
    }

    /// Formatted consistently with `SettingsDiagnostic.formatted`.
    public var formatted: String {
        let prefix = sourceURL?.path ?? "\(source.displayName) tasks"
        if let taskIndex {
            return "\(prefix): tasks[\(taskIndex)]: \(message)"
        }
        return "\(prefix): \(message)"
    }
}

/// One loaded tasks file (workspace or global) with fault-isolated per-task validation.
public struct TasksLayer: Equatable, Sendable {
    public let source: TaskSource
    public let sourceURL: URL?
    /// True when the backing `tasks.json` existed on disk at load time.
    public let fileExists: Bool
    public let tasks: [TaskDefinition]
    public let isMalformed: Bool
    public let diagnostics: [TaskDiagnostic]

    public init(
        source: TaskSource,
        sourceURL: URL? = nil,
        fileExists: Bool = false,
        tasks: [TaskDefinition] = [],
        isMalformed: Bool = false,
        diagnostics: [TaskDiagnostic] = []
    ) {
        self.source = source
        self.sourceURL = sourceURL
        self.fileExists = fileExists
        self.tasks = tasks
        self.isMalformed = isMalformed
        self.diagnostics = diagnostics
    }

    public static func empty(source: TaskSource, sourceURL: URL? = nil, fileExists: Bool = false) -> TasksLayer {
        TasksLayer(source: source, sourceURL: sourceURL, fileExists: fileExists)
    }

    /// Parses a raw top-level JSON object (`{"version": 1, "tasks": [...]}`),
    /// isolating bad task entries so valid siblings and the other file stay usable.
    public static func parse(
        raw: [String: SettingValue],
        source: TaskSource,
        sourceURL: URL? = nil,
        fileExists: Bool = true
    ) -> TasksLayer {
        var diagnostics: [TaskDiagnostic] = []

        if let version = raw["version"] {
            switch version {
            case .int(let v) where v == 1:
                break
            case .int(let v):
                diagnostics.append(TaskDiagnostic(
                    sourceURL: sourceURL, source: source, severity: .warning,
                    message: "unsupported tasks version \(v) (expected 1)"
                ))
            default:
                diagnostics.append(TaskDiagnostic(
                    sourceURL: sourceURL, source: source, severity: .warning,
                    message: "expected integer \"version\", found \(version.typeName)"
                ))
            }
        }

        guard let tasksValue = raw["tasks"] else {
            return TasksLayer(
                source: source, sourceURL: sourceURL, fileExists: fileExists,
                tasks: [], isMalformed: false, diagnostics: diagnostics
            )
        }
        guard case .array(let items) = tasksValue else {
            diagnostics.append(TaskDiagnostic(
                sourceURL: sourceURL, source: source, severity: .error,
                message: "\"tasks\" must be an array, found \(tasksValue.typeName)"
            ))
            return TasksLayer(
                source: source, sourceURL: sourceURL, fileExists: fileExists,
                tasks: [], isMalformed: true, diagnostics: diagnostics
            )
        }

        var tasks: [TaskDefinition] = []
        var seenLabels: Set<String> = []

        for (index, item) in items.enumerated() {
            guard case .object(let obj) = item else {
                diagnostics.append(TaskDiagnostic(
                    sourceURL: sourceURL, source: source, taskIndex: index, severity: .error,
                    message: "expected task object, found \(item.typeName)"
                ))
                continue
            }

            guard case .string(let rawLabel)? = obj["label"] else {
                diagnostics.append(TaskDiagnostic(
                    sourceURL: sourceURL, source: source, taskIndex: index, severity: .error,
                    message: "missing required string \"label\""
                ))
                continue
            }
            let label = rawLabel.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !label.isEmpty else {
                diagnostics.append(TaskDiagnostic(
                    sourceURL: sourceURL, source: source, taskIndex: index, severity: .error,
                    message: "\"label\" must not be empty"
                ))
                continue
            }

            guard case .string(let rawCommand)? = obj["command"] else {
                diagnostics.append(TaskDiagnostic(
                    sourceURL: sourceURL, source: source, taskIndex: index, severity: .error,
                    message: "missing required string \"command\" for task \"\(label)\""
                ))
                continue
            }
            let command = rawCommand.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !command.isEmpty else {
                diagnostics.append(TaskDiagnostic(
                    sourceURL: sourceURL, source: source, taskIndex: index, severity: .error,
                    message: "\"command\" must not be empty for task \"\(label)\""
                ))
                continue
            }

            var args: [String] = []
            if let argsVal = obj["args"] ?? obj["arguments"] {
                guard case .array(let elements) = argsVal else {
                    diagnostics.append(TaskDiagnostic(
                        sourceURL: sourceURL, source: source, taskIndex: index, severity: .error,
                        message: "\"args\" must be an array of strings for task \"\(label)\""
                    ))
                    continue
                }
                var valid = true
                for element in elements {
                    guard case .string(let s) = element else {
                        diagnostics.append(TaskDiagnostic(
                            sourceURL: sourceURL, source: source, taskIndex: index, severity: .error,
                            message: "each item in \"args\" must be a string for task \"\(label)\""
                        ))
                        valid = false
                        break
                    }
                    args.append(s)
                }
                if !valid { continue }
            }

            var cwd: String?
            if let cwdVal = obj["cwd"] ?? obj["workingDirectory"], cwdVal != .null {
                guard case .string(let s) = cwdVal else {
                    diagnostics.append(TaskDiagnostic(
                        sourceURL: sourceURL, source: source, taskIndex: index, severity: .error,
                        message: "\"cwd\" must be a string for task \"\(label)\""
                    ))
                    continue
                }
                let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { cwd = trimmed }
            }

            var env: [String: String] = [:]
            if let envVal = obj["env"] ?? obj["environment"], envVal != .null {
                guard case .object(let dict) = envVal else {
                    diagnostics.append(TaskDiagnostic(
                        sourceURL: sourceURL, source: source, taskIndex: index, severity: .error,
                        message: "\"env\" must be an object of string values for task \"\(label)\""
                    ))
                    continue
                }
                var valid = true
                for (k, v) in dict {
                    guard case .string(let s) = v else {
                        diagnostics.append(TaskDiagnostic(
                            sourceURL: sourceURL, source: source, taskIndex: index, severity: .error,
                            message: "env[\"\(k)\"] must be a string for task \"\(label)\""
                        ))
                        valid = false
                        break
                    }
                    env[k] = s
                }
                if !valid { continue }
            }

            var shell = false
            if let shellVal = obj["shell"], shellVal != .null {
                guard case .bool(let b) = shellVal else {
                    diagnostics.append(TaskDiagnostic(
                        sourceURL: sourceURL, source: source, taskIndex: index, severity: .error,
                        message: "\"shell\" must be a boolean for task \"\(label)\""
                    ))
                    continue
                }
                shell = b
            }

            var runsInNewWorktree = false
            if let worktreeVal = obj["worktree"], worktreeVal != .null {
                guard case .bool(let b) = worktreeVal else {
                    diagnostics.append(TaskDiagnostic(
                        sourceURL: sourceURL, source: source, taskIndex: index, severity: .error,
                        message: "\"worktree\" must be a boolean for task \"\(label)\""
                    ))
                    continue
                }
                runsInNewWorktree = b
            }

            if !seenLabels.insert(label).inserted {
                diagnostics.append(TaskDiagnostic(
                    sourceURL: sourceURL, source: source, taskIndex: index, severity: .warning,
                    message: "duplicate task label \"\(label)\" ignored"
                ))
                continue
            }

            tasks.append(TaskDefinition(
                label: label,
                command: command,
                args: args,
                cwd: cwd,
                env: env,
                shell: shell,
                runsInNewWorktree: runsInNewWorktree,
                source: source
            ))
        }

        return TasksLayer(
            source: source,
            sourceURL: sourceURL,
            fileExists: fileExists,
            tasks: tasks,
            isMalformed: false,
            diagnostics: diagnostics
        )
    }
}

/// Merged workspace, global and detected tasks. When labels collide, the workspace task wins,
/// then the global one.
public struct TasksCatalog: Equatable, Sendable {
    public let workspace: TasksLayer
    public let global: TasksLayer
    /// Tasks detected from the workspace's build files (`TaskDetector`).
    public let detected: [TaskDefinition]
    /// Effective tasks: workspace tasks first, then global and detected tasks with non-colliding labels.
    public let tasks: [TaskDefinition]

    public init(
        workspace: TasksLayer = .empty(source: .workspace),
        global: TasksLayer = .empty(source: .global),
        detected: [TaskDefinition] = []
    ) {
        self.workspace = workspace
        self.global = global
        self.detected = detected
        var labels = Set(workspace.tasks.map(\.label))
        let globalTasks = global.tasks.filter { labels.insert($0.label).inserted }
        let detectedTasks = detected.filter { labels.insert($0.label).inserted }
        self.tasks = workspace.tasks + globalTasks + detectedTasks
    }

    /// Workspace tasks followed by detected ones not shadowed by them: what the title bar's
    /// Run Task button offers.
    public var workspaceAndDetected: [TaskDefinition] {
        let labels = Set(workspace.tasks.map(\.label))
        return workspace.tasks + detected.filter { !labels.contains($0.label) }
    }

    public func task(labeled label: String) -> TaskDefinition? {
        tasks.first { $0.label == label }
    }

    public var diagnostics: [TaskDiagnostic] {
        global.diagnostics + workspace.diagnostics
    }

    public var problemMessages: [String] {
        diagnostics.map(\.formatted)
    }
}

public enum TasksSaveError: Error, Equatable, LocalizedError, Sendable {
    case emptyLabel(index: Int)
    case emptyCommand(label: String)
    case duplicateLabel(String)
    case malformedExistingFile(URL)

    public var errorDescription: String? {
        switch self {
        case .emptyLabel(let index):
            "Task #\(index + 1) needs a non-empty label."
        case .emptyCommand(let label):
            "Task “\(label)” needs a non-empty command."
        case .duplicateLabel(let label):
            "Duplicate task label “\(label)”. Each task in the same file must have a unique label."
        case .malformedExistingFile(let url):
            "Refusing to overwrite malformed \(url.lastPathComponent). Open JSON directly to fix the syntax error first."
        }
    }
}

/// File I/O for global (`~/Library/Application Support/Pre/tasks.json`) and workspace
/// (`<mainFolder>/.pre/tasks.json`) task definitions.
public enum TasksFile {
    public static let fileName = "tasks.json"

    public static func globalURL(applicationSupport: URL = .applicationSupportDirectory) -> URL {
        AppSupport.folder(applicationSupport: applicationSupport)
            .appending(path: fileName, directoryHint: .notDirectory)
    }

    public static func workspaceURL(mainFolder: URL) -> URL {
        PreFolder.url(main: mainFolder).appending(path: fileName, directoryHint: .notDirectory)
    }

    /// Commented JSONC template written by Edit Tasks / Create Example Tasks File.
    public static let exampleTemplate = """
    {
      // User-defined tasks for Pre (JSONC: comments and trailing commas are allowed).
      // Workspace tasks (.pre/tasks.json) override global tasks with the same label.
      //
      // Available variables (substituted into command, args, cwd, and env values):
      //   ${workspaceRoot}  Absolute path to the window's main folder
      //   ${file}           Absolute path to the active file (including reference folders)
      //   ${line}           1-based cursor line in the active file
      //   ${column}         1-based cursor column in the active file
      //   ${selection}      Selected text in the active file
      //
      // Set "shell": true only when you need shell syntax (pipes, redirects, globs);
      // substituted variable values are shell-quoted automatically.
      // Set "worktree": true to run the task in a new copy of the files each time.
      "version": 1,
      "tasks": [
        {
          "label": "Echo Workspace",
          "command": "echo",
          "args": ["Workspace:", "${workspaceRoot}"],
          "cwd": ".",
          "env": {},
          "shell": false
        }
      ]
    }
    """

    public static func load(
        url: URL,
        source: TaskSource,
        fileManager: FileManager = .default
    ) -> TasksLayer {
        guard fileManager.fileExists(atPath: url.path) else {
            return .empty(source: source, sourceURL: url, fileExists: false)
        }
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            return TasksLayer(
                source: source,
                sourceURL: url,
                fileExists: true,
                isMalformed: true,
                diagnostics: [TaskDiagnostic(
                    sourceURL: url,
                    source: source,
                    severity: .error,
                    message: error.localizedDescription
                )]
            )
        }

        do {
            let raw = try JSONC.parseObject(from: data)
            return TasksLayer.parse(raw: raw, source: source, sourceURL: url, fileExists: true)
        } catch {
            return TasksLayer(
                source: source,
                sourceURL: url,
                fileExists: true,
                isMalformed: true,
                diagnostics: [TaskDiagnostic(
                    sourceURL: url,
                    source: source,
                    severity: .error,
                    message: error.localizedDescription
                )]
            )
        }
    }

    /// Validates a task list before writing it from the GUI tasks editor.
    public static func validate(_ tasks: [TaskDefinition]) throws -> [TaskDefinition] {
        var normalized: [TaskDefinition] = []
        var seen: Set<String> = []
        for (index, task) in tasks.enumerated() {
            let label = task.label.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !label.isEmpty else { throw TasksSaveError.emptyLabel(index: index) }
            let command = task.command.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !command.isEmpty else { throw TasksSaveError.emptyCommand(label: label) }
            guard seen.insert(label).inserted else { throw TasksSaveError.duplicateLabel(label) }
            let cwd = task.cwd?.trimmingCharacters(in: .whitespacesAndNewlines)
            let cleanedEnv = task.env.reduce(into: [String: String]()) { acc, pair in
                let k = pair.key.trimmingCharacters(in: .whitespacesAndNewlines)
                if !k.isEmpty { acc[k] = pair.value }
            }
            normalized.append(TaskDefinition(
                label: label,
                command: command,
                args: task.args,
                cwd: (cwd?.isEmpty == false) ? cwd : nil,
                env: cleanedEnv,
                shell: task.shell,
                runsInNewWorktree: task.runsInNewWorktree,
                source: task.source
            ))
        }
        return normalized
    }

    private struct EncodableTask: Encodable {
        let label: String
        let command: String
        let args: [String]?
        let cwd: String?
        let env: [String: String]?
        let shell: Bool?
        let worktree: Bool?
    }

    private struct EncodableFile: Encodable {
        let version: Int
        let tasks: [EncodableTask]
    }

    /// Serializes tasks to clean pretty-printed JSON (`version: 1`, `tasks: [...]`).
    public static func encode(_ tasks: [TaskDefinition]) throws -> Data {
        let valid = try validate(tasks)
        let payload = EncodableFile(
            version: 1,
            tasks: valid.map { task in
                EncodableTask(
                    label: task.label,
                    command: task.command,
                    args: task.args.isEmpty ? nil : task.args,
                    cwd: task.cwd,
                    env: task.env.isEmpty ? nil : task.env,
                    shell: task.shell ? true : nil,
                    worktree: task.runsInNewWorktree ? true : nil
                )
            }
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        var data = try encoder.encode(payload)
        data.append(0x0A)
        return data
    }

    /// Writes tasks to `url` atomically, creating `.pre/` when `createPreFolder` is given.
    /// Refuses to overwrite an existing malformed file unless `allowOverwriteMalformed` is true.
    public static func save(
        _ tasks: [TaskDefinition],
        to url: URL,
        source: TaskSource,
        createPreFolder: URL? = nil,
        keepOutOfGit: Bool = true,
        allowOverwriteMalformed: Bool = false,
        fileManager: FileManager = .default
    ) throws {
        if !allowOverwriteMalformed, fileManager.fileExists(atPath: url.path) {
            let existing = load(url: url, source: source, fileManager: fileManager)
            if existing.isMalformed {
                throw TasksSaveError.malformedExistingFile(url)
            }
        }
        let data = try encode(tasks)
        if let mainFolder = createPreFolder {
            try PreFolder.prepare(main: mainFolder, keepOutOfGit: keepOutOfGit, fileManager: fileManager)
        } else {
            try fileManager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        }
        try data.write(to: url, options: .atomic)
    }

    public static func ensureExists(
        at url: URL,
        template: String = exampleTemplate,
        createPreFolder: URL? = nil,
        keepOutOfGit: Bool = true,
        overwrite: Bool = false,
        fileManager: FileManager = .default
    ) throws {
        if !overwrite, fileManager.fileExists(atPath: url.path) { return }
        if let mainFolder = createPreFolder {
            try PreFolder.prepare(main: mainFolder, keepOutOfGit: keepOutOfGit, fileManager: fileManager)
        } else {
            try fileManager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        }
        let text = template.hasSuffix("\n") ? template : template + "\n"
        try Data(text.utf8).write(to: url, options: .atomic)
    }
}

/// Variable context captured from the active window when launching a task.
public struct TaskVariables: Equatable, Sendable {
    public let workspaceRoot: URL
    /// Absolute URL of the active editor file (may be in a reference folder).
    public let file: URL?
    /// 1-based cursor line in `file`.
    public let line: Int?
    /// 1-based cursor column in `file`.
    public let column: Int?
    /// Non-empty selected text in `file`, or nil when nothing is selected.
    public let selection: String?

    public init(
        workspaceRoot: URL,
        file: URL? = nil,
        line: Int? = nil,
        column: Int? = nil,
        selection: String? = nil
    ) {
        self.workspaceRoot = FileNode.canonical(workspaceRoot)
        self.file = file.map(FileNode.canonical)
        self.line = line
        self.column = column
        self.selection = selection.flatMap { $0.isEmpty ? nil : $0 }
    }

    /// The same variables for a copy of the workspace at `folder`: the root, and the current
    /// file when it lies inside the workspace, point into the copy.
    public func relocated(to folder: URL) -> TaskVariables {
        let root = workspaceRoot.path + "/"
        let mapped = file.map { url -> URL in
            guard url.path.hasPrefix(root) else { return url }
            return folder.appending(path: String(url.path.dropFirst(root.count)))
        }
        return TaskVariables(workspaceRoot: folder, file: mapped, line: line, column: column, selection: selection)
    }

    public func value(for name: String) -> String? {
        switch name {
        case "workspaceRoot": workspaceRoot.path
        case "file": file?.path
        case "line": line.map(String.init)
        case "column": column.map(String.init)
        case "selection": selection
        default: nil
        }
    }

    public static let knownNames: Set<String> = ["workspaceRoot", "file", "line", "column", "selection"]
    public static let orderedNames: [String] = ["workspaceRoot", "file", "line", "column", "selection"]
}

public enum TaskResolutionError: Error, Equatable, LocalizedError, Sendable {
    case unsetVariables([String])
    case missingWorkingDirectory(String)
    case missingExecutable(command: String, searchedPath: String)

    public var errorDescription: String? {
        switch self {
        case .unsetVariables(let names):
            let joined = names.joined(separator: ", ")
            if names == ["${selection}"] {
                return "This task requires ${selection}, but no text is selected."
            }
            if names.contains("${file}") || names.contains("${line}") || names.contains("${column}") {
                return "This task requires \(joined), but no file editor is active."
            }
            return "This task requires unset variable(s): \(joined)."
        case .missingWorkingDirectory(let path):
            return "Working directory does not exist: \(path)"
        case .missingExecutable(let command, _):
            return "Executable not found: “\(command)”. Check your PATH in Settings › Environment or the task command."
        }
    }
}

/// Ready-to-launch command produced by `TaskResolver`.
public struct ResolvedTaskLaunch: Equatable, Sendable {
    public let launch: TerminalLaunch
    /// Human-readable exact command shown in confirmation dialogs and build headers.
    public let displayCommand: String
    public let workingDirectory: URL
    public let environmentAdditions: [String: String]
    public let usesShell: Bool
    /// The executable found on the search path, for a task that runs directly. Trust covers it,
    /// so a different binary under the same name asks again.
    public let executable: String?

    public init(
        launch: TerminalLaunch,
        displayCommand: String,
        workingDirectory: URL,
        environmentAdditions: [String: String],
        usesShell: Bool,
        executable: String? = nil
    ) {
        self.launch = launch
        self.displayCommand = displayCommand
        self.workingDirectory = workingDirectory
        self.environmentAdditions = environmentAdditions
        self.usesShell = usesShell
        self.executable = executable
    }
}

/// Substitutes task variables after parsing, resolves working directory and executable,
/// and prepares a direct (`shell: false`) or shell (`shell: true`) `TerminalLaunch`.
public enum TaskResolver {
    /// Builds a `RemoteTaskSpec` for running `task` inside `remoteWorktreePath` on a host.
    /// `${workspaceRoot}` and workspace-local `${file}` variables relocate into the remote copy;
    /// `cwd` must remain inside the remote worktree.
    public static func remoteSpec(
        _ task: TaskDefinition,
        variables: TaskVariables,
        repositoryRoot: URL,
        remoteWorktreePath: String
    ) throws -> RemoteTaskSpec {
        let localRepo = FileNode.canonical(repositoryRoot).path
        let localWorkspace = FileNode.canonical(variables.workspaceRoot).path
        guard localWorkspace == localRepo || localWorkspace.hasPrefix(localRepo + "/") else {
            throw TaskResolutionError.missingWorkingDirectory(localWorkspace)
        }
        let workspaceRel = String(localWorkspace.dropFirst(localRepo.count))
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let trimmedRemote = remoteWorktreePath.hasSuffix("/") && remoteWorktreePath.count > 1
            ? String(remoteWorktreePath.dropLast()) : remoteWorktreePath
        let remoteWorkspacePath = workspaceRel.isEmpty ? trimmedRemote : trimmedRemote + "/" + workspaceRel
        let remoteWorkspaceURL = URL(fileURLWithPath: remoteWorkspacePath, isDirectory: true)

        let relocated = variables.relocated(to: remoteWorkspaceURL)
        var missing: [String] = []

        let cwdTemplate = task.cwd ?? "."
        let substitutedCwd = substitute(cwdTemplate, variables: relocated, shellQuote: false, missing: &missing)
        let resolvedCwdURL = resolveWorkingDirectory(substitutedCwd, workspaceRoot: remoteWorkspaceURL, homeDirectory: "~")
        let resolvedCwdPath = resolvedCwdURL.standardizedFileURL.path
        guard resolvedCwdPath == trimmedRemote || resolvedCwdPath.hasPrefix(trimmedRemote + "/") else {
            throw TaskResolutionError.missingWorkingDirectory(substitutedCwd)
        }
        let relativeCWD: String?
        if resolvedCwdPath == trimmedRemote {
            relativeCWD = nil
        } else {
            relativeCWD = String(resolvedCwdPath.dropFirst(trimmedRemote.count + 1))
        }

        var envAdditions: [String: String] = [:]
        for key in task.env.keys.sorted() {
            guard let rawValue = task.env[key] else { continue }
            envAdditions[key] = substitute(rawValue, variables: relocated, shellQuote: false, missing: &missing)
        }

        let resolvedCommand: String
        let resolvedArgs: [String]
        if task.shell {
            resolvedCommand = substitute(task.command, variables: relocated, shellQuote: true, missing: &missing)
            resolvedArgs = task.args.map { substitute($0, variables: relocated, shellQuote: false, missing: &missing) }
        } else {
            resolvedCommand = substitute(task.command, variables: relocated, shellQuote: false, missing: &missing)
            resolvedArgs = task.args.map { substitute($0, variables: relocated, shellQuote: false, missing: &missing) }
        }

        if !missing.isEmpty {
            throw TaskResolutionError.unsetVariables(missing)
        }

        return RemoteTaskSpec(
            label: task.label,
            command: resolvedCommand,
            args: resolvedArgs,
            cwd: relativeCWD,
            env: envAdditions,
            shell: task.shell
        )
    }

    public static func resolve(
        _ task: TaskDefinition,
        variables: TaskVariables,
        environment: [String: String],
        fallbackShell: String = "/bin/zsh",
        homeDirectory: String = NSHomeDirectory(),
        fileManager: FileManager = .default,
        resolvesExecutable: Bool = true
    ) throws -> ResolvedTaskLaunch {
        var missing: [String] = []

        // Resolve working directory relative to workspaceRoot (expanding ~).
        let cwdTemplate = task.cwd ?? "."
        let substitutedCwd = substitute(cwdTemplate, variables: variables, shellQuote: false, missing: &missing)
        let resolvedCwd = resolveWorkingDirectory(
            substitutedCwd,
            workspaceRoot: variables.workspaceRoot,
            homeDirectory: homeDirectory
        )

        // Resolve environment additions.
        var envAdditions: [String: String] = [:]
        for key in task.env.keys.sorted() {
            guard let rawValue = task.env[key] else { continue }
            envAdditions[key] = substitute(rawValue, variables: variables, shellQuote: false, missing: &missing)
        }

        // Resolve command & arguments.
        let resolvedCommand: String
        let resolvedArgs: [String]
        if task.shell {
            resolvedCommand = substitute(task.command, variables: variables, shellQuote: true, missing: &missing)
            resolvedArgs = task.args.map { substitute($0, variables: variables, shellQuote: false, missing: &missing) }
        } else {
            resolvedCommand = substitute(task.command, variables: variables, shellQuote: false, missing: &missing)
            resolvedArgs = task.args.map { substitute($0, variables: variables, shellQuote: false, missing: &missing) }
        }

        if !missing.isEmpty {
            throw TaskResolutionError.unsetVariables(missing)
        }

        var isDir: ObjCBool = false
        guard fileManager.fileExists(atPath: resolvedCwd.path, isDirectory: &isDir), isDir.boolValue else {
            throw TaskResolutionError.missingWorkingDirectory(resolvedCwd.path)
        }

        let mergedEnv = environment.merging(envAdditions) { $1 }

        if task.shell {
            let fullCommand = resolvedArgs.isEmpty
                ? resolvedCommand
                : resolvedCommand + " " + TerminalLaunch.quote(resolvedArgs)
            let launch = TerminalLaunch.command(
                fullCommand,
                environment: mergedEnv,
                workingDirectory: resolvedCwd,
                fallbackShell: fallbackShell
            )
            return ResolvedTaskLaunch(
                launch: launch,
                displayCommand: fullCommand,
                workingDirectory: resolvedCwd,
                environmentAdditions: envAdditions,
                usesShell: true
            )
        } else if !resolvesExecutable {
            // An execution host finds the program on its own search path.
            let launch = TerminalLaunch.direct(
                executable: resolvedCommand,
                arguments: resolvedArgs,
                environment: mergedEnv,
                workingDirectory: resolvedCwd,
                fallbackShell: fallbackShell
            )
            return ResolvedTaskLaunch(
                launch: launch,
                displayCommand: TerminalLaunch.quote([resolvedCommand] + resolvedArgs),
                workingDirectory: resolvedCwd,
                environmentAdditions: envAdditions,
                usesShell: false
            )
        } else {
            guard let executableURL = ShellEnvironment.resolveExecutable(
                named: resolvedCommand,
                in: mergedEnv,
                workingDirectory: resolvedCwd,
                homeDirectory: homeDirectory,
                fileManager: fileManager
            ) else {
                throw TaskResolutionError.missingExecutable(
                    command: resolvedCommand,
                    searchedPath: mergedEnv["PATH"] ?? ""
                )
            }
            let launch = TerminalLaunch.direct(
                executable: executableURL.path,
                arguments: resolvedArgs,
                environment: mergedEnv,
                workingDirectory: resolvedCwd,
                fallbackShell: fallbackShell
            )
            let display = TerminalLaunch.quote([executableURL.path] + resolvedArgs)
            return ResolvedTaskLaunch(
                launch: launch,
                displayCommand: display,
                workingDirectory: resolvedCwd,
                environmentAdditions: envAdditions,
                usesShell: false,
                executable: executableURL.path
            )
        }
    }

    /// Substitutes `${workspaceRoot}`, `${file}`, `${line}`, `${column}`, `${selection}` in `template`.
    /// Unknown `${...}` expressions are left untouched (e.g. shell env vars when `shell: true`).
    public static func substitute(
        _ template: String,
        variables: TaskVariables,
        shellQuote: Bool,
        missing: inout [String]
    ) -> String {
        var result = ""
        result.reserveCapacity(template.count)
        var index = template.startIndex
        while index < template.endIndex {
            if template[index] == "$",
               let next = template.index(index, offsetBy: 1, limitedBy: template.endIndex),
               next < template.endIndex, template[next] == "{",
               let close = template[next...].firstIndex(of: "}") {
                let nameStart = template.index(after: next)
                let name = String(template[nameStart..<close])
                if TaskVariables.knownNames.contains(name) {
                    if let value = variables.value(for: name) {
                        result += shellQuote ? TerminalLaunch.quote([value]) : value
                    } else {
                        let token = "${\(name)}"
                        if !missing.contains(token) { missing.append(token) }
                    }
                    index = template.index(after: close)
                    continue
                }
            }
            result.append(template[index])
            index = template.index(after: index)
        }
        return result
    }

    static func resolveWorkingDirectory(_ raw: String, workspaceRoot: URL, homeDirectory: String) -> URL {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed == "." { return FileNode.canonical(workspaceRoot) }
        let expanded: String
        let home = homeDirectory.hasSuffix("/") ? String(homeDirectory.dropLast()) : homeDirectory
        if trimmed == "~" {
            expanded = home
        } else if trimmed.hasPrefix("~/") {
            expanded = home + String(trimmed.dropFirst())
        } else {
            expanded = trimmed
        }
        if expanded.hasPrefix("/") {
            return FileNode.canonical(URL(fileURLWithPath: expanded))
        }
        return FileNode.canonical(workspaceRoot.appendingPathComponent(expanded))
    }
}

/// Where a task runs. Trust is scoped to it: approving a task on This Mac approves nothing on a
/// host, and the reverse.
public enum TaskHost: Hashable, Codable, Sendable {
    case thisMac
    /// An execution host from Settings › Hosts, by profile ID.
    case remote(id: UUID, name: String)

    public var displayName: String {
        switch self {
        case .thisMac: "This Mac"
        case .remote(_, let name): name
        }
    }

    /// Stable across renames.
    var trustKey: String {
        switch self {
        case .thisMac: "this-mac"
        case .remote(let id, _): "host:" + id.uuidString
        }
    }
}

/// Remembers user approval for workspace-supplied and detected tasks (stored in Application
/// Support, never inside `.pre/`). An approval covers one project, one host and one resolved
/// command: changing the task's command, args, cwd, env or shell, or the executable its command
/// resolves to, asks again with the resolved command.
public struct TaskTrustStore: Equatable, Codable, Sendable {
    public static let fileName = "trusted-tasks.json"
    public private(set) var approved: [String: String] = [:]

    public init(approved: [String: String] = [:]) {
        self.approved = approved
    }

    public static func defaultURL(applicationSupport: URL = .applicationSupportDirectory) -> URL {
        AppSupport.folder(applicationSupport: applicationSupport)
            .appending(path: fileName, directoryHint: .notDirectory)
    }

    /// `executable` is the resolved executable (`ResolvedTaskLaunch.executable`); nil for a shell
    /// task, or a host that resolves it itself.
    public func isTrusted(_ task: TaskDefinition, executable: String?, host: TaskHost, workspaceRoot: URL) -> Bool {
        guard task.source.requiresTrust else { return true }
        return approved[Self.key(label: task.label, host: host, workspaceRoot: workspaceRoot)]
            == Self.fingerprint(task, executable: executable)
    }

    public mutating func trust(_ task: TaskDefinition, executable: String?, host: TaskHost, workspaceRoot: URL) {
        guard task.source.requiresTrust else { return }
        approved[Self.key(label: task.label, host: host, workspaceRoot: workspaceRoot)] = Self.fingerprint(task, executable: executable)
    }

    public static func load(from url: URL) -> TaskTrustStore {
        guard let data = try? Data(contentsOf: url),
              let store = try? JSONDecoder().decode(TaskTrustStore.self, from: data) else {
            return TaskTrustStore()
        }
        return store
    }

    public func save(to url: URL, fileManager: FileManager = .default) throws {
        try fileManager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try encoder.encode(self).write(to: url, options: .atomic)
    }

    private static func key(label: String, host: TaskHost, workspaceRoot: URL) -> String {
        FileNode.canonical(workspaceRoot).path + "\n" + host.trustKey + "\n" + label
    }

    private static func fingerprint(_ task: TaskDefinition, executable: String?) -> String {
        guard let executable else { return task.trustFingerprint }
        let digest = SHA256.hash(data: Data((task.trustFingerprint + "\0" + executable).utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }
}
