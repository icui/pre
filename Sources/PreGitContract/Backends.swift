import EditorCore
import Foundation
import PreCore
#if PRE_EMBEDDED_GIT
import PreGit
#endif

/// Runs the contract through a `GitService`, the same adapter Pre uses: host Git as the Mac
/// app drives it, or embedded Git as the iPad does. Only snapshots (steps 31 and 37) go
/// around the service for now.
struct ServiceBackend: GitContractBackend {
    let name: String
    let service: @Sendable (URL) -> any GitService
    let snapshot: @Sendable (URL) async throws -> [String]
    let branches: WorktreeBranchGit
    let transfers: BranchTransferGit

    func limitations(_ repo: URL) async -> [String] {
        await service(repo).limitations()
    }

    func read(_ kind: ReadKind, _ repo: URL) async throws -> [String] {
        let git = service(repo)
        return try await mapped {
            switch kind {
            case .status:
                let status = try await git.status()
                var lines = ["branch \(status.branch)", "head \(status.oid)"]
                if !status.upstream.isEmpty { lines.append("upstream \(status.upstream) \(status.tracking)") }
                lines.append("operation \(Self.name(try await git.operation()))")
                lines += status.changes.sorted { byteOrder($0.path, $1.path) }.map { change in
                    "\(change.index)\(change.worktree)\(change.conflicted ? " conflict" : "") \(escaped(change.path))"
                        + (change.original.map { " <- \(escaped($0))" } ?? "")
                }
                return lines
            case .history:
                return try await git.history().map(Self.line)
            case .historyPage(let skip, let limit, let path):
                return try await git.history(limit: limit, skip: skip, path: path).map(Self.line)
            case .displayPatches(let sources):
                return try await sources.asyncFlatMap { source in
                    // libgit2 scores rename similarity differently; the percentage is display only.
                    ["patch \(source)"] + String(decoding: try await git.displayPatch(source), as: UTF8.self)
                        .split(separator: "\n", omittingEmptySubsequences: false)
                        .map { $0.hasPrefix("similarity index ") ? "similarity index …" : String($0) }
                }
            case .summaries(let sources):
                return try await sources.asyncFlatMap { source in
                    let summary = try await git.summary(source)
                    return ["summary \(source)"] + summary.files.map { file in
                        "\(file.status) \(escaped(file.path))" + (file.original.map { " <- \(escaped($0))" } ?? "")
                    } + String(decoding: summary.patch, as: UTF8.self)
                        .split(separator: "\n", omittingEmptySubsequences: false)
                        .map { $0.hasPrefix("similarity index ") ? "similarity index …" : String($0) }
                }
            case .branchComparison(let remote, let base, let branch):
                var lines = try await git.branchRefs().map { "ref \($0.name) \($0.commit)" }
                if let remote { lines.append("remote head \(try await git.remoteHead(remote) ?? "(none)")") }
                let comparison = try await git.compareBranch(base: base, branch: branch)
                lines.append("base \(comparison.baseCommit) commits \(comparison.commitCount)")
                return lines + comparison.files.map { file in
                    "\(file.status) \(escaped(file.path))" + (file.original.map { " <- \(escaped($0))" } ?? "")
                        + (comparison.stats[file.path].map { " +\($0.added) -\($0.removed)" } ?? "")
                }
            case .stagedDiff, .unstagedDiff:
                return try await git.diff(staged: kind == .stagedDiff).sorted { byteOrder($0.path, $1.path) }.flatMap { file in
                    ["file \(escaped(file.path))"] + (file.binary ? ["binary"] : []) + file.hunks.flatMap { hunk in
                        ["@@ -\(hunk.oldStart),\(hunk.oldLines) +\(hunk.newStart),\(hunk.newLines) @@"] + hunk.lines
                    }
                }
            case .branches:
                return try await git.branches().map { branch in
                    "\(branch.isHead ? "*" : " ") \(branch.name)" + (branch.upstream.map { " -> \($0)" } ?? "")
                }.sorted { byteOrder(String($0.dropFirst(2)), String($1.dropFirst(2))) }
            case .lineStats:
                return try await [true, false].asyncFlatMap { staged in
                    try await git.lineStats(staged: staged).sorted { byteOrder($0.key, $1.key) }.map { path, stat in
                        "\(staged ? "staged" : "unstaged") \(escaped(path)) +\(stat.added) -\(stat.removed)"
                    }
                }
            case .ignored(let paths):
                return try await git.ignored(Set(paths)).sorted(by: byteOrder)
            case .mergeMessage:
                return try await git.mergeMessage().map { $0.split(separator: "\n", omittingEmptySubsequences: false).map(String.init) } ?? ["(none)"]
            case .conflicts:
                return try await git.conflicts().map { conflict in
                    "\(escaped(conflict.path)) " + conflict.sides.map { "\($0.stage):\($0.mode):\($0.id)" }.joined(separator: " ")
                }.sorted(by: byteOrder)
            }
        }
    }

