import Foundation
import PreExecution

/// `GitService` on the host's `git` executable (Mac, and later Pre Server). Builds every
/// argument list itself and parses Git's machine-readable output; the caller only runs the
/// process, so the Mac app keeps its own process runner and login-shell environment.
public struct HostGitService: GitService {
    /// Runs `git` in `root` with these arguments (already including `--literal-pathspecs`) and
    /// `stdin`, using `HostGitService.environment(write:)`.
    public typealias Run = @Sendable (_ arguments: [String], _ stdin: Data?, _ write: Bool) async -> ProcessOutput

    public let root: URL
    private let run: Run
    /// The directories searched for filter programs such as `git-lfs`, colon-separated.
    private let searchPath: @Sendable () async -> String

    public init(root: URL, searchPath: @escaping @Sendable () async -> String = { ProcessInfo.processInfo.environment["PATH"] ?? "" },
                run: @escaping Run) {
        self.root = root
        self.run = run
        self.searchPath = searchPath
    }

    /// Reads never prompt or take optional locks; writes never prompt or wait for an editor.
    public static func environment(write: Bool) -> [String: String] {
        write ? ["GIT_TERMINAL_PROMPT": "0", "LC_ALL": "C", "GIT_EDITOR": "true"] : GitRead.environment
    }

