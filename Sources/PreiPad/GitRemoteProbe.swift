#if os(iOS) && canImport(PreGit)
import EditorCore
import Foundation
import PreGit

/// `-PreiPadGitRemoteProbe <base URL>` (simulator checks only, see docs/TEMPORARY.md): plan
/// step 13's remote checks through `EmbeddedGitService` and the Keychain store the Git UI uses,
/// against `scripts/git-http-remote.py`. `scripts/verify-ipad-git-remotes.sh` serves the remote,
/// makes the other collaborator's commits when the probe asks (`wait-<step>` / `go-<step>`
/// files in `Library/Application Support/GitRemoteProbe`), and checks the remote with host Git.
/// The repository is the project `Documents/GitRemoteProbe`; results go to `result.json`.
enum GitRemoteProbe {
    struct Check: Encodable {
        var name: String
        var ok: Bool
        var detail: String
    }

    static let folder = URL.applicationSupportDirectory.appending(path: "GitRemoteProbe", directoryHint: .isDirectory)

    static func runIfRequested() {
        guard let base = UserDefaults.standard.string(forKey: "PreiPadGitRemoteProbe"), !base.isEmpty else { return }
        let untrusted = UserDefaults.standard.string(forKey: "PreiPadGitRemoteProbeUntrusted")
        Task.detached { await run(base: base, untrusted: untrusted) }
    }