    private static func line(_ entry: GitHistoryEntry) -> String {
        "\(entry.id) [\(entry.parents.joined(separator: " "))] \(entry.author) \(Int(entry.date.timeIntervalSince1970)) \(entry.subject)"
    }

    func perform(_ op: WriteOp, _ repo: URL) async throws -> [String] {
        let git = service(repo)
        return try await mapped {
            switch op {
            case .stage(let paths):
                try await git.stage(try await changes(paths, git))
            case .unstage(let paths):
                try await git.unstage(try await changes(paths, git))
            case .stageHunk(let path, let index), .unstageHunk(let path, let index):
                let staged: Bool
                if case .unstageHunk = op { staged = true } else { staged = false }
                try await git.applyToIndex(try await hunk(path, index, staged: staged, git), reverse: staged)
            case .discardHunk(let path, let index):
                try await git.discardHunk(try await hunk(path, index, staged: false, git))
            case .commit(let message, let scope):
                _ = try await git.commit(message, GitCommitRequest(scope: scope))
            case .commitRequest(let message, let request):
                _ = try await git.commit(message, request)
            case .createBranchAt(let name, let start):
                try await git.createBranch(name, at: start)
            case .merge(let branch):
                try await git.merge(branch)
            case .cherryPick(let ref):
                try await git.cherryPick(ref)
            case .revertTo(let commit):
                try await git.revertTo(commit)
            case .mergeConflict(let branch):
                do { try await git.merge(branch) } catch {
                    guard try await git.operation() == .merge else { throw error }
                    return ["merge message"] + (try await git.mergeMessage() ?? "(none)")
                        .split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
                }
                throw ContractError.failed("merge finished without stopping on a conflict")
            case .cherryPickConflict(let ref):
                do { try await git.cherryPick(ref) } catch {
                    guard try await git.operation() == .cherryPick else { throw error }
                    return ["cherry-pick stopped"]
                }
                throw ContractError.failed("cherry-pick finished without stopping on a conflict")
            case .takeSide(let path, let ours):
                try await git.takeConflictSide(try await changes([path], git)[0], ours ? .ours : .theirs)
            case .createBranch(let name):
                try await git.createBranch(name)
            case .switchBranch(let name):
                try await git.switchBranch(name)
            case .discard(let paths):
                try await git.discard(try await changes(paths, git))
            case .snapshot:
                if let limitation = await git.limitations().first { throw GitServiceError.refused(limitation) }
                return try await snapshot(repo)
            case .abort:
                try await git.abortOperation()
            case .continueOperation:
                try await git.continueOperation()
            case .cloneBundle:
                let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: false)
                defer { try? FileManager.default.removeItem(at: temp) }
                let bundle = temp.appendingPathComponent("clone.bundle")
                let folder = temp.appendingPathComponent("checkout")
                try await hostGit(["bundle", "create", "--version=2", bundle.path, "refs/heads/main"], in: repo)
                if name == "host" {
                    try await hostGit(["clone", "--branch", "main", "--", bundle.path, folder.path], in: temp)
                    try await hostGit(["remote", "remove", "origin"], in: folder)
                } else {
                    #if PRE_EMBEDDED_GIT
                    try GitRepository.cloneBundle(bundle, into: folder, branch: "main")
                    #endif
                }
                let status = try await read(.status, folder)
                return status + (try await read(.history, folder))
            case .fetch:
                try await git.fetch()
            case .pull:
                try await git.pull()
            case .push(let force):
                try await git.push(force: force)
            case .pullConflict:
                do { try await git.pull() } catch {
                    guard try await git.operation() == .merge else { throw error }
                    return ["merge message"] + (try await git.mergeMessage() ?? "(none)")
                        .split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
                }
                throw ContractError.failed("pull finished without stopping on a conflict")
            case .pullRefused:
                do { try await git.pull() } catch { return ["pull refused"] }
                throw ContractError.failed("pull merged although the upstream is gone")
            case .mustFail(let op):
                do { _ = try await perform(op, repo) } catch { return ["refused"] }
                throw ContractError.failed("\(op) succeeded but must be refused")
            case .writeFile, .removeFile, .repoGit, .originGit, .originCommit, .originRefs, .returnCommits, .takeCommits, .sequence:
                preconditionFailure("The runner performs \(op) itself")
            }
            return []
        }
    }

    private func mapped<T>(_ body: () async throws -> T) async throws -> T {
        do { return try await body() } catch let error as GitServiceError {
            switch error {
            case .refused(let m): throw ContractError.refused(m)
            case .failed(let m), .unmerged(let m), .pushRejected(let m), .dirty(let m): throw ContractError.failed(m)
            case .unsupported(let m): throw ContractError.notImplemented(m)
            }
        }
    }

    private func changes(_ paths: [String], _ git: any GitService) async throws -> [GitChange] {
        let changes = try await git.status().changes
        return try paths.map { path in
            guard let change = changes.first(where: { $0.path == path }) else { throw ContractError.failed("No change for \(escaped(path))") }
            return change
        }
    }

    private func hunk(_ path: String, _ index: Int, staged: Bool, _ git: any GitService) async throws -> Data {
        guard let hunks = GitHunkPatch(try await git.patch(path, staged: staged)), index < hunks.hunks.count else {
            throw ContractError.failed("No hunk \(index) in \(path)")
        }
        return hunks.patch(for: index)
    }

    private static func name(_ operation: GitOperation?) -> String {
        switch operation {
        case .merge: "merge"
        case .rebase: "rebase"
        case .cherryPick: "cherry-pick"
        case nil: "none"
        }
    }
}

