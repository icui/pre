import Clibgit2
import EditorCore
import Foundation

// Fetch, pull and push on libgit2 (plan step 13), with the same results host Git gives:
// `fetch --all --prune`, `pull --no-rebase` (fast-forward or merge, conflicts left for
// Changes), and `push` / `push --set-upstream <remote> HEAD` / `push --force-with-lease`.

/// Which remote URLs embedded Git connects to. HTTPS verifies the server with the system
/// trust store, SSH with the keys trusted in Pre (EmbeddedGitSSH.swift); plain HTTP is allowed only to this device (test servers); local paths need no network.
public enum GitRemoteURL {
    /// Why Pre won't connect to `url`, or nil when it will.
    public static func problem(_ url: String) -> String? {
        let lower = url.lowercased()
        if lower.hasPrefix("https://") || lower.hasPrefix("file://") || url.hasPrefix("/") { return nil }
        if lower.hasPrefix("http://") {
            return isLoopback(url) ? nil
                : "Pre doesn’t send credentials or code over unencrypted HTTP. Use the repository’s https:// URL."
        }
        if isSSH(url) {
            return GitSSHAddress(url) == nil
                ? "Pre can’t use this SSH address. Write it as git@host:owner/repository.git or ssh://user@host/path." : nil
        }
        if lower.hasPrefix("git://") {
            return "The git:// protocol can’t verify the server. Use the repository’s https:// URL."
        }
        return "Pre can’t connect to “\(url)”. Use the repository’s https:// URL."
    }

    /// `scheme://host[:port]`, the key credentials are stored under; nil for local paths.
    public static func credentialKey(_ url: String) -> String? {
        guard let components = URLComponents(string: url), let scheme = components.scheme?.lowercased(),
              scheme == "https" || scheme == "http", let host = components.host?.lowercased(), !host.isEmpty else { return nil }
        return "\(scheme)://\(host)" + (components.port.map { ":\($0)" } ?? "")
    }

    /// The host shown in messages and prompts, such as `github.com`.
    public static func displayHost(_ url: String) -> String {
        GitSSHAddress(url)?.host ?? URLComponents(string: url)?.host ?? url
    }

    /// Whether `url` names an SSH server, in either form, even if Pre can't use it as written.
    public static func isSSH(_ url: String) -> Bool {
        let lower = url.lowercased()
        return lower.hasPrefix("ssh://") || lower.hasPrefix("git+ssh://") || isSCPLike(url)
    }

    private static func isLoopback(_ url: String) -> Bool {
        guard let host = URLComponents(string: url)?.host?.lowercased() else { return false }
        return host == "localhost" || host == "127.0.0.1" || host == "::1" || host == "[::1]"
    }

    /// `git@github.com:owner/repo.git`: a colon before any slash, without a scheme.
    private static func isSCPLike(_ url: String) -> Bool {
        guard !url.contains("://"), let colon = url.firstIndex(of: ":") else { return false }
        return !url[..<colon].contains("/")
    }
}

/// A user name and secret (password or token) for one HTTPS server.
public struct GitCredential: Codable, Equatable, Sendable {
    public var user: String
    public var secret: String

    public init(user: String, secret: String) {
        self.user = user
        self.secret = secret
    }
}

/// Failures of a network operation the UI handles specially.
public enum GitRemoteError: LocalizedError, Equatable {
    /// The server asked for credentials and those Pre had (if any) were refused. `key` is the
    /// credential key, `url` the remote URL.
    case authentication(key: String, url: String)
    /// The server's certificate failed the system trust evaluation; nothing was sent.
    case untrustedServer(host: String)
    /// The SSH server's key isn't trusted in Pre yet; nothing was sent.
    case unknownServerKey(GitSSHAddress)
    /// The SSH server offered another key than the one trusted for it; nothing was sent.
    case changedServerKey(GitSSHAddress)
    /// The SSH server doesn't accept this device's key for the user in the URL.
    case keyRefused(GitSSHAddress)
    /// A URL Pre won't connect to (git://, plain HTTP to another machine).
    case unsupportedURL(String)

