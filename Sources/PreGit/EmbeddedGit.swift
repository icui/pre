import Clibgit2
import EditorCore
import Foundation
import PreGitShim

/// Embedded Git through libgit2, for local iPad repositories where no `git` executable exists.
/// Plan step 11 evaluates it; only what that evaluation needs is wrapped so far.
public enum EmbeddedGit {
    private static let initialized: Void = {
        git_libgit2_init()
        // Flush objects, the index and refs before renaming them into place, so an app that is
        // suspended or killed mid-write leaves either the old or the new state.
        _ = pre_git_set_fsync_gitdir(1)
        // Fail rather than hang when the network goes away: 15 s to connect, 60 s per read or write.
        _ = pre_git_set_server_timeouts(15_000, 60_000)
        GitSSHTransport.register()
    }()

    static func start() { _ = initialized }

    public static var version: String {
        var major: Int32 = 0, minor: Int32 = 0, patch: Int32 = 0
        git_libgit2_version(&major, &minor, &patch)
        return "\(major).\(minor).\(patch)"
    }

    /// Compiled-in features and the backend providing each, such as `https: SecureTransport`.
    public static var features: [String: String] {
        start()
        let all: [(String, git_feature_t)] = [
            ("threads", GIT_FEATURE_THREADS), ("https", GIT_FEATURE_HTTPS), ("ssh", GIT_FEATURE_SSH),
            ("nsec", GIT_FEATURE_NSEC), ("httpParser", GIT_FEATURE_HTTP_PARSER), ("regex", GIT_FEATURE_REGEX),
            ("i18n", GIT_FEATURE_I18N), ("ntlm", GIT_FEATURE_AUTH_NTLM), ("negotiate", GIT_FEATURE_AUTH_NEGOTIATE),
            ("compression", GIT_FEATURE_COMPRESSION), ("sha1", GIT_FEATURE_SHA1), ("sha256", GIT_FEATURE_SHA256)
        ]
        let enabled = UInt32(bitPattern: git_libgit2_features())
        var result: [String: String] = [:]
        for (name, feature) in all where enabled & feature.rawValue != 0 {
            result[name] = git_libgit2_feature_backend(feature).map { String(cString: $0) } ?? "on"
        }
        return result
    }
}

public struct GitError: Error, CustomStringConvertible {
    public let code: Int32
    public let message: String

    public var isLocked: Bool { code == GIT_ELOCKED.rawValue }
    public var isCertificate: Bool { code == GIT_ECERTIFICATE.rawValue }
    public var isAuthentication: Bool { code == GIT_EAUTH.rawValue }
    public var description: String { "\(message) (\(code))" }

    static func check(_ code: Int32) throws {
        guard code < 0 else { return }
        // A callback that declines (credentials) leaves libgit2's "no error" placeholder behind.
        let last = git_error_last().flatMap { error in
            error.pointee.klass == GIT_ERROR_NONE.rawValue ? nil : error.pointee.message.map { String(cString: $0) }
        }
        let fallback = code == GIT_EAUTH.rawValue ? "Authentication failed" : "libgit2 error"
        throw GitError(code: code, message: last ?? fallback)
    }
}

public struct GitSignature: Sendable {
    public var name: String
    public var email: String
    public var date: Date
    /// The offset recorded with the date; nil uses the device's time zone.
    public var timeZone: TimeZone?

    public init(name: String, email: String, date: Date = Date(), timeZone: TimeZone? = nil) {
        self.name = name
        self.email = email
        self.date = date
        self.timeZone = timeZone
    }
}

public struct GitCommitInfo: Sendable {
    public var id: String
    public var message: String
    public var author: GitSignature
    public var parents: [String]
    /// Every file path in the commit's tree.
    public var files: [String]
}

public final class GitRepository {
    let pointer: OpaquePointer

    private init(_ pointer: OpaquePointer) { self.pointer = pointer }
    deinit { git_repository_free(pointer) }

