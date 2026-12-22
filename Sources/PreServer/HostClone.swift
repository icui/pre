#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif
import Foundation
import PreExecution

/// SSH grants the account access. A registration is only a hint, pinned to the
/// actual Git directory so replacing a checkout invalidates its registration.
struct HostClone: Sendable {
    let home: String
    private let refused = ServerFailure.git(message: "Use an accessible, account-owned checkout with a local branch. Check its path and registration.")

    private func registry() throws -> [String: String] {
        let url = URL(fileURLWithPath: home + "/.pre/workspaces.json")
        guard FileManager.default.fileExists(atPath: url.path) else { return [:] }
        try check(url.path, directory: false)
        return try JSONDecoder().decode([String: String].self, from: Data(contentsOf: url))
    }

    @discardableResult
    private func check(_ path: String, directory: Bool = true) throws -> String {
        guard path.hasPrefix("/"), !path.utf8.contains(0), let canonical = realpath(path, nil) else { throw refused }
        defer { free(canonical) }
        var info = stat()
        guard String(cString: canonical) == path,
              lstat(path, &info) == 0, info.st_uid == getuid(),
              info.st_mode & S_IFMT == (directory ? S_IFDIR : S_IFREG),
              access(path, directory ? R_OK | X_OK : R_OK) == 0 else { throw refused }
        return "\(info.st_dev):\(info.st_ino)"
    }

    func projects() throws -> [String] {
        let entries = try registry()
        return entries.keys.filter { (try? inspect($0, entries: entries)) != nil }.sorted()
    }

    func preview(_ path: String) throws -> CloneSource {
        try inspect(path, entries: registry())
    }

    private func inspect(_ path: String, entries: [String: String]) throws -> CloneSource {
        try check(path)
        let git = path + "/.git"
        let identity = try check(git)
        guard entries[path] == nil || entries[path] == identity else { throw refused }
        try check(git + "/objects")
        try check(git + "/refs")
        try check(git + "/HEAD", directory: false)
        let head = try String(contentsOfFile: git + "/HEAD", encoding: .utf8).trimmingCharacters(in: .newlines)
        let prefix = "ref: refs/heads/"
        guard head.hasPrefix(prefix), head.count > prefix.count else { throw refused }
        return CloneSource(path: path, identity: identity, branch: String(head.dropFirst(prefix.count)))
    }

    func export(_ source: CloneSource) throws -> FileHandle {
        guard try preview(source.path) == source else { throw refused }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("clone.bundle")
        // Never use --all or copy a local object database. Only HEAD's reachable objects.
        let args = ["git", "--no-replace-objects", "--git-dir=" + source.path + "/.git",
                    "-c", "core.hooksPath=/dev/null", "bundle", "create", "--version=2", file.path, "refs/heads/" + source.branch]
        try runGit(["git", "check-ref-format", "refs/heads/" + source.branch])
        try runGit(args)
        guard try preview(source.path) == source else { throw refused }
        return try FileHandle(forReadingFrom: file)
    }

    private func runGit(_ args: [String]) throws {
        let argv: [UnsafeMutablePointer<CChar>?] = args.map { strdup($0) } + [nil]
        let env: [UnsafeMutablePointer<CChar>?] = ["PATH=/usr/bin:/bin", "GIT_TERMINAL_PROMPT=0",
            "GIT_CONFIG_NOSYSTEM=1", "GIT_CONFIG_GLOBAL=/dev/null", "GIT_ALLOW_PROTOCOL="].map { (value: String) in strdup(value) } + [nil]
        defer { (argv + env).forEach { free($0) } }
        var pid = pid_t()
        guard posix_spawn(&pid, "/usr/bin/git", nil, nil, argv, env) == 0 else { throw refused }
        var status: Int32 = 0
        while waitpid(pid, &status, 0) < 0 { if errno != EINTR { throw refused } }
        guard status == 0 else { throw refused }
    }
}