    public var errorDescription: String? {
        switch self {
        case .authentication(_, let url):
            "Authentication failed for \(GitRemoteURL.displayHost(url)). Enter a user name and access token."
        case .untrustedServer(let host):
            "Pre couldn’t verify the identity of \(host): its certificate isn’t trusted. Nothing was sent."
        case .unknownServerKey(let address):
            "Pre hasn’t connected to \(address.host) before, so its identity can’t be verified yet. Nothing was sent."
        case .changedServerKey(let address):
            "\(address.host) offered another key than the one you trusted. Nothing was sent."
        case .keyRefused(let address):
            "\(address.host) doesn’t accept this device’s SSH key."
        case .unsupportedURL(let message):
            message
        }
    }
}

/// What a push did, for the caller to report.
public enum GitPushOutcome: Equatable, Sendable {
    case pushed
    /// The transport failed, but the remote already had HEAD (the reply was lost), so the
    /// tracking ref and upstream were recorded as a push would have.
    case reconciled
}

/// A push the remote (or the lease) refused; nothing changed on either side.
public struct GitPushRejection: Error, Sendable {
    public var message: String
    /// The remote has commits this branch lacks: Pull or Force Push gets it through.
    public var behind: Bool
}

extension GitRepository {
    // MARK: Remote configuration

    /// The URL fetch uses for `remote`, or for pushing its push URL when set.
    public func remoteURL(_ remote: String, push: Bool = false) throws -> String {
        var handle: OpaquePointer?
        try GitError.check(git_remote_lookup(&handle, pointer, remote))
        defer { git_remote_free(handle) }
        if push, let url = git_remote_pushurl(handle) { return String(cString: url) }
        return git_remote_url(handle).map { String(cString: $0) } ?? ""
    }

    /// The current branch's name, or nil when HEAD is detached.
    func currentBranch() throws -> String? {
        var head: OpaquePointer?
        let code = git_reference_lookup(&head, pointer, "HEAD")
        try GitError.check(code)
        defer { git_reference_free(head) }
        guard git_reference_type(head) == GIT_REFERENCE_SYMBOLIC, let target = git_reference_symbolic_target(head) else { return nil }
        let name = String(cString: target)
        return name.hasPrefix("refs/heads/") ? Self.branchName(name) : nil
    }

    /// `branch.<name>.remote` and `branch.<name>.merge`, when both are set.
    func upstreamConfig(_ branch: String) throws -> (remote: String, merge: String)? {
        guard let remote = try configString("branch.\(branch).remote"),
              let merge = try configString("branch.\(branch).merge") else { return nil }
        return (remote, merge)
    }

    func refTarget(_ name: String) throws -> String? {
        var oid = git_oid()
        let code = git_reference_name_to_id(&oid, pointer, name)
        if code == GIT_ENOTFOUND.rawValue { return nil }
        try GitError.check(code)
        return Self.hex(oid)
    }

    private func checkURL(_ url: String) throws {
        if let problem = GitRemoteURL.problem(url) { throw GitRemoteError.unsupportedURL(problem) }
    }

    // MARK: Fetch

    /// `git fetch --all --prune`: every remote, dropping tracking refs deleted there.
    public func fetchAll(transport: GitTransportCallbacks) throws {
        for remote in try remotes() { try fetch(remote, prune: true, transport: transport) }
    }

    func fetch(_ remote: String, prune: Bool, transport: GitTransportCallbacks) throws {
        try checkURL(try remoteURL(remote))
        var handle: OpaquePointer?
        try GitError.check(git_remote_lookup(&handle, pointer, remote))
        defer { git_remote_free(handle) }
        var options = git_fetch_options()
        try GitError.check(git_fetch_options_init(&options, UInt32(GIT_FETCH_OPTIONS_VERSION)))
        if prune { options.prune = GIT_FETCH_PRUNE }
        try transport.withCallbacks { callbacks in
            options.callbacks = callbacks
            try GitError.check(git_remote_fetch(handle, nil, &options, nil))
        }
    }