    /// Creates a repository with a working directory at `url`, its first branch named `initialBranch`.
    public static func create(at url: URL, initialBranch: String = "main") throws -> GitRepository {
        EmbeddedGit.start()
        var options = git_repository_init_options()
        try GitError.check(git_repository_init_options_init(&options, UInt32(GIT_REPOSITORY_INIT_OPTIONS_VERSION)))
        options.flags = GIT_REPOSITORY_INIT_MKPATH.rawValue | GIT_REPOSITORY_INIT_NO_REINIT.rawValue
        var repository: OpaquePointer?
        try initialBranch.withCString { branch in
            options.initial_head = branch
            try GitError.check(git_repository_init_ext(&repository, url.path, &options))
        }
        return GitRepository(repository!)
    }

    /// Opens the repository whose working directory is exactly `url`.
    public static func open(at url: URL) throws -> GitRepository {
        EmbeddedGit.start()
        var repository: OpaquePointer?
        try GitError.check(git_repository_open_ext(&repository, url.path, GIT_REPOSITORY_OPEN_NO_SEARCH.rawValue, nil))
        return GitRepository(repository!)
    }

    /// Clones `remote` into `url` and checks out its default branch.
    public static func clone(_ remote: String, to url: URL, transport: GitTransportCallbacks = GitTransportCallbacks()) throws -> GitRepository {
        EmbeddedGit.start()
        var options = git_clone_options()
        try GitError.check(git_clone_options_init(&options, UInt32(GIT_CLONE_OPTIONS_VERSION)))
        var repository: OpaquePointer?
        try transport.withCallbacks { callbacks in
            options.fetch_opts.callbacks = callbacks
            try GitError.check(git_clone(&repository, remote, url.path, &options))
        }
        return GitRepository(repository!)
    }

    /// The Git directory, such as `<root>/.git`. A linked worktree has its own, without objects or branches.
    public var gitDirectory: URL {
        URL(fileURLWithPath: String(cString: git_repository_path(pointer)), isDirectory: true)
    }

    /// The Git directory all worktrees share, with the objects and branches.
    public var commonDirectory: URL {
        URL(fileURLWithPath: String(cString: git_repository_commondir(pointer)), isDirectory: true)
    }

    public var workingDirectory: URL? {
        git_repository_workdir(pointer).map { URL(fileURLWithPath: String(cString: $0), isDirectory: true) }
    }

    /// The commit HEAD points to, or nil on an unborn branch.
    public func headCommit() throws -> GitCommitInfo? {
        var oid = git_oid()
        let code = git_reference_name_to_id(&oid, pointer, "HEAD")
        if code == GIT_ENOTFOUND.rawValue || code == GIT_EUNBORNBRANCH.rawValue { return nil }
        try GitError.check(code)
        return try commit(oid)
    }

    public func commit(_ id: String) throws -> GitCommitInfo {
        var oid = git_oid()
        try GitError.check(git_oid_fromstr(&oid, id))
        return try commit(oid)
    }

    /// The bytes of `path` in commit `id`.
    public func file(_ path: String, in id: String) throws -> Data {
        var oid = git_oid()
        try GitError.check(git_oid_fromstr(&oid, id))
        var commit: OpaquePointer?
        try GitError.check(git_commit_lookup(&commit, pointer, &oid))
        defer { git_commit_free(commit) }
        var tree: OpaquePointer?
        try GitError.check(git_commit_tree(&tree, commit))
        defer { git_tree_free(tree) }
        var entry: OpaquePointer?
        try GitError.check(git_tree_entry_bypath(&entry, tree, path))
        defer { git_tree_entry_free(entry) }
        var blob: OpaquePointer?
        try GitError.check(git_blob_lookup(&blob, pointer, git_tree_entry_id(entry)))
        defer { git_blob_free(blob) }
        return Data(bytes: git_blob_rawcontent(blob), count: Int(git_blob_rawsize(blob)))
    }

    /// Stages whole paths as they are on disk, deletions included, like `git add --all -- <paths>`.
    /// Staging a conflicted path marks it resolved.
    public func stage(_ paths: [String]) throws {
        let index = try self.index()
        defer { git_index_free(index) }
        for path in paths {
            // A path gone from disk (a deletion, or the removed side of a conflict) leaves the index.
            var info = stat()
            let exists = workingDirectory.map { lstat($0.appending(path: path).path, &info) == 0 } ?? false
            try GitError.check(exists ? git_index_add_bypath(index, path) : git_index_remove_bypath(index, path))
        }
        try GitError.check(git_index_write(index))
    }

