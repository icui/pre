#if os(iOS) && canImport(PreGit)
import EditorCore
import Foundation
import PreGit
import Security

/// `-PreiPadGitProbe YES` (simulator checks only, see docs/TEMPORARY.md): exercises embedded Git
/// in app storage without a CLI and writes the outcome to `Library/Application Support/GitProbe.json`.
/// The repository is `Documents/GitProbe`, so host Git can inspect it in the app container and a
/// later run reads commits host Git added. `-PreiPadGitProbeNetwork YES` adds HTTPS checks.
enum GitProbe {
    struct Check: Encodable {
        var name: String
        var ok: Bool
        var detail: String
    }

    static func runIfRequested() {
        let stress = UserDefaults.standard.integer(forKey: "PreiPadGitProbeStress")
        if stress > 0 {
            Thread.detachNewThread { commitRepeatedly(stress) }
            return
        }
        guard UserDefaults.standard.bool(forKey: "PreiPadGitProbe") else { return }
        let network = UserDefaults.standard.bool(forKey: "PreiPadGitProbeNetwork")
        Thread.detachNewThread { run(network: network) }
    }

    static func run(network: Bool) {
        try? FileManager.default.removeItem(at: resultURL)
        var checks: [Check] = []
        func record(_ name: String, _ body: () throws -> (Bool, String)) {
            let check: Check
            do {
                let (ok, detail) = try body()
                check = Check(name: name, ok: ok, detail: detail)
            } catch {
                check = Check(name: name, ok: false, detail: "threw \(error)")
            }
            NSLog("[GitProbe] %@ %@: %@", check.ok ? "PASS" : "FAIL", name, check.detail)
            checks.append(check)
        }

        record("library") {
            let features = EmbeddedGit.features.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }
            return (true, "libgit2 \(EmbeddedGit.version); " + features.joined(separator: ", "))
        }

        let root = URL.documentsDirectory.appending(path: "GitProbe", directoryHint: .isDirectory)
        let gitDir = root.appending(path: ".git", directoryHint: .isDirectory)
        var repository: GitRepository?
        var previousHead: String?

        record("open or create") {
            if FileManager.default.fileExists(atPath: gitDir.path) {
                let repo = try GitRepository.open(at: root)
                repository = repo
                guard let head = try repo.headCommit() else { return (true, "opened, unborn branch") }
                previousHead = head.id
                return (true, "read existing HEAD \(head.id) \"\(head.message.trimmed)\" by \(head.author.name), "
                    + "parents \(head.parents), files \(head.files)")
            }
            repository = try GitRepository.create(at: root)
            try write("# Git probe\n\nCreated in the iPad simulator by embedded Git.\n", to: root.appending(path: "notes/README.md"))
            return (true, "created \(root.path)")
        }
        guard let repo = repository else { return finish(checks) }

        let probeFile = root.appending(path: "probe.txt")
        let line = "Probe run at \(ISO8601DateFormatter().string(from: Date()))\n"
        let previous = (try? String(contentsOf: probeFile, encoding: .utf8)) ?? ""
        try? write(previous + line, to: probeFile)
        let paths = ["probe.txt"] + (previousHead == nil ? ["notes/README.md"] : [])

        record("index lock held by another writer") {
            let lock = gitDir.appending(path: "index.lock")
            guard FileManager.default.createFile(atPath: lock.path, contents: nil) else { return (false, "couldn't create lock") }
            defer { try? FileManager.default.removeItem(at: lock) }
            do {
                try repo.stage(paths)
                return (false, "staged despite index.lock")
            } catch let error as GitError {
                let kept = FileManager.default.fileExists(atPath: lock.path)
                return (error.isLocked && kept, "\(error); foreign lock kept: \(kept)")
            }
        }

        record("branch ref lock held by another writer") {
            try repo.stage(paths)
            let lock = gitDir.appending(path: "refs/heads/main.lock")
            try FileManager.default.createDirectory(at: lock.deletingLastPathComponent(), withIntermediateDirectories: true)
            guard FileManager.default.createFile(atPath: lock.path, contents: nil) else { return (false, "couldn't create lock") }
            defer { try? FileManager.default.removeItem(at: lock) }
            do {
                let id = try repo.commit(message: "Should not land", author: signature)
                return (false, "committed \(id) despite main.lock")
            } catch let error as GitError {
                let head = try repo.headCommit()?.id
                let staged = try repo.changedPaths()
                return (error.isLocked && head == previousHead && staged.contains("probe.txt"),
                        "\(error); HEAD unchanged: \(head == previousHead); still staged: \(staged)")
            }
        }

