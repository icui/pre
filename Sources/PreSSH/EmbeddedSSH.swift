import CryptoKit
import Foundation
import Network
import NIOCore
import NIOSSH
import NIOTransportServices
import PreCore
import PreHostClient

/// An Ed25519 key the embedded client signs in with: the device's own (`DeviceSSHKey`) or, in
/// live checks on the Mac, a test key.
public struct SSHClientKey: Sendable {
    public let privateKey: Curve25519.Signing.PrivateKey

    public init(_ privateKey: Curve25519.Signing.PrivateKey) {
        self.privateKey = privateKey
    }

    /// `ssh-ed25519 AAAA…`, for a host's `authorized_keys`.
    public var publicKeyLine: String {
        String(openSSHPublicKey: NIOSSHPrivateKey(ed25519Key: privateKey).publicKey)
    }

    /// `ED25519 SHA256:…`.
    public var fingerprint: String {
        let fields = publicKeyLine.split(separator: " ")
        return KnownHostsFile.fingerprint(keyType: String(fields[0]), base64: String(fields[1]))
    }
}

/// A host as the embedded client reaches it: no SSH configuration, no agent, no jump hosts, one
/// key, and host keys only from Pre's own file.
public struct EmbeddedSSHDestination: Sendable {
    public var user: String
    public var host: String
    public var port: Int
    /// nil when the device has no key yet: connecting then stops with an authentication error.
    public var key: SSHClientKey?
    /// Pre's own known-hosts file.
    public var trustedKeys: KnownHostsFile
    public var connectTimeout: Duration = .seconds(10)

    public init(user: String, host: String, port: Int = 22, key: SSHClientKey?, trustedKeys: KnownHostsFile) {
        self.user = user
        self.host = host
        self.port = port
        self.key = key
        self.trustedKeys = trustedKeys
    }

    /// The name the host's keys are filed under.
    public var keyName: String { HostAddress.keyName(host, port: port) }

    public func validate() throws {
        guard HostAddress.isSafeName(user), HostAddress.isSafeName(host), (1...65535).contains(port) else {
            throw ServerConnectError.incompatible("\(user)@\(host):\(port) isn't a usable SSH destination.")
        }
        guard key != nil else {
            throw ServerConnectError.authentication("This device has no SSH key yet.")
        }
    }
}

/// The iPad's transport: Apple's SwiftNIO SSH over Network.framework, one SSH connection per
/// command like the Mac's `ssh` without connection sharing. Supports Ed25519 and ECDSA host keys,
/// curve25519 and NIST ECDH key exchange, AES-GCM and Ed25519 client keys. A host that offers none
/// of those (RSA-only host keys, CBC or CTR ciphers only) stops as incompatible.
@MainActor
public struct EmbeddedSSHTransport: ServerTransport {
    public let destination: EmbeddedSSHDestination

    public init(_ destination: EmbeddedSSHDestination) {
        self.destination = destination
    }

    public func validate() throws {
        try destination.validate()
    }

    public func start(_ command: String, onEvent: @escaping @MainActor (ServerChannelEvent) -> Void) -> any ServerChannel {
        EmbeddedSSHChannel(destination, command: command, mode: .exec, onEvent: onEvent)
    }

    public func run(_ command: String, input: Data, limit: Duration) async -> ServerCommandOutput {
        let run = CommandRun()
        let end = await run.start(destination, command: command, mode: .exec, input: input, limit: limit)
        let final: ServerChannelEnd = run.timedOut ? .failed(.stalled("the command took longer than \(limit.components.seconds) s")) : end
        return ServerCommandOutput(stdout: String(decoding: run.stdout, as: UTF8.self), stderr: String(decoding: run.stderr, as: UTF8.self), end: final)
    }

    /// Connect only far enough to receive the host's key (no credential is offered) and return it
    /// for the person to check. Nothing is written to any known-hosts file.
    public static func fetchHostKey(user: String, host: String, port: Int) async throws -> HostKeyOffer {
        let destination = EmbeddedSSHDestination(user: user, host: host, port: port, key: nil, trustedKeys: KnownHostsFile(url: URL(fileURLWithPath: "/dev/null")))
        guard HostAddress.isSafeName(user), HostAddress.isSafeName(host), (1...65535).contains(port) else {
            throw ServerConnectError.incompatible("\(user)@\(host):\(port) isn't a usable SSH destination.")
        }
        let run = CommandRun()
        let end = await run.start(destination, command: "true", mode: .captureHostKey, input: nil, limit: destination.connectTimeout)
        try Task.checkCancellation()
        if run.timedOut { throw ServerConnectError.stalled("Timed out waiting for the host key.") }
        guard let captured = run.offeredHostKey else {
            if case .failed(let error) = end { throw error }
            throw ServerConnectError.closed("the host sent no key")
        }
        return HostKeyOffer(lines: captured.line + "\n", fingerprints: [captured.fingerprint])
    }