    /// Whether an ignore rule keeps the file at `path` untracked.
    func isIgnored(_ path: String) throws -> Bool {
        var info = stat()
        guard let workingDirectory, lstat(workingDirectory.appending(path: path).path, &info) == 0 else { return false }
        let index = try self.index()
        defer { git_index_free(index) }
        if git_index_get_bypath(index, path, 0) != nil { return false }
        var ignored: Int32 = 0
        try GitError.check(git_ignore_path_is_ignored(&ignored, pointer, path))
        return ignored != 0
    }

    /// Commits the index on HEAD's branch and returns the new commit ID. The message gets Git's
    /// `--cleanup=whitespace`. During a merge the merged commits become further parents and the
    /// merge state is cleared, as `git commit` concludes a merge.
    @discardableResult
    public func commit(message: String, author: GitSignature, committer: GitSignature? = nil, signOff: Bool = false) throws -> String {
        let index = try self.index()
        defer { git_index_free(index) }
        guard git_index_has_conflicts(index) == 0 else {
            throw GitError(code: GIT_EUNMERGED.rawValue, message: "Resolve conflicts before committing.")
        }
        var treeID = git_oid()
        try GitError.check(git_index_write_tree(&treeID, index))
        var tree: OpaquePointer?
        try GitError.check(git_tree_lookup(&tree, pointer, &treeID))
        defer { git_tree_free(tree) }

        var parents: [OpaquePointer?] = []
        defer { parents.forEach { git_commit_free($0) } }
        if let head = try headCommitObject() { parents.append(head) }
        let merging = UInt32(git_repository_state(pointer)) == GIT_REPOSITORY_STATE_MERGE.rawValue
        if merging {
            let box = Unmanaged.passRetained(OIDCollector())
            defer { box.release() }
            try GitError.check(git_repository_mergehead_foreach(pointer, { oid, payload in
                Unmanaged<OIDCollector>.fromOpaque(payload!).takeUnretainedValue().ids.append(oid!.pointee)
                return 0
            }, box.toOpaque()))
            for var oid in box.takeUnretainedValue().ids {
                var commit: OpaquePointer?
                try GitError.check(git_commit_lookup(&commit, pointer, &oid))
                parents.append(commit)
            }
        }

        let text = try Self.cleaned(message, signOff: signOff ? committer ?? author : nil)
        let commitID = try createCommit(updating: "HEAD", author: author, committer: committer ?? author,
                                        message: text, tree: tree, parents: parents)
        if merging { try GitError.check(git_repository_state_cleanup(pointer)) }
        return Self.hex(commitID)
    }

    /// Paths whose index or working-directory state differs from HEAD, untracked files included.
    public func changedPaths() throws -> [String] {
        var options = git_status_options()
        try GitError.check(git_status_options_init(&options, UInt32(GIT_STATUS_OPTIONS_VERSION)))
        options.flags = GIT_STATUS_OPT_INCLUDE_UNTRACKED.rawValue | GIT_STATUS_OPT_RECURSE_UNTRACKED_DIRS.rawValue
        var list: OpaquePointer?
        try GitError.check(git_status_list_new(&list, pointer, &options))
        defer { git_status_list_free(list) }
        return (0..<git_status_list_entrycount(list)).compactMap { i in
            guard let entry = git_status_byindex(list, i)?.pointee else { return nil }
            let delta = entry.index_to_workdir ?? entry.head_to_index
            return delta?.pointee.new_file.path.map { String(cString: $0) }
        }
    }

    static func defaultBranch(_ remote: String, transport: GitTransportCallbacks) throws -> String {
        EmbeddedGit.start()
        var handle: OpaquePointer?
        try GitError.check(git_remote_create_detached(&handle, remote))
        defer { git_remote_free(handle) }
        return try transport.withCallbacks { callbacks in
            try GitError.check(git_remote_connect(handle, GIT_DIRECTION_FETCH, &callbacks, nil, nil))
            defer { git_remote_disconnect(handle) }
            var buffer = git_buf()
            defer { git_buf_dispose(&buffer) }
            let result = git_remote_default_branch(&buffer, handle)
            if result == GIT_ENOTFOUND.rawValue { return "No default branch advertised" }
            try GitError.check(result)
            return String(String(cString: buffer.ptr).dropFirst("refs/heads/".count))
        }
    }