        var newCommit: String?
        record("commit") {
            let id = try repo.commit(message: "Probe commit from iPad simulator\n\nWritten by libgit2 without a Git CLI.\n",
                                     author: signature)
            newCommit = id
            return (true, id)
        }

        record("read commit back") {
            guard let id = newCommit, let head = try repo.headCommit() else { return (false, "no commit") }
            let blob = try repo.file("probe.txt", in: id)
            let disk = try Data(contentsOf: probeFile)
            let parentsOK = head.parents == (previousHead.map { [$0] } ?? [])
            let ok = head.id == id && blob == disk && parentsOK && head.files.contains("probe.txt")
                && head.message.hasPrefix("Probe commit from iPad simulator")
            return (ok, "HEAD \(head.id), parents \(head.parents), files \(head.files), probe.txt \(blob.count) bytes matches disk: \(blob == disk)")
        }

        record("clean after commit") {
            let changed = try repo.changedPaths()
            return (changed.isEmpty, changed.isEmpty ? "no changes" : "changed: \(changed)")
        }

        record("no lock files left") {
            let locks = FileManager.default.enumerator(atPath: gitDir.path)?
                .compactMap { $0 as? String }.filter { $0.hasSuffix(".lock") } ?? []
            return (locks.isEmpty, locks.isEmpty ? "none" : "\(locks)")
        }

        record("unknown repository extensions refused") {
            var results: [String] = []
            var ok = true
            for (name, value) in [("preprobeunknown", "true"), ("objectformat", "sha256"), ("worktreeconfig", "true")] {
                let dir = FileManager.default.temporaryDirectory.appending(path: "ext-\(name)-\(UUID().uuidString)")
                defer { try? FileManager.default.removeItem(at: dir) }
                _ = try GitRepository.create(at: dir)
                let config = dir.appending(path: ".git/config")
                var text = try String(contentsOf: config, encoding: .utf8)
                text = text.replacingOccurrences(of: "repositoryformatversion = 0", with: "repositoryformatversion = 1")
                text += "[extensions]\n\t\(name) = \(value)\n"
                try text.write(to: config, atomically: true, encoding: .utf8)
                do {
                    _ = try GitRepository.open(at: dir)
                    results.append("\(name): opened")
                    if name != "worktreeconfig" { ok = false }
                } catch {
                    results.append("\(name): refused (\(error))")
                }
            }
            return (ok, results.joined(separator: "; "))
        }

        // Repositories host Git made with features libgit2 may lack (see scripts/verify-ipad-git.sh):
        // each must either work or be refused before anything is written.
        let hostRepos = URL.applicationSupportDirectory.appending(path: "GitProbeHostRepos", directoryHint: .isDirectory)
        let names = (try? FileManager.default.contentsOfDirectory(atPath: hostRepos.path))?.sorted() ?? []
        for name in names where !name.hasPrefix(".") {
            record("host repository \(name)") {
                let dir = hostRepos.appending(path: name, directoryHint: .isDirectory)
                let repo: GitRepository
                do { repo = try GitRepository.open(at: dir) } catch { return (true, "refused at open: \(error)") }
                let head = try repo.headCommit()
                try write("changed on iPad\n", to: dir.appending(path: "file.txt"))
                do {
                    try repo.stage(["file.txt"])
                    let id = try repo.commit(message: "iPad commit in \(name)", author: signature)
                    return (true, "read HEAD \(head?.id ?? "none"), committed \(id)")
                } catch {
                    return (true, "read HEAD \(head?.id ?? "none"), write refused: \(error)")
                }
            }
        }

        // Step 12 offline workflow: init, two-hunk partial staging, commit, reopen, branches,
        // conflict resolution, and stale-lock recovery.
        let step12Root = URL.documentsDirectory.appending(path: "GitStep12", directoryHint: .isDirectory)
        record("step12 init, hunk stage, commit and reopen") {
            try? FileManager.default.removeItem(at: step12Root)
            _ = try GitRepository.create(at: step12Root, initialBranch: "main")
            let fileURL = step12Root.appending(path: "notes.txt")
            let baseLines = (1...20).map { "line \($0)" }.joined(separator: "\n") + "\n"
            try write(baseLines, to: fileURL)
            let repo = try GitRepository.open(at: step12Root)
            try repo.stage(["notes.txt"])
            _ = try repo.commit(message: "Initial commit", author: signature)