extension ServiceBackend {
    static let host = ServiceBackend(name: "host", service: { repo in
        HostGitService(root: repo) { args, stdin, environment in
            let request = ProcessRequest(executable: HostGit.executable, arguments: args, workingDirectory: repo,
                                         environmentAdditions: environment, stdin: stdin)
            return await ProcessRunner.shared.startBuffered(request).wait(timeout: 120)
        }
    }, snapshot: { repo in
        let baseline = try await GitTransfer.capture(try await GitTransfer.preview(workspace: repo))
        return ["snapshot \(baseline.snapshot.value)", "index \(baseline.index.value)", "staged-tree \(try await stagedTree(repo))"]
    }, branches: .system, transfers: .system)

    /// The live index's tree, written from a copy of the index so the live file isn't touched.
    private static func stagedTree(_ repo: URL) async throws -> String {
        let live = await Observer.gitDirectory(repo).appending(path: "index")
        let copy = FileManager.default.temporaryDirectory.appending(path: "pre-contract-index-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: copy) }
        try FileManager.default.copyItem(at: live, to: copy)
        let request = ProcessRequest(executable: HostGit.executable, arguments: ["write-tree"], workingDirectory: repo,
                                     environmentAdditions: GitRead.environment.merging(["GIT_INDEX_FILE": copy.path]) { $1 })
        let output = await ProcessRunner.shared.startBuffered(request).wait(timeout: 120)
        guard output.outcome.isSuccess else { throw ContractError.failed(HostGit.message(output)) }
        return output.stdoutText.trimmingCharacters(in: .newlines)
    }

#if PRE_EMBEDDED_GIT
    static func embedded(emptyConfigDirectory: URL) -> ServiceBackend {
        GitRepository.ignoreUserConfiguration(emptyDirectory: emptyConfigDirectory)
        let signature = GitSignature(name: Fixed.name, email: Fixed.email, date: Fixed.date, timeZone: TimeZone(secondsFromGMT: 0))
        return ServiceBackend(name: "embedded", service: { repo in
            EmbeddedGitService(root: repo) { _ in signature }
        }, snapshot: { repo in
            do {
                let result = try GitRepository.open(at: repo).baseline()
                return ["snapshot \(result.snapshot)", "index \(result.index)", "staged-tree \(result.stagedTree)"]
            } catch let error as GitError {
                throw ContractError.failed(error.description)
            }
        }, branches: .embedded, transfers: .embedded)
    }
#endif
}

extension Array {
    func asyncFlatMap<T>(_ transform: (Element) async throws -> [T]) async rethrows -> [T] {
        var result: [T] = []
        for element in self { result += try await transform(element) }
        return result
    }
}
