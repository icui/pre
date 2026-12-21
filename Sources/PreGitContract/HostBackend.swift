import EditorCore
import Foundation
import PreCore

/// Host Git as Pre on Mac drives it: the argument builders and parsers in EditorCore
/// (`GitIndexCommand`, `GitHunkPatch`, `GitCommit`, `GitBranch`, `GitDiscard`, `GitOperation`,
/// `SnapshotTransfer`). Operations Pre doesn't have yet are marked as such.
struct HostBackend: GitContractBackend {
    let name = "host"

    func limitations(_ repo: URL) async -> [String] {
        // Host Git runs hooks and submodules itself, but a filter's program must be installed.
        await missingFilterPrograms(repo).map { "Filter program not installed: \($0)" }
    }

    func read(_ kind: ReadKind, _ repo: URL) async throws -> [String] {
        switch kind {
        case .status:
            let output = try await git(["status", "--porcelain=v2", "-z", "--branch", "-uall"], repo)
            let status = GitStatus(porcelain: output)
            var lines = ["branch \(status.branch)", "head \(status.oid)"]
            if !status.upstream.isEmpty { lines.append("upstream \(status.upstream) \(status.tracking)") }
            lines.append("operation \(await Observer.operation(repo))")
            lines += status.changes.sorted { byteOrder($0.path, $1.path) }.map { change in
                "\(change.index)\(change.worktree)\(change.conflicted ? " conflict" : "") \(escaped(change.path))"
                    + (change.original.map { " <- \(escaped($0))" } ?? "")
            }
            return lines
        case .history:
            guard await HostGit.run(["rev-parse", "--verify", "-q", "HEAD"], in: repo).outcome.isSuccess else { return [] }
            let output = try await git(["log", "-n", "100", "--format=%H%x00%P%x00%s%x00"], repo)
            let fields = output.split(separator: 0, omittingEmptySubsequences: false).map { String(decoding: $0, as: UTF8.self) }
            return stride(from: 0, to: fields.count - 2, by: 3).map { i in
                "\(fields[i].trimmingCharacters(in: .newlines)) [\(fields[i + 1])] \(fields[i + 2])"
            }
        case .stagedDiff, .unstagedDiff:
            let cached = kind == .stagedDiff ? ["--cached"] : []
            let names = try await git(["diff"] + cached + ["--name-only", "-z", "--no-renames"], repo)
            var lines: [String] = []
            for path in Observer.records(names).sorted(by: byteOrder) {
                let patch = try await git(patchArguments(path, staged: kind == .stagedDiff), repo)
                lines += Self.hunkLines(path: path, patch: patch)
            }
            return lines
        case .branches:
            let output = try await git(["for-each-ref", "--format=%(HEAD)%00%(refname:lstrip=2)%00%(upstream:short)%00", "refs/heads/"], repo)
            let fields = output.split(separator: 0, omittingEmptySubsequences: false).map { String(decoding: $0, as: UTF8.self) }
            return stride(from: 0, to: fields.count - 2, by: 3).map { i in
                let head = fields[i].trimmingCharacters(in: .newlines) == "*" ? "*" : " "
                return "\(head) \(fields[i + 1])" + (fields[i + 2].isEmpty ? "" : " -> \(fields[i + 2])")
            }.sorted { byteOrder(String($0.dropFirst(2)), String($1.dropFirst(2))) }
        case .conflicts:
            let output = try await git(["ls-files", "--unmerged", "-z"], repo)
            var sides: [(path: String, side: String)] = []
            for record in Observer.records(output) {
                let parts = record.split(separator: "\t", maxSplits: 1)
                let meta = parts[0].split(separator: " ")
                sides.append((String(parts[1]), "\(meta[2]):\(meta[0]):\(meta[1])"))
            }
            var lines: [String] = []
            for path in sides.map(\.path).reduce(into: [String](), { if $0.last != $1 { $0.append($1) } }) {
                lines.append("\(escaped(path)) " + sides.filter { $0.path.utf8.elementsEqual(path.utf8) }.map(\.side).joined(separator: " "))
            }
            return lines.sorted(by: byteOrder)
        }
    }

