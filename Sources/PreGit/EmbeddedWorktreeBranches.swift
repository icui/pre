import Clibgit2
import EditorCore
import Foundation
import PreCore

extension WorktreeBranchGit {
    /// The iPad's Git, off the main thread.
    public static let embedded = WorktreeBranchGit(
        known: { commit, root in try await work { try GitRepository.open(at: root).knownCommits(asking: commit) } },
        receive: { bundle, commit, worktree, root in
            try await work {
                let repository = try GitRepository.open(at: root)
                if let bundle { try repository.importBundle(bundle, holding: commit) }
                try repository.keep(commit, as: ReturnedBranch.ref(worktree))
            }
        },
        move: { branch, commit, left, root in try await work { try GitRepository.open(at: root).moveBranch(branch, to: commit, left: left) } },
        tip: { branch, root in try await work { try GitRepository.open(at: root).refTarget("refs/heads/" + branch).map { try CommitID($0) } } },
        contains: { commit, other, root in try await work { try GitRepository.open(at: root).contains(commit, in: other) } },
        mergesCleanly: { commit, root in try await work { try GitRepository.open(at: root).mergesCleanly(commit) } },
        replace: { branch, old, commit, root in try await work { try GitRepository.open(at: root).replaceBranch(branch, at: old, with: commit) } },
        forget: { worktree, root in
            try? await work {
                let repository = try GitRepository.open(at: root)
                _ = git_reference_remove(repository.pointer, ReturnedBranch.ref(worktree))
            }
        })

    private static func work<T: Sendable>(_ body: @escaping @Sendable () throws -> T) async throws -> T {
        try await Task.detached(operation: body).value
    }
}

extension GitRepository {
    private static func oid(_ commit: CommitID) throws -> git_oid {
        var oid = git_oid()
        try GitError.check(git_oid_fromstr(&oid, commit.value))
        return oid
    }

    private func hasCommit(_ commit: CommitID) throws -> Bool {
        var oid = try Self.oid(commit), found: OpaquePointer?
        defer { git_commit_free(found) }
        return git_commit_lookup(&found, pointer, &oid) == 0
    }

    /// The commits of every ref matching one of `globs`.
    private func tips(_ globs: [String]) throws -> [git_oid] {
        var result: [git_oid] = []
        for glob in globs {
            var iterator: OpaquePointer?
            try GitError.check(git_reference_iterator_glob_new(&iterator, pointer, glob))
            defer { git_reference_iterator_free(iterator) }
            var ref: OpaquePointer?
            while git_reference_next(&ref, iterator) == 0 {
                defer { git_reference_free(ref) }
                var object: OpaquePointer?
                guard git_reference_peel(&object, ref, GIT_OBJECT_COMMIT) == 0, let object else { continue }
                result.append(git_object_id(object).pointee)
                git_object_free(object)
            }
        }
        return result
    }

    func knownCommits(asking commit: CommitID) throws -> WorktreeBranchGit.Known {
        let own = try tips(["refs/heads/*", "refs/pre/worktrees/*"])
        var isHere = false
        if try hasCommit(commit) {
            var oid = try Self.oid(commit)
            let all = try own + tips(["refs/remotes/*"])
            // A commit isn't its own descendant.
            isHere = all.contains { Self.hex($0) == commit.value }
            if !isHere, !all.isEmpty {
                let answer = git_graph_reachable_from_any(pointer, &oid, all, all.count)
                try GitError.check(answer)
                isHere = answer == 1
            }
        }
        return .init(tips: Array(Set(try own.map { try CommitID(Self.hex($0)) })), isHere: isHere)
    }

    /// Import a v2 bundle of `commit` that may leave out history this repository has. Its pack becomes
    /// visible only once it's whole and everything it points to is here.
    func importBundle(_ bundle: URL, holding commit: CommitID) throws {
        let file = try FileHandle(forReadingFrom: bundle)
        defer { try? file.close() }
        var header = Data()
        while !header.suffix(2).elementsEqual([10, 10]) {
            guard header.count < 1024 * 1024, let byte = try file.read(upToCount: 1), !byte.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
            header.append(byte)
        }
        var lines = String(decoding: header, as: UTF8.self).split(separator: "\n").map(String.init)
        guard !lines.isEmpty, lines.removeFirst() == "# v2 git bundle" else { throw CocoaError(.fileReadCorruptFile) }
        let needed = try lines.filter { $0.hasPrefix("-") }.map { try CommitID(String($0.dropFirst().prefix(40))) }
        guard lines.filter({ !$0.hasPrefix("-") }) == ["\(commit) \(ReturnedBranch.bundled(commit))"] else {
            throw GitSnapshot.Failure.git("The transfer doesn’t hold commit \(commit.value.prefix(9)).")
        }
        guard try needed.allSatisfy(hasCommit) else { throw GitSnapshot.Failure.git("The transfer builds on commits that aren’t on this device.") }

        var objects: OpaquePointer?
        try GitError.check(git_repository_odb(&objects, pointer))
        defer { git_odb_free(objects) }
        var options = git_indexer_options()
        try GitError.check(git_indexer_options_init(&options, UInt32(GIT_INDEXER_OPTIONS_VERSION)))
        options.verify = 1
        let packs = gitDirectory.appending(path: "objects/pack")
        try FileManager.default.createDirectory(at: packs, withIntermediateDirectories: true)
        var indexer: OpaquePointer?
        // The object database supplies the bases of deltas against history that was left out.
        try GitError.check(git_indexer_new(&indexer, packs.path, 0, objects, &options))
        defer { git_indexer_free(indexer) }
        var progress = git_indexer_progress()
        while let data = try file.read(upToCount: 1024 * 1024), !data.isEmpty {
            try data.withUnsafeBytes { try GitError.check(git_indexer_append(indexer, $0.baseAddress, $0.count, &progress)) }
        }
        try GitError.check(git_indexer_commit(indexer, &progress))
        try GitError.check(git_odb_refresh(objects))
    }