    /// One shared Network.framework event loop for every embedded SSH connection.
    nonisolated static let group = NIOTSEventLoopGroup(loopCount: 1, defaultQoS: .userInitiated)
}

@MainActor
private final class CommandRun {
    var stdout = Data()
    var stderr = Data()
    var channel: EmbeddedSSHChannel?
    var timer: Task<Void, Never>?
    var timedOut = false
    var offeredHostKey: KnownHostsFile.Entry?

    func start(_ destination: EmbeddedSSHDestination, command: String, mode: EmbeddedSSHChannel.Mode,
               input: Data?, limit: Duration) async -> ServerChannelEnd {
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let opened = EmbeddedSSHChannel(destination, command: command, mode: mode) { event in
                    switch event {
                    case .stdout(let data): self.stdout.append(data)
                    case .stderr(let data): self.stderr.append(data)
                    case .end(let end):
                        self.offeredHostKey = self.channel?.offeredHostKey
                        // Let go of the channel and its queued input at once.
                        self.channel = nil
                        self.timer?.cancel()
                        continuation.resume(returning: end)
                    }
                }
                self.channel = opened
                if let input {
                    opened.write(input)
                    opened.finishInput()
                }
                self.timer = Task { @MainActor [weak opened] in
                    try? await Task.sleep(for: limit)
                    guard !Task.isCancelled, let opened, opened.isRunning else { return }
                    self.timedOut = true
                    opened.close()
                }
            }
        } onCancel: {
            Task { @MainActor in self.channel?.close() }
        }
    }
}

/// Hands the connection's events to the main actor, keeping the channel alive until it ends.
@MainActor
private final class Relay {
    var channel: EmbeddedSSHChannel?
    let onEvent: @MainActor (ServerChannelEvent) -> Void

    init(_ onEvent: @escaping @MainActor (ServerChannelEvent) -> Void) {
        self.onEvent = onEvent
    }

    func deliver(_ event: ServerChannelEvent) {
        if case .end = event {
            channel?.isRunning = false
            channel = nil
        }
        onEvent(event)
    }
}

/// One SSH connection running one command.
@MainActor
final class EmbeddedSSHChannel: ServerChannel {
    enum Mode { case exec, captureHostKey }

    private let core: ExecCore
    fileprivate(set) var isRunning = true

    init(_ destination: EmbeddedSSHDestination, command: String, mode: Mode,
         onEvent: @escaping @MainActor (ServerChannelEvent) -> Void) {
        let relay = Relay(onEvent)
        core = ExecCore(destination: destination, command: command, mode: mode) { event in
            DispatchQueue.main.async {
                MainActor.assumeIsolated { relay.deliver(event) }
            }
        }
        relay.channel = self
        core.start()
    }

    var offeredHostKey: KnownHostsFile.Entry? { core.offeredHostKey }

    func write(_ data: Data) {
        guard !data.isEmpty else { return }
        core.write(data)
    }

    /// Send end-of-file after everything written so far.
    func finishInput() {
        core.finishInput()
    }

    func close() {
        core.close()
    }
}

/// Why the embedded client gave up, before classification.
enum EmbeddedSSHRefusal: Error {
    case unknownHostKey(KnownHostsFile.Entry)
    case changedHostKey(KnownHostsFile.Entry)
    case hostKeyCaptured
    case authenticationRefused(NIOSSHAvailableUserAuthenticationMethods)
    case commandRefused
}

/// The connection's state, touched only on its event loop (and `offeredHostKey` once it ended).
final class ExecCore: @unchecked Sendable {
    let destination: EmbeddedSSHDestination
    let command: String
    let mode: EmbeddedSSHChannel.Mode
    /// Set when the receiver paces reading (`SSHCommandStream`); called on the event loop.
    struct Pull: Sendable {
        let accepted: @Sendable () -> Void
        /// Whether to ask for more output once a batch was delivered; otherwise `readMore` does.
        let wantsMore: @Sendable () -> Bool
    }
    let pull: Pull?
    private let emit: @Sendable (ServerChannelEvent) -> Void
    private let loop: EventLoop
    private let trusted: [KnownHostsFile.Entry]