    func perform(_ op: WriteOp, _ repo: URL) async throws -> [String] {
        if let missing = await missingFilterPrograms(repo).first {
            throw ContractError.refused("Filter program not installed: \(missing)")
        }
        switch op {
        case .stage(let paths):
            try await action(GitIndexCommand.stage(try await changes(paths, repo)), repo)
        case .unstage(let paths):
            let hasHead = GitStatus(porcelain: try await git(["status", "--porcelain=v2", "-z", "--branch"], repo)).oid != "(initial)"
            try await action(GitIndexCommand.unstage(try await changes(paths, repo), hasHead: hasHead), repo)
        case .stageHunk(let path, let index), .unstageHunk(let path, let index):
            let staged: Bool
            if case .unstageHunk = op { staged = true } else { staged = false }
            guard let hunks = GitHunkPatch(try await git(patchArguments(path, staged: staged), repo)), index < hunks.hunks.count else {
                throw ContractError.failed("No hunk \(index) in \(path)")
            }
            try await action(["apply", "--cached", "--whitespace=nowarn"] + (staged ? ["-R"] : []) + ["-"], repo,
                             stdin: hunks.patch(for: index))
        case .commit(let message):
            try await action(GitCommit.arguments, repo, stdin: GitCommit.message(message))
        case .createBranch(let name):
            guard let args = GitBranch.createArguments(name) else { throw ContractError.failed("Invalid branch name") }
            try await action(args, repo)
        case .switchBranch(let name):
            try await action(GitBranch.switchArguments(name), repo)
        case .discard(let paths):
            guard let args = GitDiscard.restore(try await changes(paths, repo)) else { throw ContractError.failed("Nothing to discard") }
            try await action(args, repo)
        case .snapshot:
            guard await HostGit.run(["rev-parse", "--verify", "-q", "HEAD"], in: repo).outcome.isSuccess else {
                throw ContractError.notImplemented("SnapshotTransfer needs a commit; step 31 adds empty history")
            }
            let plan = try await SnapshotTransfer.preview(root: repo)
            let commit = try await SnapshotTransfer.capture(plan)
            return ["snapshot \(commit.value)", "staged-tree \(try await stagedTree(repo))"]
        case .abort, .continueOperation:
            let probe = try await git(GitOperation.probeArguments, repo)
            let paths = String(decoding: probe, as: UTF8.self).split(separator: "\n").map(String.init)
            guard let operation = GitOperation.inProgress(paths: paths, exists: {
                FileManager.default.fileExists(atPath: URL(fileURLWithPath: $0, relativeTo: repo).path)
            }) else { throw ContractError.failed("No operation in progress") }
            if case .abort = op {
                try await action(operation.abortArguments, repo)
            } else {
                guard let args = operation.continueArguments else { throw ContractError.failed("A merge concludes with Commit") }
                try await action(args, repo)
            }
        case .writeFile, .removeFile, .sequence:
            preconditionFailure("The runner performs \(op) itself")
        }
        return []
    }

    // MARK: Helpers

    /// Pre's file patch arguments (`patch(_:in:)` in GitWorkspace.swift), without rename detection.
    private func patchArguments(_ path: String, staged: Bool) -> [String] {
        ["diff", "--src-prefix=a/", "--dst-prefix=b/", "--no-relative", "--unified=3",
         "--no-color", "--no-ext-diff", "--no-textconv", "--no-renames"] + (staged ? ["--cached"] : []) + ["--", path]
    }

    static func hunkLines(path: String, patch: Data) -> [String] {
        let text = String(decoding: patch, as: UTF8.self)
        var lines = ["file \(escaped(path))"]
        var inHunk = false
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.hasPrefix("Binary files ") { lines.append("binary") }
            if line.hasPrefix("@@ ") {
                inHunk = true
                let ranges = line.split(separator: " ").dropFirst().prefix(2).map { range in
                    let numbers = range.dropFirst().split(separator: ",").compactMap { Int($0) }
                    return (numbers.first ?? 0, numbers.count > 1 ? numbers[1] : 1)
                }
                guard ranges.count == 2 else { continue }
                lines.append("@@ -\(ranges[0].0),\(ranges[0].1) +\(ranges[1].0),\(ranges[1].1) @@")
            } else if inHunk, let first = line.first, " +-".contains(first) {
                lines.append(String(line))
            }
        }
        return lines
    }

    private func changes(_ paths: [String], _ repo: URL) async throws -> [GitChange] {
        let status = GitStatus(porcelain: try await git(["status", "--porcelain=v2", "-z", "-uall"], repo))
        return try paths.map { path in
            guard let change = status.changes.first(where: { $0.path == path }) else {
                throw ContractError.failed("No change for \(escaped(path))")
            }
            return change
        }
    }

    /// The live index's tree, written from a copy of the index so the live file isn't touched.
    private func stagedTree(_ repo: URL) async throws -> String {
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

    /// Filters configured for attributes whose program isn't on PATH, such as `lfs` without git-lfs.
    private func missingFilterPrograms(_ repo: URL) async -> [String] {
        guard let attributes = try? String(contentsOf: repo.appending(path: ".gitattributes"), encoding: .utf8) else { return [] }
        var missing: [String] = []
        let names = Set(attributes.split(whereSeparator: \.isWhitespace).filter { $0.hasPrefix("filter=") }.map { $0.dropFirst(7) })
        for name in names.sorted() {
            for key in ["process", "clean", "smudge"] {
                let value = await HostGit.run(["config", "--get", "filter.\(name).\(key)"], in: repo).stdoutText
                guard let program = value.split(separator: " ").first.map(String.init), !program.isEmpty else { continue }
                let found = (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":")
                    .contains { FileManager.default.isExecutableFile(atPath: "\($0)/\(program)") }
                if !found { missing.append("\(name) (\(program))") }
                break
            }
        }
        return missing
    }

    private func git(_ args: [String], _ repo: URL) async throws -> Data {
        let output = await HostGit.run(args, in: repo)
        guard output.outcome.isSuccess else { throw ContractError.failed(HostGit.message(output)) }
        return output.stdout
    }

    private func action(_ args: [String], _ repo: URL, stdin: Data? = nil) async throws {
        let output = await HostGit.run(args, in: repo, stdin: stdin, action: true)
        guard output.outcome.isSuccess else { throw ContractError.failed(HostGit.message(output)) }
    }
}
