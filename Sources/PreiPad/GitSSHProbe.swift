#if os(iOS) && canImport(PreGit)
import CryptoKit
import EditorCore
import Foundation
import PreGit
import PreHostClient
import PreSSH

/// `-PreiPadGitSSHProbe <ssh URL>` (simulator checks only, see docs/TEMPORARY.md): SSH remotes
/// through the same model calls as the clone sheet, the Changes buttons and the server-key alert.
/// `scripts/verify-ipad-git-ssh.sh` authorizes this simulator's key, commits as someone else and
/// checks the host when the probe asks (`wait-<step>` / `go-<step>` files in `Library/Application
/// Support/GitSSHProbe`). Clones into `Documents/GitSSHProbe`; results go to `result.json`.
@MainActor
enum GitSSHProbe {
    private struct Check: Encodable { var name: String; var ok: Bool; var detail: String }
    private static let folder = URL.applicationSupportDirectory.appending(path: "GitSSHProbe", directoryHint: .isDirectory)
    private static var checks: [Check] = []

    static func runIfRequested(_ model: IPadModel) {
        guard let url = UserDefaults.standard.string(forKey: "PreiPadGitSSHProbe"), !url.isEmpty else { return }
        Task {
            let trusted = KnownHostsFile.trusted.url
            let before = try? Data(contentsOf: trusted)
            await run(url, model)
            // Leave the simulator's trusted servers as they were.
            if let before { try? before.write(to: trusted, options: .atomic) } else { try? FileManager.default.removeItem(at: trusted) }
            try? JSONEncoder().encode(checks).write(to: folder.appending(path: "result.json"), options: .atomic)
        }
    }

    private static func record(_ name: String, _ ok: Bool, _ detail: String) {
        checks.append(Check(name: name, ok: ok, detail: detail))
    }

    private static func run(_ url: String, _ model: IPadModel) async {
        guard let address = GitSSHAddress(url), let key = try? DeviceSSHKey.loadOrCreate() else {
            return record("setup", false, "no key or a bad URL")
        }
        let name = "GitSSHProbe"
        let root = URL.documentsDirectory.appending(path: name, directoryHint: .isDirectory)
        try? FileManager.default.removeItem(at: root)
        let keyName = HostAddress.keyName(address.host, port: address.port)
        try? KnownHostsFile.trusted.forget(keyName)
        try? Data((key.publicKeyLine + "\n").utf8).write(to: folder.appending(path: "device_key.pub"))
        func clone(preview: Bool) async -> IPadModel.CloneOutcome {
            await model.cloneRepository(from: url, named: name, credential: nil, preview: preview)
        }

        // The clone sheet's Preview: an unknown server, then a key the server doesn't accept yet.
        guard case .server(let unknown) = await clone(preview: true), case .trust(let offer) = unknown.kind else {
            return record("unknown server asks for trust", false, "it didn't")
        }
        record("unknown server asks for trust", true, offer.fingerprints.joined(separator: ", "))
        try? unknown.resolve()
        let unauthorized = await clone(preview: true)
        if case .server(let refused) = unauthorized, case .keyRefused = refused.kind {
            record("unauthorized key is refused", true, refused.title)
        } else { record("unauthorized key is refused", false, "\(unauthorized)") }
        await handshake("authorize")
        if case .preview(let branch) = await clone(preview: true) { record("preview", branch == "main", branch) } else { record("preview", false, "failed") }
        let outcome = await clone(preview: false)
        guard case .cloned = outcome, await until({ model.git?.root.lastPathComponent == name }) else {
            return record("clone opens the project", false, "\(outcome)")
        }
        record("clone opens the project", model.git?.status.upstream == "origin/main", "upstream \(model.git?.status.upstream ?? "none")")
        func head() async -> String { (try? await model.gitService?.status().oid) ?? "none" }
        func remote(_ action: () -> Void) async {
            model.gitActionError = nil
            action()
            await Task.yield()
            _ = await until { model.remoteAction != nil || model.gitServerRequest != nil || model.gitActionError != nil }
            _ = await until { model.remoteAction == nil }
        }

        // Someone else's commit: Fetch sees it, then Pull merges it with one made here.
        do {
            try Data("from the iPad\n".utf8).write(to: root.appending(path: "ipad.txt"))
            let repository = try GitRepository.open(at: root)
            try repository.stage(["ipad.txt"])
            try repository.commit(message: "iPad commit", author: GitSignature(name: "iPad Probe", email: "ipad@pre.invalid"))
        } catch { return record("commit", false, "\(error)") }
        await handshake("collaborator-commit")
        await remote { model.fetch() }
        let behind = (try? await model.gitService?.status().behind) ?? 0
        record("fetch", behind == 1 && model.gitActionError == nil, "behind \(behind) \(model.gitActionError ?? "")")
        await remote { model.push() }
        record("push while behind offers Pull", model.pushRejectedBranch == "main", model.gitActionError ?? "rejected")
        model.pushRejectedBranch = nil
        await remote { model.pull() }
        let merged = FileManager.default.fileExists(atPath: root.appending(path: "collaborator.txt").path)
        let message = (try? GitRepository.open(at: root).headCommit()?.message) ?? ""
        record("pull merges", merged && model.gitActionError == nil, "\(message.trimmingCharacters(in: .whitespacesAndNewlines)) \(model.gitActionError ?? "")")
        await remote { model.push() }
        try? await Data(head().utf8).write(to: folder.appending(path: "pushed"))
        record("push", model.gitActionError == nil && model.pushRejectedBranch == nil, model.gitActionError ?? model.pushRejectedBranch.map { "rejected on \($0)" } ?? "pushed")
        await handshake("verify-push")

        // The server's key changed since it was trusted: forget it, trust the new one, carry on.
        try? KnownHostsFile.trusted.forget(keyName)
        let other = SSHClientKey(Curve25519.Signing.PrivateKey()).publicKeyLine
        try? KnownHostsFile.trusted.trust(HostKeyOffer(lines: "\(keyName) \(other)\n", fingerprints: []))
        await remote { model.fetch() }
        guard let changed = model.gitServerRequest, case .changed = changed.kind else {
            return record("changed server key stops the fetch", false, model.gitActionError ?? "it didn't")
        }
        record("changed server key stops the fetch", true, changed.title)
        await handshake("capture-changed")
        model.gitServerRequest = nil
        try? await Task.sleep(for: .seconds(1))
        try? changed.resolve()
        guard await until({ model.gitServerRequest != nil }), let again = model.gitServerRequest, case .trust = again.kind else {
            return record("the new key is shown", false, model.gitActionError ?? "it wasn't")
        }
        record("the new key is shown", true, again.title)
        await handshake("capture-trust")
        model.gitServerRequest = nil
        _ = await until { model.remoteAction == nil }
        await remote { try? again.resolve() }
        record("fetch works after trusting it", model.gitActionError == nil && model.gitServerRequest == nil, model.gitActionError ?? "fetched")
    }

    private static func until(_ ready: () -> Bool) async -> Bool {
        for _ in 0..<600 {
            if ready() { return true }
            try? await Task.sleep(for: .milliseconds(25))
        }
        return false
    }

    private static func handshake(_ step: String) async {
        FileManager.default.createFile(atPath: folder.appending(path: "wait-\(step)").path, contents: nil)
        _ = await until { FileManager.default.fileExists(atPath: folder.appending(path: "go-\(step)").path) }
    }
}
#endif