    // MARK: Pull

    /// `git pull --no-rebase`: fetches the upstream's remote, then fast-forwards, or merges and
    /// commits; `committer` is asked only when a merge commit is made. Conflicts leave a merge in progress and throw, as host Git does. Local changes
    /// a fast-forward or merge would overwrite make it refuse before changing anything.
    public func pull(transport: GitTransportCallbacks, committer: () throws -> GitSignature) throws {
        guard let branch = try currentBranch() else { throw GitError(code: -1, message: "Switch to a branch to pull.") }
        guard let upstream = try upstreamConfig(branch) else {
            throw GitError(code: -1, message: "There is no tracking information for the current branch.")
        }
        if let rebase = try configString("pull.rebase"), !["false", "no", "off", "0"].contains(rebase.lowercased()) {
            throw GitError(code: -1, message: "Pull with rebase (pull.rebase) isn’t available in embedded Git yet.")
        }
        guard operation() == "none" else {
            throw GitError(code: -1, message: "Finish or abort the \(operation()) in progress before pulling.")
        }
        let ffOnly = try configString("pull.ff")?.lowercased() == "only"
        try fetch(upstream.remote, prune: false, transport: transport)

        // Merge what this fetch got for the upstream (FETCH_HEAD), as `git pull` does, not the
        // tracking ref: when the branch was deleted on the server, the stale ref stays behind.
        guard let theirs = try fetchedHead(upstream.merge) else {
            throw GitError(code: -1, message: "Your configuration specifies to merge with the ref '\(upstream.merge)' from the remote, but no such ref was fetched.")
        }
        var theirOID = git_oid()
        try GitError.check(git_oid_fromstr(&theirOID, theirs))
        var annotated: OpaquePointer?
        try GitError.check(git_annotated_commit_from_fetchhead(&annotated, pointer, upstream.merge,
                                                               Self.mergeMessageURL(try remoteURL(upstream.remote)), &theirOID))
        defer { git_annotated_commit_free(annotated) }

        var analysis = git_merge_analysis_t(0)
        var preference = git_merge_preference_t(0)
        var heads: [OpaquePointer?] = [annotated]
        try heads.withUnsafeMutableBufferPointer { buffer in
            try GitError.check(git_merge_analysis(&analysis, &preference, pointer, buffer.baseAddress, 1))
        }
        if analysis.rawValue & GIT_MERGE_ANALYSIS_UP_TO_DATE.rawValue != 0 { return }
        if analysis.rawValue & (GIT_MERGE_ANALYSIS_FASTFORWARD.rawValue | GIT_MERGE_ANALYSIS_UNBORN.rawValue) != 0 {
            try fastForward("refs/heads/\(branch)", to: theirOID, message: "pull: Fast-forward")
            return
        }
        if ffOnly { throw GitError(code: -1, message: "Not possible to fast-forward, aborting.") }

        var mergeOptions = git_merge_options()
        try GitError.check(git_merge_options_init(&mergeOptions, UInt32(GIT_MERGE_OPTIONS_VERSION)))
        var checkout = git_checkout_options()
        try GitError.check(git_checkout_options_init(&checkout, UInt32(GIT_CHECKOUT_OPTIONS_VERSION)))
        checkout.checkout_strategy = GIT_CHECKOUT_SAFE.rawValue | GIT_CHECKOUT_ALLOW_CONFLICTS.rawValue
            | GIT_CHECKOUT_CONFLICT_STYLE_MERGE.rawValue
        // Git labels the incoming side of a pull's conflict markers with its commit ID.
        try theirs.withCString { label in
            checkout.their_label = label
            try heads.withUnsafeMutableBufferPointer { buffer in
                try GitError.check(git_merge(pointer, buffer.baseAddress, 1, &mergeOptions, &checkout))
            }
        }
        let index = try self.index()
        defer { git_index_free(index) }
        if git_index_has_conflicts(index) != 0 {
            throw GitError(code: GIT_EMERGECONFLICT.rawValue, message: "Automatic merge failed; fix conflicts and then commit the result.")
        }
        let messageFile = gitDirectory.appending(path: "MERGE_MSG")
        let message = (try? String(contentsOf: messageFile, encoding: .utf8))
            .map(GitOperation.mergeMessage) ?? "Merge branch '\(Self.branchName(upstream.merge))'"
        let signature = try committer()
        try commit(message: message + "\n", author: signature, committer: signature)
    }