    private var parent: Channel?
    private var child: Channel?
    private var accepted = false
    private var pending: [ByteBuffer] = []
    private var inputFinished = false
    private var closedLocally = false
    private var ended = false
    private var connected = false
    private var exitStatus: Int32?
    private var exitSignal: String?
    private var error: Error?
    private let lock = NSLock()
    private var _offered: KnownHostsFile.Entry?

    init(destination: EmbeddedSSHDestination, command: String, mode: EmbeddedSSHChannel.Mode, pull: Pull? = nil,
         emit: @escaping @Sendable (ServerChannelEvent) -> Void) {
        self.destination = destination
        self.command = command
        self.mode = mode
        self.pull = pull
        self.emit = emit
        loop = EmbeddedSSHTransport.group.next()
        // Read before connecting, off the event loop.
        trusted = mode == .exec ? destination.trustedKeys.entries(for: destination.keyName) : []
    }

    var offeredHostKey: KnownHostsFile.Entry? {
        lock.withLock { _offered }
    }

    func start() {
        let timeout = TimeAmount.nanoseconds(Int64(destination.connectTimeout.components.seconds) * 1_000_000_000)
        // TCP keepalive, as the Mac's ssh sends ServerAliveInterval=15: a link a router dropped or a
        // host that went to sleep ends within about a minute, so the session reconnects instead of
        // showing Connected over a dead socket. (SwiftNIO SSH has no public keepalive request.)
        let tcp = NWProtocolTCP.Options()
        tcp.enableKeepalive = true
        tcp.keepaliveIdle = 15
        tcp.keepaliveInterval = 15
        tcp.keepaliveCount = 3
        let bootstrap = NIOTSConnectionBootstrap(group: loop)
            .connectTimeout(timeout)
            .tcpOptions(tcp)
            // Fail at once on a refused or unreachable host instead of waiting for the network.
            .channelOption(NIOTSChannelOptions.waitForActivity, value: false)
            .channelInitializer { [self] channel in
                channel.eventLoop.makeCompletedFuture {
                    let configuration = SSHClientConfiguration(userAuthDelegate: KeyOffer(core: self), serverAuthDelegate: HostKeyCheck(core: self))
                    try channel.pipeline.syncOperations.addHandler(
                        NIOSSHHandler(role: .client(configuration), allocator: channel.allocator, inboundChildChannelInitializer: nil))
                    try channel.pipeline.syncOperations.addHandler(ConnectionErrors(core: self))
                }
            }
        bootstrap.connect(host: destination.host, port: destination.port).whenComplete { [self] result in
            switch result {
            case .failure(let error):
                finish(.failed(.network("connect to host \(destination.host) port \(destination.port): \(Self.describe(error))")))
            case .success(let channel):
                connected = true
                parent = channel
                channel.closeFuture.whenComplete { [self] _ in finishFromState() }
                if closedLocally { channel.close(promise: nil); return }
                openSession(on: channel)
            }
        }
    }

    private func openSession(on channel: Channel) {
        do {
            let handler = try channel.pipeline.syncOperations.handler(type: NIOSSHHandler.self)
            let promise = channel.eventLoop.makePromise(of: Channel.self)
            handler.createChannel(promise, channelType: .session) { [self] child, _ in
                child.eventLoop.makeCompletedFuture {
                    try child.pipeline.syncOperations.addHandler(ExecHandler(core: self))
                }
            }
            promise.futureResult.whenFailure { [self] error in record(error) }
        } catch {
            record(error)
        }
    }

    // MARK: From the main actor

    func write(_ data: Data) {
        loop.execute { [self] in
            var offset = 0
            while offset < data.count {
                let end = min(offset + 32 * 1024, data.count)
                pending.append(ByteBuffer(bytes: data[data.startIndex + offset ..< data.startIndex + end]))
                offset = end
            }
            flush()
        }
    }