            // Edit two separated hunks (line 2 and line 19).
            let editedLines = (1...20).map { i -> String in
                if i == 2 { return "line 2 edited" }
                if i == 19 { return "line 19 edited" }
                return "line \(i)"
            }.joined(separator: "\n") + "\n"
            try write(editedLines, to: fileURL)

            let patchData = try repo.patchText(for: "notes.txt", staged: false)
            guard let hunks = GitHunkPatch(patchData), hunks.hunks.count == 2 else {
                return (false, "expected 2 hunks, got \(GitHunkPatch(patchData)?.hunks.count ?? 0)")
            }
            try repo.applyToIndex(hunks.patch(for: 0), reverse: false)
            let commitID = try repo.commit(message: "Commit first hunk only", author: signature)

            // Reopen from scratch and verify line 2 is committed while line 19 remains unstaged.
            let reopened = try GitRepository.open(at: step12Root)
            let headBlob = String(decoding: try reopened.file("notes.txt", in: commitID), as: UTF8.self)
            let diskText = try String(contentsOf: fileURL, encoding: .utf8)
            let status = try reopened.status()
            let ok = headBlob.contains("line 2 edited") && !headBlob.contains("line 19 edited")
                && diskText.contains("line 19 edited")
                && status.entries.count == 1 && status.entries[0].index == "." && status.entries[0].worktree == "M"
            return (ok, "commit \(commitID.prefix(7)); head has hunk 1 only, worktree keeps hunk 2, status=\(status.entries.map { "\($0.index)\($0.worktree) \($0.path)" })")
        }

        record("step12 create and switch branches") {
            let repo = try GitRepository.open(at: step12Root)
            try repo.createBranch("feature")
            let onFeature = try repo.status().branch
            try repo.switchBranch("main")
            let onMain = try repo.status().branch
            let branches = try repo.branches().map(\.name)
            let ok = onFeature == "feature" && onMain == "main" && branches == ["feature", "main"]
            return (ok, "branches=\(branches), switched feature -> main")
        }

        record("step12 stale lock detection and recovery") {
            let repo = try GitRepository.open(at: step12Root)
            let lock = step12Root.appending(path: ".git/refs/heads/main.lock")
            guard FileManager.default.createFile(atPath: lock.path, contents: nil) else {
                return (false, "couldn't create simulated stale lock")
            }
            let limitations = try repo.limitations()
            let detected = limitations.contains { if case .staleLocks(let paths) = $0 { return paths.contains("refs/heads/main.lock") } else { return false } }
            try repo.removeStaleLocks()
            try repo.stage(["notes.txt"])
            let id = try repo.commit(message: "Commit second hunk after lock recovery", author: signature)
            let clean = try repo.status().entries.isEmpty
            return (detected && clean, "detected stale lock: \(detected), recovered commit \(id.prefix(7)), clean: \(clean)")
        }

        let conflictDir = hostRepos.appending(path: "merge-conflict", directoryHint: .isDirectory)
        if FileManager.default.fileExists(atPath: conflictDir.path) {
            record("step12 resolve fixture merge conflict") {
                let repo = try GitRepository.open(at: conflictDir)
                let before = try repo.conflicts()
                try repo.takeConflictSide("both.txt", ours: true)
                try repo.takeConflictSide("delete-modify.txt", ours: true)
                try repo.takeConflictSide("modify-delete.txt", ours: false)
                try repo.stage(["both.txt", "added-both.txt"])
                let mergeCommit = try repo.commit(message: "Resolve merge conflict on iPad", author: signature)
                let after = try repo.status()
                let ok = !before.isEmpty && after.operation == "none" && after.entries.isEmpty
                return (ok, "resolved \(before.count) conflicts -> \(mergeCommit.prefix(7)), operation=\(after.operation), clean=\(after.entries.isEmpty)")
            }
        }