    /// The object the last fetch recorded in FETCH_HEAD for the remote ref `refname`.
    private func fetchedHead(_ refname: String) throws -> String? {
        final class Match { let name: String; var id: String?; init(_ name: String) { self.name = name } }
        let match = Unmanaged.passRetained(Match(refname))
        defer { match.release() }
        let code = git_repository_fetchhead_foreach(pointer, { name, _, oid, _, payload in
            let match = Unmanaged<Match>.fromOpaque(payload!).takeUnretainedValue()
            if let name, let oid, String(cString: name) == match.name { match.id = GitRepository.hex(oid.pointee) }
            return 0
        }, match.toOpaque())
        if code == GIT_ENOTFOUND.rawValue { return nil }
        try GitError.check(code)
        return match.takeUnretainedValue().id
    }

    /// The remote URL as Git's merge message names it: without credentials (Git's
    /// `transport_anonymize_url`), a trailing slash or `.git`.
    static func mergeMessageURL(_ raw: String) -> String {
        var anonymized = raw
        if !raw.contains("://"), GitSSHAddress(raw) != nil, let at = raw.firstIndex(of: "@") {
            anonymized = String(raw[raw.index(after: at)...])
        } else if var components = URLComponents(string: raw), components.user != nil || components.password != nil {
            components.user = nil
            components.password = nil
            anonymized = components.string ?? raw
        }
        var url = Substring(anonymized)
        while url.hasSuffix("/") { url = url.dropLast() }
        if url.hasSuffix(".git") { url = url.dropLast(4) }
        while url.hasSuffix("/") { url = url.dropLast() }
        return String(url)
    }

    /// Checks out `target`'s tree (refusing over local changes it would overwrite), then moves `ref` there.
    private func fastForward(_ ref: String, to target: git_oid, message: String) throws {
        var target = target
        var commit: OpaquePointer?
        try GitError.check(git_object_lookup(&commit, pointer, &target, GIT_OBJECT_COMMIT))
        defer { git_object_free(commit) }
        var checkout = git_checkout_options()
        try GitError.check(git_checkout_options_init(&checkout, UInt32(GIT_CHECKOUT_OPTIONS_VERSION)))
        checkout.checkout_strategy = GIT_CHECKOUT_SAFE.rawValue
        try GitError.check(git_checkout_tree(pointer, commit, &checkout))
        var updated: OpaquePointer?
        try GitError.check(git_reference_create(&updated, pointer, ref, &target, 1, message))
        git_reference_free(updated)
    }

    // MARK: Push

    /// Where `push` sends the current branch: its upstream, or (publishing) `origin` or the
    /// only remote under the branch's own name.
    public func pushDestination() throws -> (branch: String, remote: String, ref: String, publish: Bool) {
        guard let branch = try currentBranch() else { throw GitError(code: -1, message: "Switch to a branch to push.") }
        if let upstream = try upstreamConfig(branch) { return (branch, upstream.remote, upstream.merge, false) }
        guard let remote = GitRemote.publishRemote(try remotes()) else {
            throw GitError(code: -1, message: "There’s no remote to push to: none is named origin.")
        }
        return (branch, remote, "refs/heads/\(branch)", true)
    }