    /// References and their target IDs on `remote` without fetching (`git ls-remote`).
    public static func listRemote(_ remote: String, transport: GitTransportCallbacks = GitTransportCallbacks()) throws -> [String: String] {
        EmbeddedGit.start()
        var handle: OpaquePointer?
        try GitError.check(git_remote_create_detached(&handle, remote))
        defer { git_remote_free(handle) }
        return try transport.withCallbacks { callbacks in
            try GitError.check(git_remote_connect(handle, GIT_DIRECTION_FETCH, &callbacks, nil, nil))
            defer { git_remote_disconnect(handle) }
            var heads: UnsafeMutablePointer<UnsafePointer<git_remote_head>?>?
            var count = 0
            try GitError.check(git_remote_ls(&heads, &count, handle))
            var refs: [String: String] = [:]
            for i in 0..<count {
                guard let head = heads?[i]?.pointee, let name = head.name else { continue }
                refs[String(cString: name)] = hex(head.oid)
            }
            return refs
        }
    }

    // MARK: Internals

    /// The repository's index; free it with `git_index_free` when done.
    func index() throws -> OpaquePointer {
        var index: OpaquePointer?
        try GitError.check(git_repository_index(&index, pointer))
        return index!
    }

    private func commit(_ oid: git_oid) throws -> GitCommitInfo {
        var oid = oid
        var commit: OpaquePointer?
        try GitError.check(git_commit_lookup(&commit, pointer, &oid))
        defer { git_commit_free(commit) }
        let author = git_commit_author(commit)!.pointee
        let parents = (0..<git_commit_parentcount(commit)).map { Self.hex(git_commit_parent_id(commit, $0).pointee) }
        var tree: OpaquePointer?
        try GitError.check(git_commit_tree(&tree, commit))
        defer { git_tree_free(tree) }
        let box = Unmanaged.passRetained(PathCollector())
        defer { box.release() }
        try GitError.check(git_tree_walk(tree, GIT_TREEWALK_PRE, { root, entry, payload in
            guard let entry, git_tree_entry_type(entry) == GIT_OBJECT_BLOB, let payload else { return 0 }
            let prefix = root.map { String(cString: $0) } ?? ""
            Unmanaged<PathCollector>.fromOpaque(payload).takeUnretainedValue().paths
                .append(prefix + String(cString: git_tree_entry_name(entry)))
            return 0
        }, box.toOpaque()))
        return GitCommitInfo(
            id: Self.hex(oid),
            message: String(cString: git_commit_message(commit)),
            author: GitSignature(name: String(cString: author.name), email: String(cString: author.email),
                                 date: Date(timeIntervalSince1970: TimeInterval(author.when.time)),
                                 timeZone: TimeZone(secondsFromGMT: Int(author.when.offset) * 60)),
            parents: parents,
            files: box.takeUnretainedValue().paths
        )
    }

    static func hex(_ oid: git_oid) -> String {
        var oid = oid
        return String(cString: git_oid_tostr_s(&oid))
    }
}

private final class PathCollector { var paths: [String] = [] }
private final class OIDCollector { var ids: [git_oid] = [] }

/// What a network operation reports and answers: the server certificate check, credentials,
/// and for pushes the remote's answer per ref and an optional lease.
public final class GitTransportCallbacks {
    /// How to reach `ssh://` and `git@host:path` remotes; without it they fail before connecting.
    public var ssh: GitSSHAccess?
    /// Called once per authentication request with the URL and the number of requests so far
    /// for that URL; return a user and secret, or nil to stop.
    public var credentials: ((_ url: String, _ attempt: Int) -> (user: String, secret: String)?)?
    public private(set) var credentialRequests = 0
    /// The URL of the latest credential request, to name the server when authentication fails.
    public private(set) var lastCredentialURL: String?
    private var attemptsByURL: [String: Int] = [:]
    /// The host and whether the system trust evaluation accepted its certificate, per connection.
    public private(set) var certificateChecks: [(host: String, valid: Bool)] = []
    /// Refs the remote refused during a push, with its reason (`non-fast-forward`, a hook's message).
    public internal(set) var rejectedRefs: [(ref: String, status: String)] = []
    /// For a force push with lease: the object each remote ref must still have (nil: must not
    /// exist). A mismatch stops the push before anything is sent.
    var lease: [String: String?] = [:]
    public internal(set) var staleRefs: [String] = []