        record("Keychain credential storage") {
            let service = "dev.ccui.pre.git-probe"
            let base: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                       kSecAttrService as String: service,
                                       kSecAttrAccount as String: "https://example.invalid"]
            SecItemDelete(base as CFDictionary)
            var add = base
            add[kSecValueData as String] = Data("probe-token".utf8)
            add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            let added = SecItemAdd(add as CFDictionary, nil)
            var query = base
            query[kSecReturnData as String] = true
            var out: CFTypeRef?
            let read = SecItemCopyMatching(query as CFDictionary, &out)
            let value = (out as? Data).map { String(decoding: $0, as: UTF8.self) }
            let deleted = SecItemDelete(base as CFDictionary)
            return (added == errSecSuccess && read == errSecSuccess && value == "probe-token" && deleted == errSecSuccess,
                    "add \(added), read \(read) value matches: \(value == "probe-token"), delete \(deleted)")
        }

        if network {
            record("HTTPS ls-remote, trusted certificate") {
                let transport = GitTransportCallbacks()
                let refs = try GitRepository.listRemote("https://github.com/libgit2/TestGitRepository", transport: transport)
                return (!refs.isEmpty && transport.certificateChecks.allSatisfy(\.valid),
                        "\(refs.count) refs, HEAD \(refs["HEAD"] ?? "?"), certificate checks \(transport.certificateChecks)")
            }
            record("HTTPS clone and read HEAD") {
                let dir = FileManager.default.temporaryDirectory.appending(path: "clone-\(UUID().uuidString)")
                defer { try? FileManager.default.removeItem(at: dir) }
                let clone = try GitRepository.clone("https://github.com/libgit2/TestGitRepository", to: dir)
                guard let head = try clone.headCommit() else { return (false, "no HEAD") }
                let changed = try clone.changedPaths()
                return (changed.isEmpty, "HEAD \(head.id) \"\(head.message.trimmed)\", \(head.files.count) files, clean: \(changed.isEmpty)")
            }
            record("HTTPS self-signed certificate rejected") {
                let transport = GitTransportCallbacks()
                do {
                    _ = try GitRepository.listRemote("https://self-signed.badssl.com/repo.git", transport: transport)
                    return (false, "connected")
                } catch let error as GitError {
                    // SecureTransport reports this as a generic error, not GIT_ECERTIFICATE; the
                    // certificate callback's `valid` is what tells Pre the certificate was the cause.
                    let rejected = transport.certificateChecks.contains { !$0.valid }
                    return (rejected, "\(error); checks \(transport.certificateChecks)")
                }
            }
            record("HTTPS authentication request and failure") {
                let transport = GitTransportCallbacks()
                transport.credentials = { _, attempt in attempt == 1 ? ("x-access-token", "not-a-real-token") : nil }
                do {
                    _ = try GitRepository.listRemote("https://github.com/pre-probe-missing/missing-repository.git", transport: transport)
                    return (false, "connected")
                } catch let error as GitError {
                    return (transport.credentialRequests == 2, "\(error); credential requests \(transport.credentialRequests)")
                }
            }
        }
        finish(checks)
    }

    /// `-PreiPadGitProbeStress N`: N commits of a 1 MB file in `Documents/GitStress`, for killing
    /// the app mid-write from the Mac and checking the repository with host Git afterwards.
    static func commitRepeatedly(_ count: Int) {
        let root = URL.documentsDirectory.appending(path: "GitStress", directoryHint: .isDirectory)
        do {
            let repo = FileManager.default.fileExists(atPath: root.appending(path: ".git").path)
                ? try GitRepository.open(at: root) : try GitRepository.create(at: root)
            let file = root.appending(path: "data.bin")
            for i in 1...count {
                var bytes = Data(count: 1 << 20)
                bytes.withUnsafeMutableBytes { _ = SecRandomCopyBytes(kSecRandomDefault, $0.count, $0.baseAddress!) }
                try bytes.write(to: file)
                try repo.stage(["data.bin"])
                try repo.commit(message: "Stress commit \(i)", author: signature)
                if i % 10 == 0 { NSLog("[GitProbe] stress commit %d", i) }
            }
            NSLog("[GitProbe] stress done")
        } catch {
            NSLog("[GitProbe] stress failed: %@", "\(error)")
        }
    }

    private static let resultURL = URL.applicationSupportDirectory.appending(path: "GitProbe.json")
    private static let signature = GitSignature(name: "Pre iPad Probe", email: "probe@pre.invalid")

    private static func write(_ text: String, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
    }

    private static func finish(_ checks: [Check]) {
        try? FileManager.default.createDirectory(at: resultURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        if let data = try? encoder.encode(checks) { try? data.write(to: resultURL, options: .atomic) }
        NSLog("[GitProbe] done: %d of %d passed", checks.filter(\.ok).count, checks.count)
    }
}

private extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}
#endif
