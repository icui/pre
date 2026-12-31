import Clibgit2
import EditorCore
import Foundation
import PreCore

extension BranchTransferGit {
    /// The iPad's Git, off the main thread.
    public static let embedded = BranchTransferGit(
        checkout: { root in try await work { try EmbeddedGitTransfer.commitPreview(workspace: root) } },
        tip: { branch, root in try await work { try GitRepository.open(at: root).refTarget("refs/heads/" + branch).map { try CommitID($0) } } },
        known: { commit, root in try await work { try GitRepository.open(at: root).knownCommits(asking: commit, tips: ["refs/heads/*"]) } },
        bundle: { commit, haves, root in try await work { try EmbeddedGitTransfer.bundle(commit: commit, excluding: haves, root: root) } },
        receive: { bundle, commit, host, branch, root in
            try await work {
                let repository = try GitRepository.open(at: root)
                if let bundle { try repository.importBundle(bundle, holding: commit) }
                for ref in try repository.refNames("refs/remotes/pre/*") where isStale(ref, beside: branch, on: host) {
                    try GitError.check(git_reference_remove(repository.pointer, ref))
                }
                try repository.keep(commit, as: trackingRef(host, branch))
            }
        },
        relation: { local, remote, root in try await work { try GitRepository.open(at: root).relation(of: local, to: remote) } },
        changedFiles: { from, to, root in try await work { try GitRepository.open(at: root).changedFiles(from: from, to: to).map(\.path) } },
        fastForward: { branch, commit, root in try await work { try GitRepository.open(at: root).fastForward(branch: branch, to: commit) } },
        replace: { branch, old, new, root in try await work { try GitRepository.open(at: root).replace(branch: branch, from: old, to: new) } },
        holders: { commit, root in try await work { try GitRepository.open(at: root).localBranches(having: commit) } },
        subjects: { commit, other, root in try await work { try GitRepository.open(at: root).subjects(of: commit, notIn: other) } },
        snapshot: { paths, root in try await work { try GitRepository.open(at: root).snapshot(of: paths) } },
        discard: { snapshot, paths, root in try await work { try GitRepository.open(at: root).discard(snapshot, of: paths) } },
        signs: { root in
            let value = try? await work { try GitRepository.open(at: root).configString("commit.gpgsign")?.lowercased() }
            return ["true", "yes", "on", "1"].contains(value ?? "")
        },
        forget: { host, branch, root in
            try? await work {
                let repository = try GitRepository.open(at: root)
                // Without this it may be freed before the call reads its pointer.
                withExtendedLifetime(repository) { _ = git_reference_remove(repository.pointer, trackingRef(host, branch)) }
            }
        })

    private static func work<T: Sendable>(_ body: @escaping @Sendable () throws -> T) async throws -> T {
        try await Task.detached(operation: body).value
    }
}

extension GitRepository {
    static func oid(_ commit: CommitID) throws -> git_oid {
        var oid = git_oid()
        try GitError.check(git_oid_fromstr(&oid, commit.value))
        return oid
    }

    func hasCommit(_ commit: CommitID) throws -> Bool {
        var oid = try Self.oid(commit), found: OpaquePointer?
        defer { git_commit_free(found) }
        return git_commit_lookup(&found, pointer, &oid) == 0
    }

