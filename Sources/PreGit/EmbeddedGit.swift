import Clibgit2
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

    public init(name: String, email: String, date: Date = Date()) {
        self.name = name
        self.email = email
        self.date = date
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

    /// Adds the working-directory contents of `paths` to the index and writes the index.
    public func stage(_ paths: [String]) throws {
        let index = try self.index()
        defer { git_index_free(index) }
        for path in paths { try GitError.check(git_index_add_bypath(index, path)) }
        try GitError.check(git_index_write(index))
    }

    /// Commits the index on HEAD's branch and returns the new commit ID.
    @discardableResult
    public func commit(message: String, author: GitSignature) throws -> String {
        let index = try self.index()
        defer { git_index_free(index) }
        var treeID = git_oid()
        try GitError.check(git_index_write_tree(&treeID, index))
        var tree: OpaquePointer?
        try GitError.check(git_tree_lookup(&tree, pointer, &treeID))
        defer { git_tree_free(tree) }

        var parent: OpaquePointer?
        defer { if parent != nil { git_commit_free(parent) } }
        var headID = git_oid()
        let head = git_reference_name_to_id(&headID, pointer, "HEAD")
        if head == 0 {
            try GitError.check(git_commit_lookup(&parent, pointer, &headID))
        } else if head != GIT_ENOTFOUND.rawValue && head != GIT_EUNBORNBRANCH.rawValue {
            try GitError.check(head)
        }

        var signature: UnsafeMutablePointer<git_signature>?
        let seconds = git_time_t(author.date.timeIntervalSince1970)
        let offset = Int32(TimeZone.current.secondsFromGMT(for: author.date) / 60)
        try GitError.check(git_signature_new(&signature, author.name, author.email, seconds, offset))
        defer { git_signature_free(signature) }

        var commitID = git_oid()
        var parents: [OpaquePointer?] = parent.map { [$0] } ?? []
        try parents.withUnsafeMutableBufferPointer { buffer in
            try GitError.check(git_commit_create(&commitID, pointer, "HEAD", signature, signature, nil,
                                                 message, tree, buffer.count, buffer.baseAddress))
        }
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

    private func index() throws -> OpaquePointer {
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
                                 date: Date(timeIntervalSince1970: TimeInterval(author.when.time))),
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

/// What a network operation reports and answers: the server certificate check and credentials.
public final class GitTransportCallbacks {
    /// Called once per authentication request with the URL and allowed types; return a user and
    /// secret, or nil to stop. Requests are counted in `credentialRequests`.
    public var credentials: ((_ url: String, _ attempt: Int) -> (user: String, secret: String)?)?
    public private(set) var credentialRequests = 0
    /// The host and whether the system trust evaluation accepted its certificate, per connection.
    public private(set) var certificateChecks: [(host: String, valid: Bool)] = []

    public init() {}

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
            this.credentialRequests += 1
            guard allowed & GIT_CREDENTIAL_USERPASS_PLAINTEXT.rawValue != 0,
                  let answer = this.credentials?(url.map { String(cString: $0) } ?? "", this.credentialRequests)
            else { return GIT_EAUTH.rawValue }
            return git_credential_userpass_plaintext_new(out, answer.user, answer.secret)
        }
        return try body(&callbacks)
    }
}