    func keep(_ commit: CommitID, as ref: String) throws {
        guard try hasCommit(commit) else { throw GitSnapshot.Failure.git("The transfer doesn’t hold commit \(commit.value.prefix(9)).") }
        var oid = try Self.oid(commit), made: OpaquePointer?
        try GitError.check(git_reference_create(&made, pointer, ref, &oid, 1, nil))
        git_reference_free(made)
    }

    func contains(_ commit: CommitID, in other: CommitID) throws -> Bool {
        guard try hasCommit(commit), try hasCommit(other) else { return false }
        if commit == other { return true }
        var ancestor = try Self.oid(commit), tip = try Self.oid(other)
        return git_graph_descendant_of(pointer, &tip, &ancestor) == 1
    }

    func mergesCleanly(_ commit: CommitID) throws -> Bool {
        guard let ours = try headCommitObject() else { return true }
        defer { git_commit_free(ours) }
        var oid = try Self.oid(commit), theirs: OpaquePointer?
        try GitError.check(git_commit_lookup(&theirs, pointer, &oid))
        defer { git_commit_free(theirs) }
        // As `merge` does it, but only in memory.
        var options = git_merge_options()
        try GitError.check(git_merge_options_init(&options, UInt32(GIT_MERGE_OPTIONS_VERSION)))
        var index: OpaquePointer?
        try GitError.check(git_merge_commits(&index, pointer, ours, theirs, &options))
        defer { git_index_free(index) }
        return git_index_has_conflicts(index) == 0
    }

    func replaceBranch(_ branch: String, at old: CommitID, with commit: CommitID?) throws {
        let name = "refs/heads/" + branch
        var ref: OpaquePointer?
        try GitError.check(git_reference_lookup(&ref, pointer, name))
        defer { git_reference_free(ref) }
        guard git_branch_is_checked_out(ref) != 1 else { throw ReturnedBranch.isCheckedOut(branch) }
        guard let target = git_reference_target(ref), Self.hex(target.pointee) == old.value else {
            throw GitSnapshot.Failure.refused("The branch \(branch) moved. Try again.")
        }
        guard let commit else { return try GitError.check(git_branch_delete(ref)) }
        var new = try Self.oid(commit), expected = try Self.oid(old), made: OpaquePointer?
        try GitError.check(git_reference_create_matching(&made, pointer, name, &new, 1, &expected, "pre: rewritten on a host"))
        git_reference_free(made)
    }

    func moveBranch(_ branch: String, to commit: CommitID, left: CommitID?) throws -> ReturnedBranch.Hold? {
        let name = "refs/heads/" + branch
        var ref: OpaquePointer?
        let code = git_reference_lookup(&ref, pointer, name)
        if code != GIT_ENOTFOUND.rawValue { try GitError.check(code) }
        defer { git_reference_free(ref) }
        let local = try ref.flatMap { git_reference_target($0) }.map { try CommitID(Self.hex($0.pointee)) }
        var target = try Self.oid(commit), follows = true
        if let left, left != commit {
            var old = try Self.oid(left)
            follows = try hasCommit(left) && git_graph_descendant_of(pointer, &target, &old) == 1
        }
        switch ReturnedBranch.move(from: local, left: left, to: commit, isCheckedOut: ref.map { git_branch_is_checked_out($0) == 1 } ?? false, followsLeft: follows) {
        case .none: return nil
        case .hold(let hold): return hold
        case .create, .fastForward:
            var made: OpaquePointer?
            if let local {
                var old = try Self.oid(local)
                try GitError.check(git_reference_create_matching(&made, pointer, name, &target, 1, &old, "pre: commits from a host"))
            } else {
                try GitError.check(git_reference_create(&made, pointer, name, &target, 0, "pre: commits from a host"))
            }
            git_reference_free(made)
            return nil
        }
    }
}
