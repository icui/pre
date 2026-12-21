#if PRE_EMBEDDED_GIT
import EditorCore
import Foundation
import PreGit

/// libgit2 through PreGit, the iPad's backend. Builds only with `PRE_EMBEDDED_GIT=1`.
struct EmbeddedBackend: GitContractBackend {
    let name = "embedded"

    init(emptyConfigDirectory: URL) {
        GitRepository.ignoreUserConfiguration(emptyDirectory: emptyConfigDirectory)
    }

    func limitations(_ repo: URL) async -> [String] {
        GitRepository.limitations(at: repo).map(\.description)
    }

    func read(_ kind: ReadKind, _ repo: URL) async throws -> [String] {
        let repository = try open(repo)
        do {
            switch kind {
            case .status:
                let status = try repository.status()
                var lines = ["branch \(status.branch ?? "(detached)")", "head \(status.head ?? "(initial)")"]
                if let upstream = status.upstream { lines.append("upstream \(upstream) +\(status.ahead) -\(status.behind)") }
                lines.append("operation \(status.operation)")
                lines += status.entries.sorted { byteOrder($0.path, $1.path) }.map { entry in
                    "\(entry.index)\(entry.worktree)\(entry.conflicted ? " conflict" : "") \(escaped(entry.path))"
                        + (entry.original.map { " <- \(escaped($0))" } ?? "")
                }
                return lines
            case .history:
                return try repository.history().map { "\($0.id) [\($0.parents.joined(separator: " "))] \($0.subject)" }
            case .stagedDiff, .unstagedDiff:
                return try repository.diff(staged: kind == .stagedDiff).sorted { byteOrder($0.path, $1.path) }.flatMap { file in
                    ["file \(escaped(file.path))"] + (file.binary ? ["binary"] : []) + file.hunks.flatMap { hunk in
                        ["@@ -\(hunk.oldStart),\(hunk.oldLines) +\(hunk.newStart),\(hunk.newLines) @@"] + hunk.lines
                    }
                }
            case .branches:
                return try repository.branches().map { branch in
                    "\(branch.isHead ? "*" : " ") \(branch.name)" + (branch.upstream.map { " -> \($0)" } ?? "")
                }
            case .conflicts:
                return try repository.conflicts().map { conflict in
                    "\(escaped(conflict.path)) " + conflict.sides.map { "\($0.stage):\($0.mode):\($0.id)" }.joined(separator: " ")
                }.sorted(by: byteOrder)
            }
        } catch let error as GitError {
            throw ContractError.failed(error.description)
        }
    }

    func perform(_ op: WriteOp, _ repo: URL) async throws -> [String] {
        let repository = try open(repo)
        if let limitation = try? repository.blockingLimitation(for: Self.kind(op)) {
            throw ContractError.refused(limitation.description)
        }
        do {
            switch op {
            case .stage(let paths):
                try repository.stage(try changes(paths, repository).flatMap { $0.worktree == "R" ? [$0.original, $0.path].compactMap { $0 } : [$0.path] })
            case .unstage(let paths):
                try repository.unstage(try changes(paths, repository).flatMap { $0.index == "R" ? [$0.original, $0.path].compactMap { $0 } : [$0.path] })
            case .stageHunk(let path, let index), .unstageHunk(let path, let index):
                let staged: Bool
                if case .unstageHunk = op { staged = true } else { staged = false }
                guard let hunks = GitHunkPatch(try repository.patchText(for: path, staged: staged)), index < hunks.hunks.count else {
                    throw ContractError.failed("No hunk \(index) in \(path)")
                }
                try repository.applyToIndex(hunks.patch(for: index), reverse: staged)
            case .commit(let message):
                try repository.commit(message: message, author: Self.signature(Fixed.name, Fixed.email))
            case .createBranch(let name):
                try repository.createBranch(name)
            case .switchBranch(let name):
                try repository.switchBranch(name)
            case .discard(let paths):
                try repository.discard(try changes(paths, repository).map(\.path))
            case .snapshot:
                let result = try repository.snapshot(signature: Self.signature("Pre", "pre@localhost"))
                return ["snapshot \(result.commit)", "staged-tree \(result.stagedTree)"]
            case .abort:
                throw ContractError.notImplemented("abort merge, rebase or cherry-pick")
            case .continueOperation:
                throw ContractError.notImplemented("continue rebase or cherry-pick")
            case .writeFile, .removeFile, .sequence:
                preconditionFailure("The runner performs \(op) itself")
            }
        } catch let error as GitError {
            throw ContractError.failed(error.description)
        }
        return []
    }

    private func open(_ repo: URL) throws -> GitRepository {
        do { return try GitRepository.open(at: repo) } catch let error as GitError {
            throw ContractError.refused(GitLimitation.unsupportedRepository(error.message).description)
        }
    }

    private func changes(_ paths: [String], _ repository: GitRepository) throws -> [GitStatusEntry] {
        let entries = try repository.status().entries
        return try paths.map { path in
            guard let entry = entries.first(where: { $0.path == path }) else { throw ContractError.failed("No change for \(escaped(path))") }
            return entry
        }
    }

    private static func signature(_ name: String, _ email: String) -> GitSignature {
        GitSignature(name: name, email: email, date: Fixed.date, timeZone: TimeZone(secondsFromGMT: 0))
    }

    private static func kind(_ op: WriteOp) -> GitWriteKind {
        switch op {
        case .stage: .stage
        case .unstage: .unstage
        case .stageHunk, .unstageHunk: .applyToIndex
        case .commit: .commit
        case .createBranch: .branch
        case .switchBranch, .abort, .continueOperation: .checkout
        case .discard: .discard
        case .snapshot: .snapshot
        case .writeFile, .removeFile, .sequence: .stage
        }
    }
}
#endif
