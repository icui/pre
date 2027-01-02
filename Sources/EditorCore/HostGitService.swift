import Foundation
import PreExecution

/// `GitService` on the host's `git` executable (Mac, and later Pre Server). Builds every
/// argument list itself and parses Git's machine-readable output; the caller only runs the
/// process, so the Mac app keeps its own process runner and login-shell environment.
public struct HostGitService: GitService, GitWorktrees {
    /// Runs `git` in `root` with these arguments (already including `--literal-pathspecs`),
    /// `stdin` and environment additions.
    public typealias Run = @Sendable (_ arguments: [String], _ stdin: Data?, _ environment: [String: String]) async -> ProcessOutput

    public let root: URL
    private let run: Run
    /// The environment Git runs in, for finding filter programs on `PATH` and the user's `GIT_SSH_COMMAND`.
    private let inherited: @Sendable () async -> [String: String]

    public init(root: URL, environment: @escaping @Sendable () async -> [String: String] = { ProcessInfo.processInfo.environment },
                run: @escaping Run) {
        self.root = root
        self.run = run
        self.inherited = environment
    }

    /// Reads never prompt or take optional locks; writes never prompt or wait for an editor.
    static let readEnvironment = GitRead.environment
    static let writeEnvironment = ["GIT_TERMINAL_PROMPT": "0", "LC_ALL": "C", "GIT_EDITOR": "true"]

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
        let infoPath = await run(GitRead.arguments(["rev-parse", "--path-format=absolute", "--git-path", "info/attributes"]), nil, Self.readEnvironment)
        if infoPath.outcome.isSuccess {
            files.append(URL(fileURLWithPath: infoPath.stdoutText.trimmingCharacters(in: .whitespacesAndNewlines)))
        }
        let tracked = await run(GitRead.arguments(["ls-files", "-z"]), nil, Self.readEnvironment)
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
        let directories = (await inherited()["PATH"] ?? "").split(separator: ":")
        var missing: [String] = []
        for name in names.sorted() {
            for key in ["process", "clean", "smudge"] {
                let value = await run(GitRead.arguments(["config", "--get", "filter.\(name).\(key)"]), nil, Self.readEnvironment).stdoutText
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
        // Relative paths are relative to the root; `relativeTo:` would drop its last component
        // when the URL lacks a trailing slash.
        return GitOperation.inProgress(paths: paths) { path in
            FileManager.default.fileExists(atPath: path.hasPrefix("/") ? path : root.appending(path: path).path)
        }
    }

    public func history(limit: Int, skip: Int, path: String?) async throws -> [GitHistoryEntry] {
        guard await head() != nil else { return [] }
        let fields = try await read(["log", "-n", "\(limit)", "--skip=\(skip)", "--format=%H%x00%P%x00%s%x00%an%x00%at%x00", "HEAD", "--"]
                                    + (path.map { [$0] } ?? []))
            .split(separator: 0, omittingEmptySubsequences: false).map { String(decoding: $0, as: UTF8.self) }
        return stride(from: 0, to: fields.count - 4, by: 5).map { i in
            GitHistoryEntry(id: fields[i].trimmingCharacters(in: .newlines),
                            parents: fields[i + 1].split(separator: " ").map(String.init), subject: fields[i + 2],
                            author: fields[i + 3], date: Date(timeIntervalSince1970: TimeInterval(fields[i + 4]) ?? 0))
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

    public func displayPatch(_ source: GitPatchSource) async throws -> Data {
        // Explicit prefixes, renames and format, so the user's diff and log settings can't change them.
        let options = ["--no-color", "--no-ext-diff", "--no-textconv", "--src-prefix=a/", "--dst-prefix=b/", "-M"]
        switch source {
        case .staged(let path, let original), .unstaged(let path, let original):
            let staged = if case .staged = source { true } else { false }
            return try await read(["diff", "--no-relative", "--unified=3"] + options + (staged ? ["--cached"] : [])
                                  + ["--"] + [original, path].compactMap { $0 })
        case .untracked(let path):
            return try await newFilePatch(path, options)
        case .sinceHead(let path, let original, let untracked):
            if untracked { return try await newFilePatch(path, options) }
            guard await head() != nil else { return try await newFilePatch(path, options) }
            return try await read(["diff", "--no-relative", "--unified=3"] + options + ["HEAD", "--"] + [original, path].compactMap { $0 })
        case .commit(let id):
            return try await read(["show", "--pretty=medium", "--date=default"] + options + [try GitName.checked(id, "commit"), "--"])
        case .branch(let path, let original, let base, let branch):
            return try await read(GitBranchDiff.patchArguments(base: try GitName.checked(base, "base"), branch: try GitName.checked(branch, "branch"),
                                                               file: .init(path: path, original: original, status: "M")))
        }
    }

    /// A file as new, against nothing. `--no-index` exits 1 when there is a difference.
    private func newFilePatch(_ path: String, _ options: [String]) async throws -> Data {
        let args = ["diff", "--no-index"] + options.filter { $0 != "-M" } + ["--", "/dev/null", path]
        let output = await run(GitRead.arguments(args), nil, Self.readEnvironment)
        guard output.outcome.isSuccess || output.outcome == .exited(1) else { throw GitServiceError.failed(Self.message(output, args)) }
        return output.stdout
    }

    public func branches() async throws -> [GitBranchInfo] {
        let fields = try await read(["for-each-ref", "--format=%(HEAD)%00%(refname:lstrip=2)%00%(upstream:short)%00", "refs/heads/"])
            .split(separator: 0, omittingEmptySubsequences: false).map { String(decoding: $0, as: UTF8.self) }
        return stride(from: 0, to: fields.count - 2, by: 3).map { i in
            GitBranchInfo(name: fields[i + 1], upstream: fields[i + 2].isEmpty ? nil : fields[i + 2],
                          isHead: fields[i].trimmingCharacters(in: .newlines) == "*")
        }
    }

    public func branchBase(_ branch: String) async throws -> String? {
        // Exits 1 without one.
        let output = await run(GitRead.arguments(["config", "--get", GitBranch.baseKey(branch)]), nil, Self.readEnvironment)
        let base = output.stdoutText.trimmingCharacters(in: .newlines)
        return output.outcome.isSuccess && !base.isEmpty ? base : nil
    }

    public func setBranchBase(_ base: String?, for branch: String) async throws {
        let key = GitBranch.baseKey(branch)
        try await write(base.map { ["config", "--local", key, $0] } ?? ["config", "--local", "--unset", key])
    }

    public func aheadBehind(base: String) async throws -> (ahead: Int, behind: Int) {
        let args = ["rev-list", "--left-right", "--count", "HEAD...refs/heads/" + base, "--"]
        let counts = String(decoding: try await read(args), as: UTF8.self).split(whereSeparator: \.isWhitespace).compactMap { Int($0) }
        guard counts.count == 2 else { throw GitServiceError.failed("Git couldn’t compare the branch with “\(base)”.") }
        return (counts[0], counts[1])
    }

    /// Only a default for the branch menu, so a failure doesn't fail the write it follows.
    private func recordBase(_ base: String?, of branch: String) async {
        guard let base else { return }
        try? await write(["config", GitBranch.baseKey(branch), base], checked: false)
    }

    private func currentBranch() async -> String? {
        guard let ref = try? await read(["symbolic-ref", "--quiet", "HEAD"]) else { return nil }
        let name = String(decoding: ref, as: UTF8.self).trimmingCharacters(in: .newlines), prefix = "refs/heads/"
        return name.hasPrefix(prefix) ? String(name.dropFirst(prefix.count)) : nil
    }

    public func remotes() async throws -> [String] {
        GitRemote.remotes(String(decoding: try await read(["remote"]), as: UTF8.self))
    }

    public func branchRefs() async throws -> [GitBranchRef] {
        let fields = try await read(["for-each-ref", "--format=%(refname)%00%(objectname)%00", "refs/heads/", "refs/remotes/"])
            .split(separator: 0, omittingEmptySubsequences: false).map { String(decoding: $0, as: UTF8.self) }
        return stride(from: 0, to: fields.count - 1, by: 2).compactMap { i in
            let name = fields[i].trimmingCharacters(in: .newlines)
            guard !(name.hasPrefix("refs/remotes/") && name.hasSuffix("/HEAD")) else { return nil }
            return GitBranchRef(name: name, commit: fields[i + 1])
        }
    }

    public func remoteHead(_ remote: String) async throws -> String? {
        let ref = "refs/remotes/\(try GitName.checked(remote, "remote"))/HEAD"
        let output = await run(GitRead.arguments(["symbolic-ref", "-q", ref]), nil, Self.readEnvironment)
        let target = output.stdoutText.trimmingCharacters(in: .whitespacesAndNewlines)
        return output.outcome.isSuccess && !target.isEmpty ? target : nil
    }

    public func compareBranch(base: String, branch: String) async throws -> GitBranchComparison {
        let base = try GitName.checked(base, "base"), branch = try GitName.checked(branch, "branch")
        let baseCommit = String(decoding: try await read(["rev-parse", "--verify", "-q", base + "^{commit}"]), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let files = GitBranchDiff.parseNameStatus(try await read(GitBranchDiff.nameStatusArguments(base: base, branch: branch)))
        let stats = GitLineStat.parse(numstatZ: try await read(GitBranchDiff.numstatArguments(base: base, branch: branch)))
        let count = String(decoding: try await read(["rev-list", "--count", base + ".." + branch, "--"]), as: UTF8.self)
        return GitBranchComparison(baseCommit: baseCommit, files: files, stats: stats,
                                   commitCount: Int(count.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0)
    }

    public func commitDetail(_ id: String) async throws -> GitCommitDetail {
        let id = try GitName.checked(id, "commit")
        let fields = try await read(["log", "-1", "--format=%H%x00%P%x00%an <%ae>%x00%at%x00%B", id, "--"])
            .split(separator: 0, maxSplits: 4, omittingEmptySubsequences: false).map { String(decoding: $0, as: UTF8.self) }
        guard fields.count == 5 else { throw GitServiceError.failed("Couldn’t read commit \(id).") }
        return GitCommitDetail(id: fields[0], parents: fields[1].split(separator: " ").map(String.init),
                               message: fields[4].trimmingCharacters(in: .whitespacesAndNewlines),
                               author: fields[2], date: Date(timeIntervalSince1970: TimeInterval(fields[3]) ?? 0))
    }

    public func summary(_ source: GitSummarySource) async throws -> GitChangeSummary {
        let range: [String]
        switch source {
        case .staged:
            range = ["--cached"]
        case .sinceHead:
            range = await head() != nil ? ["HEAD"] : ["--cached"]
        case .sinceParent(let staged):
            range = (staged ? ["--cached"] : []) + [try await parentOrEmptyTree("HEAD")]
        case .commit(let id):
            let id = try GitName.checked(id, "commit")
            range = [try await parentOrEmptyTree(id), id]
        case .commits(let from, let to):
            range = [try GitName.checked(from, "commit"), try GitName.checked(to, "commit")]
        }
        let options = ["--no-color", "--no-ext-diff", "--no-textconv", "--src-prefix=a/", "--dst-prefix=b/", "--no-relative", "-M"]
        let files = GitBranchDiff.parseNameStatus(try await read(["diff"] + options + ["--name-status", "-z"] + range + ["--"]))
        let patch = try await read(["diff"] + options + ["--unified=1"] + range + ["--"])
        return GitChangeSummary(files: files.sorted { $0.path.utf8.lexicographicallyPrecedes($1.path.utf8) }, patch: patch)
    }

    /// `id`'s first parent, or the empty tree for a root commit.
    private func parentOrEmptyTree(_ id: String) async throws -> String {
        let parent = await run(GitRead.arguments(["rev-parse", "--verify", "-q", id + "^1^{commit}"]), nil, Self.readEnvironment)
        if parent.outcome.isSuccess { return parent.stdoutText.trimmingCharacters(in: .whitespacesAndNewlines) }
        return String(decoding: try await read(["hash-object", "-t", "tree", "/dev/null"]), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// HEAD's commit, or nil on an unborn branch.
    private func head() async -> String? {
        let output = await run(GitRead.arguments(["rev-parse", "--verify", "-q", "HEAD"]), nil, Self.readEnvironment)
        return output.outcome.isSuccess ? output.stdoutText.trimmingCharacters(in: .whitespacesAndNewlines) : nil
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

    public func lineStats(staged: Bool) async throws -> [String: GitLineStat] {
        GitLineStat.parse(numstatZ: try await read(["diff"] + (staged ? ["--cached"] : []) + ["--numstat", "-z"]))
    }

    public func ignored(_ paths: Set<String>) async throws -> Set<String> {
        guard !paths.isEmpty else { return [] }
        let output = try await read(["ls-files", "-z", "--others", "--ignored", "--exclude-standard", "--"] + paths.sorted())
        return Set(output.split(separator: 0).map { String(decoding: $0, as: UTF8.self) })
    }

    public func mergeMessage() async throws -> String? {
        let path = String(decoding: try await read(["rev-parse", "--git-path", "MERGE_MSG"]), as: UTF8.self)
            .trimmingCharacters(in: .newlines)
        let file = path.hasPrefix("/") ? URL(fileURLWithPath: path) : root.appending(path: path)
        return (try? String(contentsOf: file, encoding: .utf8)).map(GitOperation.mergeMessage)
    }

    /// The repository whose working tree contains `folder`, or nil when there is none. `run`
    /// runs Git in `folder`. Other failures throw Git's message.
    public static func repositoryRoot(containing folder: URL, run: Run) async throws -> URL? {
        let output = await run(GitRead.arguments(["rev-parse", "--show-toplevel"]), nil, readEnvironment)
        guard output.outcome.isSuccess else {
            if output.stderrText.contains("not a git repository") { return nil }
            throw GitServiceError.failed(message(output))
        }
        return URL(filePath: output.stdoutText.trimmingCharacters(in: .newlines))
    }

    // MARK: Writes

    public func stage(_ changes: [GitChange]) async throws {
        guard !changes.isEmpty else { return }
        try await write(["add", "--all", "--"] + changes.flatMap { $0.paths(side: $0.worktree) })
    }

    public func unstage(_ changes: [GitChange]) async throws {
        guard !changes.isEmpty else { return }
        let paths = changes.flatMap { $0.paths(side: $0.index) }
        try await write(await head() != nil ? ["restore", "--staged", "--"] + paths : ["rm", "--cached", "--quiet", "-r", "--"] + paths)
    }

    public func applyToIndex(_ patch: Data, reverse: Bool) async throws {
        try await write(["apply", "--cached", "--whitespace=nowarn"] + (reverse ? ["-R"] : []) + ["-"], stdin: patch)
    }

    public func discardHunk(_ patch: Data) async throws {
        try await write(["apply", "-R", "--whitespace=nowarn", "-"], stdin: patch)
    }

    public func commit(_ message: String, _ request: GitCommitRequest) async throws -> String {
        if let prepare = request.prepare { try await write(prepare) }
        let before = await head()
        do {
            try await write(request.arguments, stdin: Data(message.utf8), checked: request.prepare == nil)
        } catch let error as GitServiceError {
            // Git reported a failure; if HEAD moved anyway, the commit was made.
            guard case .failed = error, let after = await head(), after != before else { throw error }
            return after
        }
        guard let made = await head() else { throw GitServiceError.failed("The commit didn’t move HEAD.") }
        return made
    }

    public func undoCommit(previous: String?) async throws {
        if let previous {
            try await write(["reset", "--soft", try GitName.checked(previous, "commit")], checked: false)
        } else {
            try await write(["update-ref", "-d", "HEAD"], checked: false)
        }
    }

    public func revertTo(_ commit: String) async throws {
        try await write(["restore", "--source=\(try GitName.checked(commit, "commit"))", "--staged", "--worktree", "--", "."])
    }

    public func createBranch(_ name: String, at startPoint: String?) async throws {
        let name = try GitName.checked(name, "branch name")
        let start = try startPoint.map { try GitName.checked($0, "commit") }
        let base = start == nil ? await currentBranch() : nil
        try await write(["switch", "--no-overwrite-ignore", "--create", name] + (start.map { [$0] } ?? []))
        await recordBase(base, of: name)
    }

    public func deleteBranch(_ name: String, force: Bool) async throws {
        do {
            try await write(["branch", force ? "-D" : "-d", "--", name], checked: false)
        } catch GitServiceError.failed(let message) where !force && message.contains("is not fully merged") {
            throw GitServiceError.unmerged(message)
        }
    }

    public func merge(_ branch: String) async throws {
        let branch = try GitName.checked(branch, "branch name")
        guard let ref = await sharedWithTag(branch) else {
            try await checkUntracked(merging: branch)
            return try await write(["merge", "--no-edit", branch])
        }
        try await checkUntracked(merging: ref)
        // Git would put the whole ref in its own message.
        let target = await currentBranch() ?? "HEAD"
        try await write(["merge", "--no-edit", "-m", "Merge branch '\(branch)'" + (["main", "master"].contains(target) ? "" : " into \(target)"), ref])
    }

    /// The full ref of local branch `name` when a tag has that name too, as Git then takes the tag.
    private func sharedWithTag(_ name: String) async -> String? {
        for ref in ["refs/tags/" + name, "refs/heads/" + name] {
            guard await run(GitRead.arguments(["show-ref", "--verify", "--quiet", ref]), nil, Self.readEnvironment).outcome.isSuccess else { return nil }
        }
        return "refs/heads/" + name
    }

    public func mergeCommit(_ commit: String, message: String) async throws {
        let commit = try GitName.checked(commit, "commit")
        try await checkUntracked(merging: commit)
        try await write(["merge", "--no-edit", "-m", message, commit])
    }

    private func checkUntracked(merging revision: String) async throws {
        // Without a common commit, Git has its own answer.
        guard let found = try? await read(["merge-base", "HEAD", revision]) else { return }
        let base = String(decoding: found, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        func fields(_ args: [String]) async throws -> [String] {
            try await read(["diff", "--no-renames", "-z"] + args + [revision, "--"]).split(separator: 0).map { String(decoding: $0, as: UTF8.self) }
        }
        let changes = try await fields(["--name-status", "HEAD"]), incoming = Set(try await fields(["--name-only", base]))
        try BranchTransferGit.checkUntracked(stride(from: 0, to: changes.count - 1, by: 2).map { (changes[$0 + 1], changes[$0].first ?? "M") }, incoming: incoming, at: root.path)
    }

    public func cherryPick(_ ref: String) async throws {
        let ref = try GitName.checked(ref, "commit or branch")
        try await write(["cherry-pick", await sharedWithTag(ref) ?? ref])
    }

    public func switchBranch(_ name: String) async throws {
        // Git otherwise replaces ignored files, such as .env, without a word.
        try await write(["switch", "--no-guess", "--no-overwrite-ignore", "--", name])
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

    public func takeConflictSide(_ change: GitChange, _ choice: GitConflictChoice) async throws {
        let deleted = (choice == .ours ? change.index : change.worktree) == "D"
        try await write(deleted ? ["rm", "--quiet", "--", change.path]
                                : ["checkout", choice == .ours ? "--ours" : "--theirs", "--", change.path])
    }

    public func continueOperation() async throws {
        guard let operation = try await operation() else { throw GitServiceError.failed("No rebase or cherry-pick is in progress.") }
        guard let args = operation.continueArguments else { throw GitServiceError.failed("A merge concludes with Commit.") }
        try await write(args)
    }

    // MARK: Worktrees

    public func worktrees() async throws -> [GitWorktree] {
        GitWorktree.parse(porcelainZ: try await read(GitWorktree.listArguments))
    }

    public func addWorktree(destination: String, mode: GitWorktree.CreateMode, lockReason: String?) async throws {
        guard let args = GitWorktree.addArguments(destination: destination, mode: mode, lockReason: lockReason) else {
            throw GitServiceError.failed("Enter a valid branch name and folder path.")
        }
        try await write(args)
        guard case .newBranch(let name, let start) = mode else { return }
        let from = start?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let base: String? = if from.isEmpty { await currentBranch() } else if try await branches().contains(where: { $0.name == from }) { from } else { nil }
        await recordBase(base, of: name.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    public func removeWorktree(path: String, force: Bool) async throws {
        do {
            try await write(GitWorktree.removeArguments(path: path, force: force))
        } catch GitServiceError.failed(let message) where !force && GitWorktree.failedAsDirty(message) {
            throw GitServiceError.dirty(message)
        }
    }

    public func lockWorktree(path: String, reason: String?) async throws {
        try await write(GitWorktree.lockArguments(path: path, reason: reason), checked: false)
    }

    public func unlockWorktree(path: String) async throws {
        try await write(GitWorktree.unlockArguments(path: path), checked: false)
    }

    public func pruneWorktrees() async throws {
        try await write(GitWorktree.pruneArguments, checked: false)
    }

    // MARK: Remotes

    public func fetch() async throws {
        try await write(GitRemote.fetchArguments, checked: false, remote: true)
    }

    public func pull() async throws {
        let configured = await run(GitRead.arguments(GitRemote.pullConfigArguments), nil, Self.readEnvironment).outcome.isSuccess
        try await write(GitRemote.pullArguments(reconcileConfigured: configured), remote: true)
    }

    public func push(force: Bool) async throws {
        let status = try await status()
        guard let args = GitRemote.pushArguments(status: status, remotes: try await remotes(), force: force) else {
            throw GitServiceError.failed(status.branch == "(detached)" ? "Switch to a branch to push."
                                         : "There’s no remote to push to: none is named origin.")
        }
        do {
            try await write(args, checked: false, remote: true)
        } catch GitServiceError.failed(let message) {
            if !force, GitRemote.rejectedAsBehind(message) { throw GitServiceError.pushRejected(message) }
            guard try await destinationHasHead(status) else { throw GitServiceError.failed(message) }
        }
    }

    /// After a push that reported failure: asks the push destination (not the upstream, which
    /// a fork workflow pushes elsewhere) whether it already has HEAD, so an interrupted push
    /// isn't offered again. `ls-remote` leaves remote-tracking refs alone, so a later Force
    /// Push's lease still protects commits nobody here has fetched. When the destination has
    /// HEAD, records what the push would have: the tracking ref, and a published branch's upstream.
    private func destinationHasHead(_ status: GitStatus) async throws -> Bool {
        guard let head = await head(), let (remote, branch) = try await pushDestination(status) else { return false }
        let ref = "refs/heads/\(branch)"
        let listed = await run(GitRead.arguments(["ls-remote", remote, ref]), nil, await remoteEnvironment())
        guard listed.outcome.isSuccess, listed.stdoutText.split(separator: "\n").contains(where: { $0 == "\(head)\t\(ref)" }) else {
            return false
        }
        try await write(["update-ref", "refs/remotes/\(remote)/\(branch)", head], checked: false)
        if status.upstream.isEmpty { try await write(["branch", "--set-upstream-to=\(remote)/\(branch)"], checked: false) }
        return true
    }

    /// Where `push` sends the branch: the publish remote under the branch's own name, or what
    /// `@{push}` names. Nil when Git can't name a single destination; then nothing is assumed.
    private func pushDestination(_ status: GitStatus) async throws -> (remote: String, branch: String)? {
        let remotes = try await remotes()
        guard !status.upstream.isEmpty else { return GitRemote.publishRemote(remotes).map { ($0, status.branch) } }
        let resolved = await run(GitRead.arguments(["rev-parse", "--symbolic-full-name", "@{push}"]), nil, Self.readEnvironment)
        let tracking = resolved.stdoutText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard resolved.outcome.isSuccess, tracking.hasPrefix("refs/remotes/") else { return nil }
        let rest = tracking.dropFirst("refs/remotes/".count)
        // The longest matching name, since remote names may contain slashes.
        guard let remote = remotes.filter({ rest.hasPrefix($0 + "/") }).max(by: { $0.count < $1.count }) else { return nil }
        return (remote, String(rest.dropFirst(remote.count + 1)))
    }

    /// Batch-mode SSH on top of the user's own SSH command, so a passphrase or host-key
    /// question fails at once instead of waiting for a prompt nobody can see.
    private func remoteEnvironment() async -> [String: String] {
        let configured = await run(GitRead.arguments(["config", "--get", "core.sshCommand"]), nil, Self.readEnvironment).stdoutText
        let command = configured.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? await inherited()["GIT_SSH_COMMAND"] : configured
        return Self.writeEnvironment.merging(["GIT_SSH_COMMAND": GitRemote.sshCommand(configured: command)]) { $1 }
    }

    // MARK: Running

    private func read(_ args: [String]) async throws -> Data {
        let output = await run(GitRead.arguments(args), nil, Self.readEnvironment)
        guard output.outcome.isSuccess else { throw GitServiceError.failed(Self.message(output, args)) }
        return output.stdout
    }

    /// The filter check runs before writes that read or write file contents. `checked: false`
    /// skips it for writes that only touch refs, configuration or worktree records (fetch, push,
    /// branch delete, soft reset, worktree lock, unlock and prune), and when the same write already made it.
    /// `remote` adds batch-mode SSH for commands that reach a remote.
    private func write(_ args: [String], stdin: Data? = nil, checked: Bool = true, remote: Bool = false) async throws {
        if checked { try await refuseIfLimited() }
        let environment = remote ? await remoteEnvironment() : Self.writeEnvironment
        let output = await run(GitRead.arguments(args), stdin, environment)
        guard output.outcome.isSuccess else { throw GitServiceError.failed(Self.message(output, args)) }
    }
}