    /// Pushes the current branch. Without `force`, a remote that has commits this branch lacks
    /// throws `GitPushRejection` (`behind`). `force` is `--force-with-lease`: it replaces the
    /// remote branch only while it is still where the remote-tracking ref says.
    /// When the transport fails for another reason, asks the remote whether it has HEAD anyway
    /// (a lost reply) and, if so, records the push instead of failing.
    @discardableResult
    public func push(force: Bool, transport: GitTransportCallbacks) throws -> GitPushOutcome {
        let destination = try pushDestination()
        let url = try remoteURL(destination.remote, push: true)
        try checkURL(url)
        let tracking = "refs/remotes/\(destination.remote)/\(Self.branchName(destination.ref))"
        if force { transport.lease = [destination.ref: try refTarget(tracking)] }

        var handle: OpaquePointer?
        try GitError.check(git_remote_lookup(&handle, pointer, destination.remote))
        defer { git_remote_free(handle) }
        var options = git_push_options()
        try GitError.check(git_push_options_init(&options, UInt32(GIT_PUSH_OPTIONS_VERSION)))
        let refspec = (force ? "+" : "") + "refs/heads/\(destination.branch):\(destination.ref)"
        let short = "\(destination.branch) -> \(Self.branchName(destination.ref))"
        do {
            try transport.withCallbacks { callbacks in
                options.callbacks = callbacks
                try Self.withStrarray([refspec]) { specs in
                    try GitError.check(git_remote_push(handle, specs, &options))
                }
            }
        } catch let error as GitError {
            if !transport.staleRefs.isEmpty {
                throw GitPushRejection(message: " ! [rejected]        \(short) (stale info)", behind: false)
            }
            if error.code == GIT_ENONFASTFORWARD.rawValue {
                throw GitPushRejection(message: " ! [rejected]        \(short) (non-fast-forward)\n\(error.message)", behind: true)
            }
            guard error.code != GIT_EAUTH.rawValue, transport.untrustedHost == nil,
                  try remoteHasHead(url: url, ref: destination.ref, transport: transport) else { throw error }
            try recordPush(destination, tracking: tracking)
            return .reconciled
        }
        if let rejected = transport.rejectedRefs.first {
            let behind = rejected.status.contains("non-fast-forward") || rejected.status.contains("fetch first")
            throw GitPushRejection(message: " ! [remote rejected] \(short) (\(rejected.status))", behind: behind)
        }
        if destination.publish { try setUpstream(destination) }
        return .pushed
    }

    /// Whether the remote's `ref` is HEAD, read without fetching so a later lease stays honest.
    private func remoteHasHead(url: String, ref: String, transport: GitTransportCallbacks) throws -> Bool {
        guard let head = try refTarget("HEAD") else { return false }
        transport.resetAttempts()
        let refs = (try? Self.listRemote(url, transport: transport)) ?? [:]
        return refs[ref] == head
    }

    /// What a successful push records: the tracking ref at HEAD, and a published branch's upstream.
    private func recordPush(_ destination: (branch: String, remote: String, ref: String, publish: Bool), tracking: String) throws {
        var head = git_oid()
        try GitError.check(git_reference_name_to_id(&head, pointer, "HEAD"))
        var updated: OpaquePointer?
        try GitError.check(git_reference_create(&updated, pointer, tracking, &head, 1, "update by push"))
        git_reference_free(updated)
        if destination.publish { try setUpstream(destination) }
    }

    private func setUpstream(_ destination: (branch: String, remote: String, ref: String, publish: Bool)) throws {
        var branch: OpaquePointer?
        try GitError.check(git_branch_lookup(&branch, pointer, destination.branch, GIT_BRANCH_LOCAL))
        defer { git_reference_free(branch) }
        try GitError.check(git_branch_set_upstream(branch, "\(destination.remote)/\(Self.branchName(destination.ref))"))
    }
}