    /// Git's message from a failed run: stderr, else stdout, else the exit.
    public static func message(_ output: ProcessOutput, _ args: [String] = []) -> String {
        [output.stderrText, output.stdoutText].map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty } ?? "git \(args.first ?? "") failed (\(output.outcome))."
    }

    // MARK: Limitations

    public func limitations() async -> [String] {
        await missingFilterPrograms().map { "Filter program not installed: \($0)" }
    }

    private func refuseIfLimited() async throws {
        if let first = await limitations().first { throw GitServiceError.refused(first) }
    }

    /// Filters configured for attributes whose program isn't installed, such as `lfs` without
    /// git-lfs. Host Git would fail partway, or with `filter.<name>.required`, even on `status`.
    private func missingFilterPrograms() async -> [String] {
        // As embedded Git does: info/attributes, the root file and every tracked .gitattributes.
        var files = [root.appending(path: ".gitattributes")]
        let infoPath = await run(GitRead.arguments(["rev-parse", "--path-format=absolute", "--git-path", "info/attributes"]), nil, false)
        if infoPath.outcome.isSuccess {
            files.append(URL(fileURLWithPath: infoPath.stdoutText.trimmingCharacters(in: .whitespacesAndNewlines)))
        }
        let tracked = await run(GitRead.arguments(["ls-files", "-z"]), nil, false)
        for record in tracked.stdout.split(separator: 0) {
            let path = String(decoding: record, as: UTF8.self)
            if (path as NSString).lastPathComponent == ".gitattributes" { files.append(root.appending(path: path)) }
        }
        var names = Set<Substring>()
        for file in Set(files) {
            guard let attributes = try? String(contentsOf: file, encoding: .utf8) else { continue }
            for word in attributes.split(whereSeparator: \.isWhitespace) where word.hasPrefix("filter=") {
                names.insert(word.dropFirst(7))
            }
        }
        guard !names.isEmpty else { return [] }
        let directories = await searchPath().split(separator: ":")
        var missing: [String] = []
        for name in names.sorted() {
            for key in ["process", "clean", "smudge"] {
                let value = await run(GitRead.arguments(["config", "--get", "filter.\(name).\(key)"]), nil, false).stdoutText
                guard let program = value.split(whereSeparator: \.isWhitespace).first.map(String.init), !program.isEmpty else { continue }
                let found = program.hasPrefix("/") ? FileManager.default.isExecutableFile(atPath: program)
                    : directories.contains { FileManager.default.isExecutableFile(atPath: "\($0)/\(program)") }
                if !found { missing.append("\(name) (\(program))") }
                break
            }
        }
        return missing
    }

    // MARK: Reads

    public func status() async throws -> GitStatus {
        GitStatus(porcelain: try await read(["status", "--porcelain=v2", "-z", "--branch", "-uall"]))
    }

    public func operation() async throws -> GitOperation? {
        let paths = String(decoding: try await read(GitOperation.probeArguments), as: UTF8.self)
            .split(separator: "\n").map(String.init)
        return GitOperation.inProgress(paths: paths) { path in
            FileManager.default.fileExists(atPath: URL(fileURLWithPath: path, relativeTo: root).path)
        }
    }

    public func history(limit: Int) async throws -> [GitHistoryEntry] {
        guard await run(GitRead.arguments(["rev-parse", "--verify", "-q", "HEAD"]), nil, false).outcome.isSuccess else { return [] }
        let fields = try await read(["log", "-n", "\(limit)", "--format=%H%x00%P%x00%s%x00"])
            .split(separator: 0, omittingEmptySubsequences: false).map { String(decoding: $0, as: UTF8.self) }
        return stride(from: 0, to: fields.count - 2, by: 3).map { i in
            GitHistoryEntry(id: fields[i].trimmingCharacters(in: .newlines),
                            parents: fields[i + 1].split(separator: " ").map(String.init), subject: fields[i + 2])
        }
    }

    public func diff(staged: Bool) async throws -> [GitFileDiff] {
        let names = try await read(["diff"] + (staged ? ["--cached"] : []) + ["--name-only", "-z", "--no-renames"])
        var files: [GitFileDiff] = []
        for record in names.split(separator: 0) {
            let path = String(decoding: record, as: UTF8.self)
            files.append(GitFileDiff(path: path, patch: try await patch(path, staged: staged)))
        }
        return files
    }

    public func patch(_ path: String, staged: Bool) async throws -> Data {
        try await read(["diff", "--src-prefix=a/", "--dst-prefix=b/", "--no-relative", "--unified=3",
                        "--no-color", "--no-ext-diff", "--no-textconv", "--no-renames"]
                       + (staged ? ["--cached"] : []) + ["--", path])
    }

    public func branches() async throws -> [GitBranchInfo] {
        let fields = try await read(["for-each-ref", "--format=%(HEAD)%00%(refname:lstrip=2)%00%(upstream:short)%00", "refs/heads/"])
            .split(separator: 0, omittingEmptySubsequences: false).map { String(decoding: $0, as: UTF8.self) }
        return stride(from: 0, to: fields.count - 2, by: 3).map { i in
            GitBranchInfo(name: fields[i + 1], upstream: fields[i + 2].isEmpty ? nil : fields[i + 2],
                          isHead: fields[i].trimmingCharacters(in: .newlines) == "*")
        }
    }

    public func conflicts() async throws -> [GitConflict] {
        var result: [GitConflict] = []
        for record in try await read(["ls-files", "--unmerged", "-z"]).split(separator: 0) {
            let line = String(decoding: record, as: UTF8.self)
            let parts = line.split(separator: "\t", maxSplits: 1)
            let meta = parts[0].split(separator: " ")
            guard parts.count == 2, meta.count == 3, let stage = Int(meta[2]) else { continue }
            let path = String(parts[1])
            let side = GitConflictSide(stage: stage, mode: String(meta[0]), id: String(meta[1]))
            if let last = result.last, last.path.utf8.elementsEqual(path.utf8) {
                result[result.count - 1].sides.append(side)
            } else {
                result.append(GitConflict(path: path, sides: [side]))
            }
        }
        return result
    }

    // MARK: Writes

    public func stage(_ changes: [GitChange]) async throws {
        guard !changes.isEmpty else { return }
        try await write(["add", "--all", "--"] + changes.flatMap { $0.paths(side: $0.worktree) })
    }

    public func unstage(_ changes: [GitChange]) async throws {
        guard !changes.isEmpty else { return }
        let paths = changes.flatMap { $0.paths(side: $0.index) }
        let hasHead = await run(GitRead.arguments(["rev-parse", "--verify", "-q", "HEAD"]), nil, false).outcome.isSuccess
        try await write(hasHead ? ["restore", "--staged", "--"] + paths : ["rm", "--cached", "--quiet", "-r", "--"] + paths)
    }

    public func applyToIndex(_ patch: Data, reverse: Bool) async throws {
        try await write(["apply", "--cached", "--whitespace=nowarn"] + (reverse ? ["-R"] : []) + ["-"], stdin: patch)
    }

    public func discardHunk(_ patch: Data) async throws {
        try await write(["apply", "-R", "--whitespace=nowarn", "-"], stdin: patch)
    }

    public func commit(_ message: String, _ request: GitCommitRequest) async throws -> String {
        if let prepare = request.prepare { try await write(prepare) }
        try await write(request.arguments, stdin: Data(message.utf8), checked: request.prepare == nil)
        return String(decoding: try await read(["rev-parse", "HEAD"]), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public func createBranch(_ name: String) async throws {
        let name = name.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty, !name.hasPrefix("-") else { throw GitServiceError.failed("“\(name)” is not a valid branch name.") }
        try await write(["switch", "--create", name])
    }

    public func switchBranch(_ name: String) async throws {
        try await write(["switch", "--no-guess", "--", name])
    }

    public func discard(_ changes: [GitChange]) async throws {
        let paths = changes.filter { $0.worktree != "?" && !$0.conflicted && $0.worktree != "." }
            .flatMap { $0.paths(side: $0.worktree) }
        guard !paths.isEmpty else { return }
        try await write(["restore", "--worktree", "--"] + paths)
    }

    public func abortOperation() async throws {
        guard let operation = try await operation() else { throw GitServiceError.failed("No merge, rebase or cherry-pick is in progress.") }
        try await write(operation.abortArguments)
    }

    public func continueOperation() async throws {
        guard let operation = try await operation() else { throw GitServiceError.failed("No rebase or cherry-pick is in progress.") }
        guard let args = operation.continueArguments else { throw GitServiceError.failed("A merge concludes with Commit.") }
        try await write(args)
    }

    // MARK: Running

    private func read(_ args: [String]) async throws -> Data {
        let output = await run(GitRead.arguments(args), nil, false)
        guard output.outcome.isSuccess else { throw GitServiceError.failed(Self.message(output, args)) }
        return output.stdout
    }

    /// `checked: false` skips the limitation check when the same write already made it.
    private func write(_ args: [String], stdin: Data? = nil, checked: Bool = true) async throws {
        if checked { try await refuseIfLimited() }
        let output = await run(GitRead.arguments(args), stdin, true)
        guard output.outcome.isSuccess else { throw GitServiceError.failed(Self.message(output, args)) }
    }
}