    /// Writes once the command runs; `sent` follows when the bytes left or never will.
    func write(_ buffer: ByteBuffer, sent: @escaping @Sendable () -> Void) {
        loop.execute { [self] in
            guard let child else { sent(); return }
            child.writeAndFlush(SSHChannelData(type: .channel, data: .byteBuffer(buffer))).whenComplete { _ in sent() }
        }
    }

    func readMore() {
        loop.execute { [self] in child?.read() }
    }

    func finishInput() {
        loop.execute { [self] in
            inputFinished = true
            flush()
        }
    }

    func close() {
        loop.execute { [self] in
            closedLocally = true
            if let parent { parent.close(promise: nil) } else if !connected {
                // Still connecting: the connect completion closes it.
            }
        }
    }

    // MARK: On the event loop

    func noteHostKey(_ key: NIOSSHPublicKey) -> EmbeddedSSHRefusal? {
        let fields = String(openSSHPublicKey: key).split(separator: " ").map(String.init)
        let entry = KnownHostsFile.Entry(names: [destination.keyName], keyType: fields[0], key: fields[1])
        lock.withLock { _offered = entry }
        if mode == .captureHostKey { return .hostKeyCaptured }
        if trusted.contains(where: { $0.keyType == entry.keyType && $0.key == entry.key }) { return nil }
        // Any other key filed for this host, of whatever type, fails closed as a changed key.
        return trusted.isEmpty ? .unknownHostKey(entry) : .changedHostKey(entry)
    }

    func accepted(_ channel: Channel) {
        child = channel
        accepted = true
        flush()
        if let pull {
            pull.accepted()
            channel.read()
        }
    }

    private func flush() {
        guard accepted, let child else { return }
        for buffer in pending {
            child.write(SSHChannelData(type: .channel, data: .byteBuffer(buffer)), promise: nil)
        }
        pending = []
        child.flush()
        if inputFinished {
            inputFinished = false
            child.close(mode: .output, promise: nil)
        }
    }

    func received(_ data: SSHChannelData) {
        guard case .byteBuffer(let buffer) = data.data else { return }
        let bytes = Data(buffer.readableBytesView)
        switch data.type {
        case .channel: emit(.stdout(bytes))
        case .stdErr: emit(.stderr(bytes))
        default: break
        }
    }

    func readCompleted() {
        if let pull, pull.wantsMore() { child?.read() }
    }

    func exited(_ status: Int32) { exitStatus = status }
    func signaled(_ name: String) { exitSignal = name }

    func record(_ error: Error) {
        if self.error == nil { self.error = error }
        parent?.close(promise: nil)
    }

    func childClosed() {
        parent?.close(promise: nil)
    }

    private func finishFromState() {
        if closedLocally {
            finish(.closed)
        } else if let exitStatus {
            finish(.exited(exitStatus))
        } else if let error {
            finish(.failed(classify(error)))
        } else if let exitSignal {
            finish(.failed(.closed("the remote command ended with signal \(exitSignal)")))
        } else {
            finish(.failed(.closed("the connection to \(destination.host) closed")))
        }
    }

    private func finish(_ end: ServerChannelEnd) {
        guard !ended else { return }
        ended = true
        // Input the host never accepted (an upload whose connection failed) is dropped here.
        pending = []
        emit(.end(closedLocally ? .closed : end))
    }

    private func classify(_ error: Error) -> ServerConnectError {
        let name = destination.keyName
        switch error {
        case EmbeddedSSHRefusal.unknownHostKey(let entry):
            return .unknownHostKey("No \(KnownHostsFile.label(entry.keyType)) host key is known for \(name) in Pre.")
        case EmbeddedSSHRefusal.changedHostKey(let entry):
            return .hostIdentity("Host key for \(name) has changed: it offered \(entry.fingerprint).")
        case EmbeddedSSHRefusal.hostKeyCaptured:
            return .unknownHostKey("Received the host key for \(name).")
        case EmbeddedSSHRefusal.authenticationRefused:
            return .authentication("\(destination.user)@\(destination.host): Permission denied (publickey).")
        case EmbeddedSSHRefusal.commandRefused:
            return .incompatible("the host refused to run the bootstrap command")
        case let error as NIOSSHError where error.type == .keyExchangeNegotiationFailure:
            return .incompatible("\(destination.host) offers no key exchange, host key or cipher this device supports "
                + "(Ed25519 or ECDSA host keys, curve25519 or ECDH key exchange, AES-GCM).")
        case let error as NIOSSHError where error.type == .tcpShutdown:
            return .closed("the connection to \(destination.host) closed")
        case is NIOSSHError:
            return .incompatible("SSH: \(error)")
        default:
            return .closed(Self.describe(error))
        }
    }