    public init() {}

    /// Starts counting credential requests afresh, for a new connection in the same operation.
    func resetAttempts() { attemptsByURL = [:] }

    /// The URL's host when a connection's certificate was rejected, so the caller can say so.
    public var untrustedHost: String? { certificateChecks.first { !$0.valid }?.host }

    func withCallbacks<T>(_ body: (inout git_remote_callbacks) throws -> T) throws -> T {
        var callbacks = git_remote_callbacks()
        try GitError.check(git_remote_init_callbacks(&callbacks, UInt32(GIT_REMOTE_CALLBACKS_VERSION)))
        let box = Unmanaged.passRetained(self)
        defer { box.release() }
        callbacks.payload = box.toOpaque()
        callbacks.certificate_check = { _, valid, host, payload in
            let this = Unmanaged<GitTransportCallbacks>.fromOpaque(payload!).takeUnretainedValue()
            this.certificateChecks.append((host.map { String(cString: $0) } ?? "", valid != 0))
            // Keep libgit2's decision: an invalid certificate fails the connection.
            return GIT_PASSTHROUGH.rawValue
        }
        callbacks.credentials = { out, url, _, allowed, payload in
            let this = Unmanaged<GitTransportCallbacks>.fromOpaque(payload!).takeUnretainedValue()
            let url = url.map { String(cString: $0) } ?? ""
            this.credentialRequests += 1
            this.lastCredentialURL = url
            this.attemptsByURL[url, default: 0] += 1
            guard allowed & GIT_CREDENTIAL_USERPASS_PLAINTEXT.rawValue != 0,
                  let answer = this.credentials?(url, this.attemptsByURL[url]!)
            else { return GIT_EAUTH.rawValue }
            return git_credential_userpass_plaintext_new(out, answer.user, answer.secret)
        }
        callbacks.transfer_progress = { _, payload in
            let this = Unmanaged<GitTransportCallbacks>.fromOpaque(payload!).takeUnretainedValue()
            return this.ssh?.isCancelled == true ? GIT_EUSER.rawValue : 0
        }
        callbacks.push_update_reference = { refname, status, payload in
            guard let status else { return 0 }
            let this = Unmanaged<GitTransportCallbacks>.fromOpaque(payload!).takeUnretainedValue()
            this.rejectedRefs.append((refname.map { String(cString: $0) } ?? "", String(cString: status)))
            return 0
        }
        callbacks.push_negotiation = { updates, count, payload in
            let this = Unmanaged<GitTransportCallbacks>.fromOpaque(payload!).takeUnretainedValue()
            guard !this.lease.isEmpty, let updates else { return 0 }
            for i in 0..<count {
                guard let update = updates[i]?.pointee, let name = update.dst_refname.map({ String(cString: $0) }),
                      let expected = this.lease[name] else { continue }
                var current = update.src
                let actual = git_oid_is_zero(&current) != 0 ? nil : GitRepository.hex(current)
                if actual != expected { this.staleRefs.append(name) }
            }
            return this.staleRefs.isEmpty ? 0 : GIT_ENONFASTFORWARD.rawValue
        }
        return try body(&callbacks)
    }
}

extension GitRepository {
    /// With `start`, a local branch or a commit, makes `branch` there. A branch is recorded as its base.
    public func addWorkspace(at url: URL, branch: String, start: String?) throws {
        guard !branch.hasPrefix("-") else { throw GitError(code: -1, message: "Invalid branch name.") }
        var ref: OpaquePointer?
        if let start {
            var oid = git_oid(), commit: OpaquePointer?
            let tip = try refTarget("refs/heads/" + start)
            try GitError.check(git_oid_fromstr(&oid, tip ?? start))
            try GitError.check(git_commit_lookup(&commit, pointer, &oid))
            defer { git_commit_free(commit) }
            try GitError.check(git_branch_create(&ref, pointer, branch, commit, 0))
            // Only a default for the branch menu, so a failure doesn't fail the workspace.
            if tip != nil { try? setConfigString(GitBranch.baseKey(branch), value: start) }
        } else {
            try GitError.check(git_branch_lookup(&ref, pointer, branch, GIT_BRANCH_LOCAL))
        }
        defer { git_reference_free(ref) }
        try Self.requireAvailable(ref)
        var options = git_worktree_add_options(), tree: OpaquePointer?
        try GitError.check(git_worktree_add_options_init(&options, UInt32(GIT_WORKTREE_ADD_OPTIONS_VERSION)))
        options.ref = ref
        try GitError.check(git_worktree_add(&tree, pointer, url.lastPathComponent, url.path, &options))
        git_worktree_free(tree)
    }