    /// The commits of every ref matching one of `globs`.
    func tips(_ globs: [String]) throws -> [git_oid] {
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

    /// Whether `commit` is on a ref matching `globs`, whose commits are the tips, or on a remote branch.
    func knownCommits(asking commit: CommitID, tips globs: [String]) throws -> BranchTransferGit.Known {
        let own = try tips(globs)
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
        guard lines.filter({ !$0.hasPrefix("-") }) == ["\(commit) \(BranchTransferGit.bundled(commit))"] else {
            throw GitSnapshot.Failure.git("The transfer doesn’t hold commit \(commit.value.prefix(9)).")
        }
        guard try needed.allSatisfy(hasCommit) else { throw GitSnapshot.Failure.git("The transfer builds on commits that aren’t on this device.") }

        var objects: OpaquePointer?
        try GitError.check(git_repository_odb(&objects, pointer))
        defer { git_odb_free(objects) }
        var options = git_indexer_options()
        try GitError.check(git_indexer_options_init(&options, UInt32(GIT_INDEXER_OPTIONS_VERSION)))
        options.verify = 1
        let packs = commonDirectory.appending(path: "objects/pack")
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

    fileprivate func localBranches(having commit: CommitID) throws -> [String] {
        guard try hasCommit(commit) else { return [] }
        return try refNames("refs/heads/*").filter { ref in
            guard let tip = try refTarget(ref) else { return false }
            return try contains(commit, in: try CommitID(tip))
        }.map { String($0.dropFirst("refs/heads/".count)) }
    }

    fileprivate func subjects(of commit: CommitID, notIn other: CommitID) throws -> [String] {
        var walk: OpaquePointer?, shown = try Self.oid(commit), hidden = try Self.oid(other), next = git_oid(), found: [String] = []
        try GitError.check(git_revwalk_new(&walk, pointer))
        defer { git_revwalk_free(walk) }
        try GitError.check(git_revwalk_push(walk, &shown))
        try GitError.check(git_revwalk_hide(walk, &hidden))
        while git_revwalk_next(&next, walk) == 0 {
            var object: OpaquePointer?
            try GitError.check(git_commit_lookup(&object, pointer, &next))
            defer { git_commit_free(object) }
            found.append(git_commit_summary(object).map { String(cString: $0) } ?? "")
        }
        return found
    }

    /// `GitBaselines.snapshot`. The index changes only in memory, as nothing writes it.
    fileprivate func snapshot(of paths: [String]) throws -> CommitID {
        guard let head = try headCommitObject(), let workingDirectory else { throw GitSnapshot.Failure.refused("There’s no commit here yet.") }
        defer { git_commit_free(head) }
        let index = try self.index()
        defer {
            _ = git_index_read(index, 1)
            git_index_free(index)
        }
        var headTree: OpaquePointer?
        try GitError.check(git_commit_tree(&headTree, head))
        defer { git_tree_free(headTree) }
        func versions() -> [String: String] {
            paths.reduce(into: [:]) { found, path in
                if let entry = git_index_get_bypath(index, path, 0)?.pointee { found[path] = "\(entry.mode) \(Self.hex(entry.id))" }
            }
        }
        let staged = versions()
        try GitError.check(git_index_read_tree(index, headTree))
        let committed = versions()
        for path in paths {
            if WorktreeFiles.exists(workingDirectory.path + "/" + path) { try GitError.check(git_index_add_bypath(index, path)) } else {
                let code = git_index_remove_bypath(index, path)
                if code != GIT_ENOTFOUND.rawValue { try GitError.check(code) }
            }
        }
        let onDisk = versions()
        let stagedOnly = paths.filter { staged[$0] != committed[$0] && onDisk[$0] == committed[$0] }
        guard stagedOnly.isEmpty else { throw GitSnapshot.Failure.refused(WorktreeFiles.stagedOnly(stagedOnly)) }
        var treeID = git_oid(), tree: OpaquePointer?
        try GitError.check(git_index_write_tree(&treeID, index))
        try GitError.check(git_tree_lookup(&tree, pointer, &treeID))
        defer { git_tree_free(tree) }
        let author = GitSignature(name: "Pre", email: "pre@localhost", date: Date(timeIntervalSince1970: 1_000_000_000), timeZone: TimeZone(secondsFromGMT: 0))
        return try CommitID(Self.hex(try createCommit(updating: nil, author: author, committer: author, message: "Pre edits\n", tree: tree, parents: [head])))
    }

    /// `GitBaselines.discard`.
    fileprivate func discard(_ snapshot: CommitID, of paths: [String]) throws {
        guard try self.snapshot(of: paths) == snapshot else {
            throw GitSnapshot.Failure.refused("Files here changed meanwhile, so they stay here too. The host has them as they were before that.")
        }
        guard let head = try headCommitObject(), let workingDirectory else { return }
        defer { git_commit_free(head) }
        var headTree: OpaquePointer?
        try GitError.check(git_commit_tree(&headTree, head))
        defer { git_tree_free(headTree) }
        func isKnown(_ path: String) -> Bool {
            var entry: OpaquePointer?
            defer { git_tree_entry_free(entry) }
            return git_tree_entry_bypath(&entry, headTree, path) == 0
        }
        let known = paths.filter(isKnown), new = paths.filter { !isKnown($0) }
        let index = try self.index()
        defer { git_index_free(index) }
        for path in new {
            let code = git_index_remove_bypath(index, path)
            if code != GIT_ENOTFOUND.rawValue { try GitError.check(code) }
        }
        try GitError.check(git_index_write(index))
        try WorktreeFiles.deleteNew(new, at: workingDirectory.path)
        guard !known.isEmpty else { return }
        var options = git_checkout_options()
        try GitError.check(git_checkout_options_init(&options, UInt32(GIT_CHECKOUT_OPTIONS_VERSION)))
        options.checkout_strategy = GIT_CHECKOUT_FORCE.rawValue | GIT_CHECKOUT_DISABLE_PATHSPEC_MATCH.rawValue
        var names = known.map { strdup($0) }
        defer { names.forEach { free($0) } }
        try names.withUnsafeMutableBufferPointer { buffer in
            options.paths = git_strarray(strings: buffer.baseAddress, count: buffer.count)
            try GitError.check(git_checkout_tree(pointer, head, &options))
        }
    }

    fileprivate func refNames(_ glob: String) throws -> [String] {
        var iterator: OpaquePointer?, name: UnsafePointer<CChar>?, names: [String] = []
        try GitError.check(git_reference_iterator_glob_new(&iterator, pointer, glob))
        defer { git_reference_iterator_free(iterator) }
        while git_reference_next_name(&name, iterator) == 0 { if let name { names.append(String(cString: name)) } }
        return names
    }

    fileprivate func relation(of local: CommitID, to other: CommitID) throws -> BranchRelation {
        var local = try Self.oid(local), other = try Self.oid(other), ahead = 0, behind = 0
        try GitError.check(git_graph_ahead_behind(&ahead, &behind, pointer, &local, &other))
        return BranchRelation(isAhead: ahead > 0, isBehind: behind > 0)
    }

    fileprivate func fastForward(branch: String, to commit: CommitID) throws -> [String] {
        let name = "refs/heads/" + branch
        guard let tip = try refTarget(name).map({ try CommitID($0) }) else { throw BranchTransferGit.missing(branch) }
        if tip == commit { return [] }
        guard try relation(of: tip, to: commit) == .remoteAhead else { throw BranchTransferGit.diverged(branch) }
        return try move(branch, from: tip, to: commit)
    }

    func replace(branch: String, from old: CommitID, to new: CommitID) throws -> [String] {
        guard let tip = try refTarget("refs/heads/" + branch).map({ try CommitID($0) }) else { throw BranchTransferGit.missing(branch) }
        guard tip == old else { throw BranchTransferGit.moved(branch) }
        return try move(branch, from: tip, to: new)
    }

    private func move(_ branch: String, from tip: CommitID, to commit: CommitID) throws -> [String] {
        let name = "refs/heads/" + branch
        var target = try Self.oid(commit)
        guard try currentBranch() == branch, let root = workingDirectory else {
            var ref: OpaquePointer?, made: OpaquePointer?, old = try Self.oid(tip)
            defer {
                git_reference_free(ref)
                git_reference_free(made)
            }
            try GitError.check(git_reference_lookup(&ref, pointer, name))
            guard git_branch_is_checked_out(ref) != 1 else {
                throw GitSnapshot.Failure.refused("“\(branch)” is checked out in another worktree on this device. Open that one to bring its commits here.")
            }
            try GitError.check(git_reference_create_matching(&made, pointer, name, &target, 1, &old, "pre: commits from a host"))
            return []
        }
        let status = try self.status()
        guard status.operation == "none" else { throw BranchTransferGit.unfinished(status.operation, on: branch) }
        let edited = Set(status.entries.flatMap { [$0.path] + ($0.original.map { [$0] } ?? []) })
        let inTheWay = WorktreeFiles.inTheWay(of: try changedFiles(from: tip, to: commit), edited: edited, at: root.path)
        guard inTheWay.isEmpty else { return inTheWay }
        try fastForward(name, to: target, message: "pre: commits from a host", keepingIgnored: true)
        return []
    }

    /// The files that differ between two commits, with Git's status letter.
    func changedFiles(from: CommitID, to: CommitID) throws -> [(path: String, status: Character)] {
        func tree(_ commit: CommitID) throws -> OpaquePointer? {
            var oid = try Self.oid(commit), object: OpaquePointer?, tree: OpaquePointer?
            try GitError.check(git_commit_lookup(&object, pointer, &oid))
            defer { git_commit_free(object) }
            try GitError.check(git_commit_tree(&tree, object))
            return tree
        }
        let old = try tree(from)
        defer { git_tree_free(old) }
        let new = try tree(to)
        defer { git_tree_free(new) }
        var diff: OpaquePointer?
        try GitError.check(git_diff_tree_to_tree(&diff, pointer, old, new, nil))
        defer { git_diff_free(diff) }
        return (0..<git_diff_num_deltas(diff)).compactMap { index in
            guard let delta = git_diff_get_delta(diff, index)?.pointee, let path = delta.new_file.path ?? delta.old_file.path else { return nil }
            return (String(cString: path), delta.status == GIT_DELTA_ADDED ? "A" : delta.status == GIT_DELTA_DELETED ? "D" : "M")
        }
    }
}