    static func describe(_ error: Error) -> String {
        if let error = error as? ChannelError, case .connectTimeout = error { return "Operation timed out" }
        if let error = error as? NWError {
            switch error {
            case .posix(let code): return String(cString: strerror(code.rawValue))
            case .dns: return "Could not resolve the host name"
            default: return error.localizedDescription
            }
        }
        let text = (error as NSError).localizedDescription
        return text.isEmpty ? "\(error)" : text
    }
}

/// Offers the key once; a second request means the host refused it.
private final class KeyOffer: NIOSSHClientUserAuthenticationDelegate {
    private let core: ExecCore
    private var offered = false

    init(core: ExecCore) { self.core = core }

    func nextAuthenticationType(availableMethods: NIOSSHAvailableUserAuthenticationMethods,
                                nextChallengePromise: EventLoopPromise<NIOSSHUserAuthenticationOffer?>) {
        guard !offered, availableMethods.contains(.publicKey), let key = core.destination.key else {
            nextChallengePromise.fail(EmbeddedSSHRefusal.authenticationRefused(availableMethods))
            return
        }
        offered = true
        nextChallengePromise.succeed(NIOSSHUserAuthenticationOffer(
            username: core.destination.user, serviceName: "",
            offer: .privateKey(.init(privateKey: NIOSSHPrivateKey(ed25519Key: key.privateKey)))))
    }
}

private final class HostKeyCheck: NIOSSHClientServerAuthenticationDelegate {
    private let core: ExecCore

    init(core: ExecCore) { self.core = core }

    func validateHostKey(hostKey: NIOSSHPublicKey, validationCompletePromise: EventLoopPromise<Void>) {
        if let refusal = core.noteHostKey(hostKey) {
            validationCompletePromise.fail(refusal)
        } else {
            validationCompletePromise.succeed(())
        }
    }
}

/// Records the first error on the connection and closes it.
private final class ConnectionErrors: ChannelInboundHandler {
    typealias InboundIn = Any
    private let core: ExecCore

    init(core: ExecCore) { self.core = core }

    func errorCaught(context: ChannelHandlerContext, error: Error) {
        core.record(error)
        context.close(promise: nil)
    }
}

/// Runs the command on the session channel and passes its output and exit status on.
private final class ExecHandler: ChannelDuplexHandler {
    typealias InboundIn = SSHChannelData
    typealias OutboundIn = SSHChannelData
    typealias OutboundOut = SSHChannelData
    private let core: ExecCore

    init(core: ExecCore) { self.core = core }

    func handlerAdded(context: ChannelHandlerContext) {
        // Keep reading output and the exit status after the host closes its side.
        context.channel.setOption(ChannelOptions.allowRemoteHalfClosure, value: true).whenFailure { [core] error in core.record(error) }
        if core.pull != nil {
            context.channel.setOption(ChannelOptions.autoRead, value: false).whenFailure { [core] error in core.record(error) }
        }
    }

    func channelActive(context: ChannelHandlerContext) {
        context.triggerUserOutboundEvent(SSHChannelRequestEvent.ExecRequest(command: core.command, wantReply: true), promise: nil)
        context.fireChannelActive()
    }

    func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
        switch event {
        case is ChannelSuccessEvent: core.accepted(context.channel)
        case is ChannelFailureEvent:
            core.record(EmbeddedSSHRefusal.commandRefused)
            context.close(promise: nil)
        case let status as SSHChannelRequestEvent.ExitStatus: core.exited(Int32(truncatingIfNeeded: status.exitStatus))
        case let signal as SSHChannelRequestEvent.ExitSignal: core.signaled(signal.signalName)
        default: context.fireUserInboundEventTriggered(event)
        }
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        core.received(unwrapInboundIn(data))
    }

    func channelReadComplete(context: ChannelHandlerContext) {
        core.readCompleted()
        context.fireChannelReadComplete()
    }

    func channelInactive(context: ChannelHandlerContext) {
        core.childClosed()
        context.fireChannelInactive()
    }

    func errorCaught(context: ChannelHandlerContext, error: Error) {
        core.record(error)
        context.close(promise: nil)
    }
}
