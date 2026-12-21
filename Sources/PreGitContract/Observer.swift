import CryptoKit
import EditorCore
import Foundation

/// Host Git as a neutral observer: both backends' results are read back the same way, so
/// differences come from what the backend wrote. Reads never take locks or refresh the index.
enum HostGit {
    static let executable = "/usr/bin/git"

    static func run(_ args: [String], in dir: URL, stdin: Data? = nil, action: Bool = false) async -> ProcessOutput {
        let environment = action
            ? ["GIT_TERMINAL_PROMPT": "0", "LC_ALL": "C", "GIT_EDITOR": "true"]
            : GitRead.environment
        let request = ProcessRequest(executable: executable, arguments: GitRead.arguments(args), workingDirectory: dir,
                                     environmentAdditions: environment, stdin: stdin)
        return await ProcessRunner.shared.startBuffered(request).wait(timeout: 120)
    }

    static func message(_ output: ProcessOutput) -> String {
        [output.stderrText, output.stdoutText].map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty } ?? "git exited with \(output.outcome)"
    }
}

/// Paths in report lines: backslash, newline and tab escaped so every record stays one line.
func escaped(_ path: String) -> String {
    path.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\n", with: "\\n")
        .replacingOccurrences(of: "\t", with: "\\t")
}

/// Byte-for-byte equality: Swift's `==` treats NFC and NFD spellings as equal, Git doesn't.
func sameLines(_ a: [String], _ b: [String]) -> Bool {
    a.count == b.count && zip(a, b).allSatisfy { $0.utf8.elementsEqual($1.utf8) }
}

func byteOrder(_ a: String, _ b: String) -> Bool { a.utf8.lexicographicallyPrecedes(b.utf8) }

enum Observer {
    /// HEAD, every ref, index entries, worktree files, the operation in progress, lock files,
    /// branch and remote configuration, and an fsck verdict, one record per line.
    static func state(_ repo: URL) async -> [String] {
        var lines: [String] = []
        let symbolic = await HostGit.run(["symbolic-ref", "-q", "HEAD"], in: repo)
        if symbolic.outcome.isSuccess {
            lines.append("HEAD -> \(symbolic.stdoutText.trimmingCharacters(in: .newlines))")
        } else {
            let head = await HostGit.run(["rev-parse", "--verify", "-q", "HEAD"], in: repo)
            lines.append("HEAD detached \(head.stdoutText.trimmingCharacters(in: .newlines))")
        }
        let refs = await HostGit.run(["for-each-ref", "--format=%(refname) %(objectname)%00"], in: repo)
        lines += records(refs.stdout).map { "ref \($0)" }
        let index = await HostGit.run(["ls-files", "--stage", "-z"], in: repo)
        lines += records(index.stdout).map { record in
            let parts = record.split(separator: "\t", maxSplits: 1)
            return "index \(parts[0]) \(escaped(parts.count > 1 ? String(parts[1]) : ""))"
        }
        lines += worktree(repo)
        lines.append("operation \(await operation(repo))")
        let gitDir = await gitDirectory(repo)
        lines += locks(gitDir).map { "lock \($0)" }
        let config = await HostGit.run(["config", "--local", "-z", "--get-regexp", "^(branch|remote)\\."], in: repo)
        lines += records(config.stdout).map { "config " + $0.replacingOccurrences(of: "\n", with: "=") }.sorted(by: byteOrder)
        let fsck = await HostGit.run(["fsck", "--full", "--strict", "--no-dangling", "--no-progress"], in: repo)
        lines.append(fsck.outcome.isSuccess ? "fsck ok" : "fsck failed: \(HostGit.message(fsck).split(separator: "\n").first ?? "")")
        return lines
    }

    static func operation(_ repo: URL) async -> String {
        let probe = await HostGit.run(GitOperation.probeArguments + ["--git-path", "REVERT_HEAD"], in: repo)
        let paths = probe.stdoutText.split(separator: "\n").map(String.init)
        func exists(_ path: String) -> Bool { FileManager.default.fileExists(atPath: URL(fileURLWithPath: path, relativeTo: repo).path) }
        switch GitOperation.inProgress(paths: paths, exists: exists) {
        case .merge: return "merge"
        case .rebase: return "rebase"
        case .cherryPick: return "cherry-pick"
        case nil: return paths.count == 5 && exists(paths[4]) ? "revert" : "none"
        }
    }

    static func gitDirectory(_ repo: URL) async -> URL {
        let output = await HostGit.run(["rev-parse", "--path-format=absolute", "--git-dir"], in: repo)
        return URL(fileURLWithPath: output.stdoutText.trimmingCharacters(in: .newlines), isDirectory: true)
    }

    static func locks(_ gitDir: URL) -> [String] {
        guard let walker = FileManager.default.enumerator(at: gitDir, includingPropertiesForKeys: nil) else { return [] }
        return walker.compactMap { item in
            guard let url = item as? URL, url.pathExtension == "lock" else { return nil }
            return String(url.path.dropFirst(gitDir.path.count + 1))
        }.sorted(by: byteOrder)
    }

    /// SHA-256 of the index file's bytes, to prove an operation never wrote it.
    static func indexFileDigest(_ repo: URL) async -> String {
        let data = (try? Data(contentsOf: await gitDirectory(repo).appending(path: "index"))) ?? Data()
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// Every file outside `.git` (and outside submodules' own `.git`): kind and content digest.
    private static func worktree(_ repo: URL) -> [String] {
        let fm = FileManager.default
        let root = repo.resolvingSymlinksInPath().path
        guard let walker = fm.enumerator(atPath: root) else { return [] }
        var lines: [String] = []
        while let relative = walker.nextObject() as? String {
            let name = (relative as NSString).lastPathComponent
            if name == ".git" { walker.skipDescendants(); continue }
            let path = root + "/" + relative
            guard let attributes = try? fm.attributesOfItem(atPath: path), let type = attributes[.type] as? FileAttributeType else { continue }
            switch type {
            case .typeSymbolicLink:
                lines.append("file \(escaped(relative)) link \(escaped((try? fm.destinationOfSymbolicLink(atPath: path)) ?? "?"))")
            case .typeRegular:
                let data = fm.contents(atPath: path) ?? Data()
                let digest = SHA256.hash(data: data).prefix(8).map { String(format: "%02x", $0) }.joined()
                let mode = ((attributes[.posixPermissions] as? Int) ?? 0) & 0o111 != 0 ? "exec" : "file"
                lines.append("file \(escaped(relative)) \(mode) \(digest)")
            default:
                continue
            }
        }
        return lines.sorted(by: byteOrder)
    }

    static func records(_ data: Data) -> [String] {
        data.split(separator: 0).map { String(decoding: $0, as: UTF8.self).trimmingCharacters(in: CharacterSet(charactersIn: "\n")) }
            .filter { !$0.isEmpty }
    }
}
