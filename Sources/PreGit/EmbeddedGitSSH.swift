import Clibgit2
import Foundation
import PreCore
import PreGitShim
import PreHostClient
import PreSSH

// Git over SSH: a libgit2 smart subtransport that runs `git-upload-pack` or `git-receive-pack`
// through Pre's embedded SSH client. libgit2 itself is built without SSH and hands `ssh://` and
// scp-style URLs to the transport registered here.

/// An SSH remote: `ssh://user@host[:port]/path` or `user@host:path`.
public struct GitSSHAddress: Equatable, Sendable {
    public private(set) var user: String
    public private(set) var host: String
    public private(set) var port = 22
    var path: String

    public init?(_ url: String) {
        if url.lowercased().hasPrefix("ssh://") {
            guard let parts = URLComponents(string: url), let user = parts.user, let host = parts.host,
                  parts.password == nil, parts.query == nil, parts.fragment == nil else { return nil }
            self.user = user
            self.host = host
            port = parts.port ?? 22
            // `ssh://host/~/repo` is relative to the home folder, as in Git.
            path = parts.path.hasPrefix("/~") ? String(parts.path.dropFirst()) : parts.path
        } else {
            guard !url.contains("://"), let colon = url.firstIndex(of: ":"), !url[..<colon].contains("/"),
                  let at = url[..<colon].lastIndex(of: "@") else { return nil }
            user = String(url[..<at])
            host = String(url[url.index(after: at)..<colon])
            path = String(url[url.index(after: colon)...])
        }
        // A path starting with a dash would read as an option on the host.
        guard !user.isEmpty, !host.isEmpty, !path.isEmpty, path != "/", !path.hasPrefix("-") else { return nil }
    }

    func command(_ service: String) -> String {
        "\(service) '\(path.replacingOccurrences(of: "'", with: "'\\''"))'"
    }
}

/// What one Git operation needs to use SSH remotes, and the way to stop it.
public final class GitSSHAccess: @unchecked Sendable {
    let key: SSHClientKey?
    let trustedKeys: KnownHostsFile
    let timeout: Duration
    private let lock = NSLock()
    private var stream: SSHCommandStream?
    private var cancelled = false
    private var received = 0
    private var address: GitSSHAddress?
    private var _failure: ServerConnectError?

    public init(key: SSHClientKey?, trustedKeys: KnownHostsFile, timeout: Duration = .seconds(60)) {
        self.key = key
        self.trustedKeys = trustedKeys
        self.timeout = timeout
    }

    public var isCancelled: Bool { lock.withLock { cancelled } }
    /// Bytes read from the host so far.
    public var receivedBytes: Int { lock.withLock { received } }
    fileprivate func count(_ bytes: Int) { lock.withLock { received += bytes } }
    /// Why the first failed connection failed, for the UI to tell a host key question from a refused key.
    public var failure: ServerConnectError? { lock.withLock { _failure } }

    /// The first failure as one the UI can act on, when it is about the server's or this device's key.
    var keyError: GitRemoteError? {
        lock.withLock {
            guard let address else { return nil }
            switch _failure {
            case .unknownHostKey: return .unknownServerKey(address)
            case .hostIdentity: return .changedServerKey(address)
            case .authentication: return .keyRefused(address)
            default: return nil
            }
        }
    }

    /// Stops the operation from any thread, waking a blocked read or write.
    public func cancel() {
        let open = lock.withLock { cancelled = true; return stream }
        open?.close()
    }

    fileprivate func open(_ address: GitSSHAddress, service: String) throws -> SSHCommandStream {
        let destination = EmbeddedSSHDestination(user: address.user, host: address.host, port: address.port,
                                                 key: key, trustedKeys: trustedKeys)
        let opened = SSHCommandStream(destination, command: address.command(service), timeout: timeout)
        try lock.withLock {
            if cancelled { throw ServerConnectError.closed("cancelled") }
            stream = opened
            if _failure == nil { self.address = address }
        }
        try opened.open()
        return opened
    }

    /// Records `error` for libgit2 and the caller, and returns libgit2's code for it.
    fileprivate func report(_ error: Error) -> Int32 {
        if isCancelled {
            git_error_set_str(Int32(GIT_ERROR_SSH.rawValue), "The operation was cancelled.")
            return GIT_EUSER.rawValue
        }
        let failure = error as? ServerConnectError
        lock.withLock { if _failure == nil { _failure = failure } }
        git_error_set_str(Int32(GIT_ERROR_SSH.rawValue), error.localizedDescription)
        if case .authentication = failure { return GIT_EAUTH.rawValue }
        return GIT_ERROR.rawValue
    }
}

enum GitSSHTransport {
    /// libgit2 passes back the pointers to the C structs, which are the first fields here.
    private struct Subtransport {
        var parent: git_smart_subtransport
        let owner: UnsafeMutablePointer<git_transport>
        var stream: UnsafeMutablePointer<Stream>?
    }

    private struct Stream {
        var parent: git_smart_subtransport_stream
        let access: Unmanaged<GitSSHAccess>
        let command: Unmanaged<SSHCommandStream>
    }