    static func run(base: String, untrusted: String?) async {
        var checks: [Check] = []
        func record(_ name: String, _ ok: Bool, _ detail: String) {
            NSLog("[GitRemoteProbe] %@ %@: %@", ok ? "PASS" : "FAIL", name, detail)
            checks.append(Check(name: name, ok: ok, detail: detail))
        }
        defer { finish(checks) }

        let fm = FileManager.default
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let config = (try? JSONDecoder().decode([String: String].self, from: Data(contentsOf: folder.appending(path: "config.json")))) ?? [:]
        guard let user = config["user"], let token = config["token"] else {
            return record("config", false, "no config.json with user and token")
        }
        let url = "\(base)/private.git"
        let store = GitCredentialStore()
        let key = GitRemoteURL.credentialKey(url) ?? url
        try? store.remove(key: key)
        let root = URL.documentsDirectory.appending(path: "GitRemoteProbe", directoryHint: .isDirectory)
        try? fm.removeItem(at: root)
        let signature = GitSignature(name: "iPad Probe", email: "ipad@pre.invalid")
        let keychain: EmbeddedGitService.Credentials = { store.credential(for: $0) }
        let git = EmbeddedGitService(root: root, signature: { _ in signature }, credentials: keychain)

        func expectAuthentication(_ name: String, _ body: () async throws -> Void) async {
            do {
                try await body()
                record(name, false, "succeeded")
            } catch GitRemoteError.authentication(let failedKey, _) {
                record(name, failedKey == key, "authentication required for \(failedKey)")
            } catch {
                record(name, false, "\(error)")
            }
        }

        // Clone: without credentials, with a wrong token, then with the right one.
        await expectAuthentication("clone without credentials fails fast") {
            try await EmbeddedGitService.clone(url, into: root, credentials: { _ in nil })
        }
        await expectAuthentication("clone with a wrong token fails fast") {
            try await EmbeddedGitService.clone(url, into: root, credentials: { _ in GitCredential(user: user, secret: "wrong") })
        }
        record("failed clones leave nothing", !fm.fileExists(atPath: root.appending(path: ".git").path), root.path)
        do {
            try await EmbeddedGitService.clone(url, into: root, credentials: { _ in GitCredential(user: user, secret: token) })
            try store.save(GitCredential(user: user, secret: token), for: url)
            let saved = store.credential(for: url)
            let status = try await git.status()
            record("clone private repository", saved?.secret == token && status.upstream == "origin/main",
                   "HEAD \(status.oid) upstream \(status.upstream); Keychain has \(store.entries().map(\.key))")
        } catch {
            return record("clone private repository", false, "\(error)")
        }

        // Fetch and pull a commit someone else pushed.
        await handshake("collaborator-commit")
        do {
            try await git.fetch()
            let fetched = try await git.status()
            try await git.pull()
            let pulled = try await git.status()
            let expected = (try? String(contentsOf: folder.appending(path: "collaborator-commit"), encoding: .utf8))?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            record("fetch and pull another commit", fetched.behind == 1 && pulled.behind == 0 && pulled.oid == expected,
                   "behind \(fetched.behind) after fetch; HEAD \(pulled.oid) after pull")
        } catch {
            record("fetch and pull another commit", false, "\(error)")
        }

        // Commit offline, fail to push, then push once the network is back.
        await handshake("offline")
        do {
            try Data("written offline\n".utf8).write(to: root.appending(path: "offline.txt"))
            try await git.stage([GitChange(path: "offline.txt", original: nil, index: ".", worktree: "?", conflicted: false)])
            let commit = try await git.commit("Offline commit on iPad", GitCommitRequest(scope: .staged))
            do {
                try await git.push(force: false)
                record("push while offline fails", false, "pushed")
            } catch {
                let status = try await git.status()
                record("push while offline fails", status.oid == commit && status.ahead == 1, "\(error.localizedDescription); HEAD kept, ahead \(status.ahead)")
            }
            await handshake("online")
            try await git.push(force: false)
            let status = try await git.status()
            try commit.write(to: folder.appending(path: "pushed-offline-commit"), atomically: true, encoding: .utf8)
            record("push the offline commit", status.ahead == 0, "pushed \(commit)")
        } catch {
            record("push the offline commit", false, "\(error)")
        }
        await handshake("verify-offline-commit")

        // A refused token keeps local work and asks again.
        do {
            try Data("unsaved edit\n".utf8).write(to: root.appending(path: "offline.txt"))
            try Data("committed, not pushed\n".utf8).write(to: root.appending(path: "auth.txt"))
            try await git.stage([GitChange(path: "auth.txt", original: nil, index: ".", worktree: "?", conflicted: false)])
            let commit = try await git.commit("Commit before a refused push", GitCommitRequest(scope: .staged))
            try store.save(GitCredential(user: user, secret: "revoked"), for: url)
            await expectAuthentication("push with a refused token asks again") { try await git.push(force: false) }
            let status = try await git.status()
            let edit = (try? String(contentsOf: root.appending(path: "offline.txt"), encoding: .utf8)) ?? ""
            record("refused authentication keeps local work", status.oid == commit && status.ahead == 1 && edit == "unsaved edit\n",
                   "HEAD \(status.oid) ahead \(status.ahead); edit kept: \(edit == "unsaved edit\n")")
            try store.save(GitCredential(user: user, secret: token), for: url)
            try await git.discard(try await git.status().changes.filter { $0.path == "offline.txt" })
        } catch {
            record("refused authentication keeps local work", false, "\(error)")
        }

        // The remote moved on: the push is rejected, then a conflicting pull is resolved and pushed.
        await handshake("collaborator-conflict")
        do {
            let before = try await git.status()
            do {
                try await git.push(force: false)
                record("rejected push keeps local work", false, "pushed")
            } catch GitServiceError.pushRejected(let message) {
                let after = try await git.status()
                record("rejected push keeps local work", after.oid == before.oid && after.ahead == before.ahead,
                       "\(message.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: "\n").first ?? ""); HEAD kept")
            }
            do {
                try await git.pull()
                record("pull stops on the conflict", false, "merged without a conflict")
            } catch {
                let conflicts = try await git.conflicts().map(\.path)
                let operation = try await git.operation()
                record("pull stops on the conflict", operation == .merge && conflicts == ["auth.txt"],
                       "\(error.localizedDescription); conflicts \(conflicts)")
            }
            try Data("committed, not pushed\nresolved on iPad\n".utf8).write(to: root.appending(path: "auth.txt"))
            try await git.stage(try await git.status().changes.filter { $0.path == "auth.txt" })
            let message = try await git.mergeMessage() ?? "Merge"
            let merge = try await git.commit(message, GitCommitRequest(scope: .staged))
            try await git.push(force: false)
            let detail = try await git.commitDetail(merge)
            let status = try await git.status()
            try merge.write(to: folder.appending(path: "pushed-merge"), atomically: true, encoding: .utf8)
            record("resolve the conflict and push", detail.parents.count == 2 && status.ahead == 0 && status.behind == 0,
                   "merge \(merge) parents \(detail.parents.count): \(message)")
        } catch {
            record("resolve the conflict and push", false, "\(error)")
        }
        await handshake("verify-merge")

        // The connection drops after the server applied the push: Pre checks the remote ref and
        // records the push instead of offering it again.
        await handshake("drop-next-push")
        do {
            try Data("pushed as the connection dropped\n".utf8).write(to: root.appending(path: "drop.txt"))
            try await git.stage([GitChange(path: "drop.txt", original: nil, index: ".", worktree: "?", conflicted: false)])
            let commit = try await git.commit("Commit pushed during a disconnect", GitCommitRequest(scope: .staged))
            try await git.push(force: false)
            let status = try await git.status()
            try commit.write(to: folder.appending(path: "pushed-during-drop"), atomically: true, encoding: .utf8)
            record("disconnect during push reconciles the remote ref", status.ahead == 0, "pushed \(commit); ahead \(status.ahead)")
            try await git.push(force: false)
            record("retry after reconciling is a no-op", try await git.status().ahead == 0, "pushed again without error")
        } catch {
            record("disconnect during push reconciles the remote ref", false, "\(error)")
        }
        await handshake("verify-drop")

        // Server identity: an untrusted certificate stops the connection before anything is sent.
        if let untrusted {
            do {
                let target = fm.temporaryDirectory.appending(path: "untrusted-\(UUID().uuidString)")
                try await EmbeddedGitService.clone(untrusted, into: target, credentials: { _ in GitCredential(user: user, secret: token) })
                record("untrusted server refused", false, "cloned")
            } catch GitRemoteError.untrustedServer(let host) {
                record("untrusted server refused", true, "untrusted \(host)")
            } catch {
                record("untrusted server refused", false, "\(error)")
            }
        }
        record("unsupported transports refused", GitRemoteURL.problem("git@github.com:o/r.git") != nil
               && GitRemoteURL.problem("http://example.com/r.git") != nil && GitRemoteURL.problem("https://example.com/r.git") == nil,
               "SSH, git:// and remote plain HTTP are refused before connecting")
    }

    /// Tells the script the probe reached `step` and waits (up to 60 s) for it to answer.
    private static func handshake(_ step: String) async {
        let go = folder.appending(path: "go-\(step)")
        FileManager.default.createFile(atPath: folder.appending(path: "wait-\(step)").path, contents: nil)
        for _ in 0..<240 {
            if FileManager.default.fileExists(atPath: go.path) { return }
            try? await Task.sleep(for: .milliseconds(250))
        }
        NSLog("[GitRemoteProbe] no answer for %@", step)
    }

    private static func finish(_ checks: [Check]) {
        let data = (try? JSONEncoder().encode(checks)) ?? Data("[]".utf8)
        try? data.write(to: folder.appending(path: "result.json"), options: .atomic)
    }
}
#endif