    static func requireAvailable(_ ref: OpaquePointer?) throws {
        guard git_branch_is_checked_out(ref) == 0 else {
            throw GitError(code: -1, message: "That branch is already open in another checkout.")
        }
    }

    public func removeWorkspace(at url: URL) throws {
        var tree: OpaquePointer?
        try GitError.check(git_worktree_lookup(&tree, pointer, url.lastPathComponent))
        defer { git_worktree_free(tree) }
        guard let path = git_worktree_path(tree),
              URL(filePath: String(cString: path)).resolvingSymlinksInPath().path == url.resolvingSymlinksInPath().path,
              try Self.open(at: url).status().entries.isEmpty else {
            throw GitError(code: -1, message: "Check the workspace path and commit or discard changes first.")
        }
        var options = git_worktree_prune_options()
        try GitError.check(git_worktree_prune_options_init(&options, UInt32(GIT_WORKTREE_PRUNE_OPTIONS_VERSION)))
        options.flags = GIT_WORKTREE_PRUNE_VALID.rawValue | GIT_WORKTREE_PRUNE_WORKING_TREE.rawValue
        try GitError.check(git_worktree_prune(tree, &options))
    }
}

#if os(iOS)
extension GitRepository {
    /// Deletes a workspace Git can’t open: its folder, then the project’s record of it.
    public static func discardWorkspace(at url: URL, project: URL) throws {
        let admin = project.appending(path: ".git/worktrees").appending(path: url.lastPathComponent)
        for folder in [url, admin] where FileManager.default.fileExists(atPath: folder.path) {
            try FileManager.default.removeItem(at: folder)
        }
    }

    /// iPadOS moves the app container on update. libgit2 writes three absolute links.
    /// Repair only those belonging to this app-managed workspace.
    public static func reconnectWorkspace(at url: URL, project: URL) throws {
        let admin = project.appending(path: ".git/worktrees").appending(path: url.lastPathComponent)
        let forward = url.appending(path: ".git")
        let reverse = admin.appending(path: "gitdir")
        // libgit2 includes a trailing slash on the worktree administration directory.
        var target = try String(contentsOf: forward, encoding: .utf8).trimmingCharacters(in: .newlines)
        if target.hasSuffix("/") { target.removeLast() }
        let source = try String(contentsOf: reverse, encoding: .utf8).trimmingCharacters(in: .newlines)
        // libgit2 resolves symlinks, so on a device it writes /private/var where the app has /var.
        func same(_ path: String, _ url: URL) -> Bool {
            URL(filePath: path).resolvingSymlinksInPath().path == url.resolvingSymlinksInPath().path
        }
        // Relative, as Git itself writes it, so it survives a move. Any other value leaves the
        // checkout unreadable once the container it names is gone.
        func repairCommonDirectory() throws {
            let common = admin.appending(path: "commondir")
            guard (try? String(contentsOf: common, encoding: .utf8)) != "../..\n" else { return }
            try "../..\n".write(to: common, atomically: true, encoding: .utf8)
        }
        let reversed = same(source, forward)
        if reversed, target.hasPrefix("gitdir: "), same(String(target.dropFirst("gitdir: ".count)), admin) {
            return try repairCommonDirectory()
        }
        guard target.hasPrefix("gitdir: "), target.hasSuffix("/.git/worktrees/" + url.lastPathComponent),
              source.hasSuffix("/Library/Application Support/Worktrees/" + url.lastPathComponent + "/.git"),
              !FileManager.default.fileExists(atPath: source) || reversed else {
            throw GitError(code: -1, message: "The checkout no longer belongs to this project.")
        }
        try ("gitdir: " + admin.path + "\n").write(to: forward, atomically: true, encoding: .utf8)
        try (forward.path + "\n").write(to: reverse, atomically: true, encoding: .utf8)
        try repairCommonDirectory()
    }
}
#endif