    /// Call once, after `git_libgit2_init`.
    static func register() {
        let definition = UnsafeMutablePointer<git_smart_subtransport_definition>.allocate(capacity: 1)
        definition.initialize(to: git_smart_subtransport_definition(callback: { out, owner, _ in
            let made = UnsafeMutablePointer<Subtransport>.allocate(capacity: 1)
            made.initialize(to: Subtransport(
                parent: git_smart_subtransport(action: GitSSHTransport.action, close: { _ in 0 }, free: { pointer in
                    let this = UnsafeMutableRawPointer(pointer!).assumingMemoryBound(to: Subtransport.self)
                    this.deinitialize(count: 1)
                    this.deallocate()
                }), owner: owner!, stream: nil))
            out!.pointee = UnsafeMutableRawPointer(made).assumingMemoryBound(to: git_smart_subtransport.self)
            return 0
        }, rpc: 0, param: nil))
        git_transport_register("ssh", git_transport_smart, definition)
    }

    /// Listing refs starts the command; the transfer that follows continues on the same stream.
    private static let action: @convention(c) (
        UnsafeMutablePointer<UnsafeMutablePointer<git_smart_subtransport_stream>?>?, UnsafeMutablePointer<git_smart_subtransport>?,
        UnsafePointer<CChar>?, git_smart_service_t) -> Int32 = { out, pointer, url, service in
        let this = UnsafeMutableRawPointer(pointer!).assumingMemoryBound(to: Subtransport.self)
        if service == GIT_SERVICE_UPLOADPACK || service == GIT_SERVICE_RECEIVEPACK {
            guard let stream = this.pointee.stream else {
                git_error_set_str(Int32(GIT_ERROR_SSH.rawValue), "The SSH connection isn’t open.")
                return GIT_ERROR.rawValue
            }
            out!.pointee = UnsafeMutableRawPointer(stream).assumingMemoryBound(to: git_smart_subtransport_stream.self)
            return 0
        }
        var options = git_remote_connect_options()
        guard git_transport_remote_connect_options(&options, this.pointee.owner) == 0 else { return GIT_ERROR.rawValue }
        defer { git_remote_connect_options_dispose(&options) }
        let callbacks = options.callbacks.payload.map { Unmanaged<GitTransportCallbacks>.fromOpaque($0).takeUnretainedValue() }
        guard let access = callbacks?.ssh, let address = GitSSHAddress(String(cString: url!)) else {
            git_error_set_str(Int32(GIT_ERROR_SSH.rawValue), "Pre can’t use this SSH address. Use user@host:path or ssh://user@host/path.")
            return GIT_ERROR.rawValue
        }
        do {
            let command = try access.open(address, service: service == GIT_SERVICE_UPLOADPACK_LS ? "git-upload-pack" : "git-receive-pack")
            let stream = UnsafeMutablePointer<Stream>.allocate(capacity: 1)
            stream.initialize(to: Stream(
                parent: git_smart_subtransport_stream(subtransport: pointer, read: read, write: write, free: free),
                access: .passRetained(access), command: .passRetained(command)))
            this.pointee.stream = stream
            out!.pointee = UnsafeMutableRawPointer(stream).assumingMemoryBound(to: git_smart_subtransport_stream.self)
            return 0
        } catch {
            return access.report(error)
        }
    }

    private static let read: @convention(c) (
        UnsafeMutablePointer<git_smart_subtransport_stream>?, UnsafeMutablePointer<CChar>?, Int, UnsafeMutablePointer<Int>?) -> Int32 = { pointer, buffer, size, count in
        let this = UnsafeMutableRawPointer(pointer!).assumingMemoryBound(to: Stream.self)
        do {
            let copied = try this.pointee.command.takeUnretainedValue().read(into: UnsafeMutableRawBufferPointer(start: buffer, count: size))
            count!.pointee = copied
            this.pointee.access.takeUnretainedValue().count(copied)
            return 0
        } catch {
            return this.pointee.access.takeUnretainedValue().report(error)
        }
    }

    private static let write: @convention(c) (
        UnsafeMutablePointer<git_smart_subtransport_stream>?, UnsafePointer<CChar>?, Int) -> Int32 = { pointer, buffer, size in
        let this = UnsafeMutableRawPointer(pointer!).assumingMemoryBound(to: Stream.self)
        do {
            try this.pointee.command.takeUnretainedValue().write(UnsafeRawBufferPointer(start: buffer, count: size))
            return 0
        } catch {
            return this.pointee.access.takeUnretainedValue().report(error)
        }
    }

    private static let free: @convention(c) (UnsafeMutablePointer<git_smart_subtransport_stream>?) -> Void = { pointer in
        let this = UnsafeMutableRawPointer(pointer!).assumingMemoryBound(to: Stream.self)
        UnsafeMutableRawPointer(this.pointee.parent.subtransport!).assumingMemoryBound(to: Subtransport.self).pointee.stream = nil
        let command = this.pointee.command.takeRetainedValue()
        command.close()
        this.pointee.access.release()
        this.deinitialize(count: 1)
        this.deallocate()
    }
}
