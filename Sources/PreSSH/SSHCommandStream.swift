import Foundation
import NIOCore
import PreCore
import PreHostClient

/// One remote command with blocking reads and writes, for code that owns a background thread and
/// can't await (libgit2). Memory stays bounded in both directions: reading from the network pauses
/// while `highWater` bytes wait here (the SSH window then stops the host after 8 MiB more), and
/// `write` waits while `highWater` bytes haven't left yet. `close` may be called from any thread
/// and wakes a blocked call. Never call the blocking methods on the main thread.
public final class SSHCommandStream: @unchecked Sendable {
    static let highWater = 4 << 20

    private let condition = NSCondition()
    private let timeout: TimeInterval
    private var core: ExecCore!
    // Guarded by `condition`.
    private var chunks: [Data] = []
    private var head = 0
    private var offset = 0
    private var buffered = 0
    private var unsent = 0
    private var progress = 0
    private var errorOutput = Data()
    private var accepted = false
    private var end: ServerChannelEnd?

    /// `timeout`: how long a call waits without any progress before it fails.
    public init(_ destination: EmbeddedSSHDestination, command: String, timeout: Duration = .seconds(60)) {
        self.timeout = TimeInterval(timeout.components.seconds)
        core = ExecCore(destination: destination, command: command, mode: .exec, pull: ExecCore.Pull(
            accepted: { [weak self] in self?.update { $0.accepted = true } },
            wantsMore: { [weak self] in self?.wantsMore ?? false }
        )) { [weak self] event in
            self?.update { this in
                switch event {
                case .stdout(let data):
                    this.chunks.append(data)
                    this.buffered += data.count
                case .stderr(let data):
                    this.errorOutput.append(data.prefix(max(0, 8192 - this.errorOutput.count)))
                case .end(let end):
                    this.end = end
                }
            }
        }
    }

    deinit { core.close() }

    /// Connects, checks the host's key, signs in and starts the command.
    public func open() throws {
        try core.destination.validate()
        core.start()
        condition.lock()
        defer { condition.unlock() }
        try wait { accepted || end != nil }
        if !accepted { throw failure() }
    }

    /// Waits for output and copies some of it; 0 once the command has ended successfully.
    public func read(into target: UnsafeMutableRawBufferPointer) throws -> Int {
        condition.lock()
        defer { condition.unlock() }
        try wait { buffered > 0 || end != nil }
        guard buffered > 0 else {
            if end == .exited(0) { return 0 }
            throw failure()
        }
        let wasFull = buffered >= Self.highWater
        var copied = 0
        while copied < target.count, head < chunks.count {
            let chunk = chunks[head]
            let count = min(target.count - copied, chunk.count - offset)
            chunk.withUnsafeBytes { source in
                target.baseAddress!.advanced(by: copied).copyMemory(from: source.baseAddress!.advanced(by: offset), byteCount: count)
            }
            copied += count
            offset += count
            if offset == chunk.count {
                chunks[head] = Data()
                head += 1
                offset = 0
            }
        }
        if head == chunks.count {
            chunks.removeAll(keepingCapacity: true)
            head = 0
        }
        buffered -= copied
        if wasFull, buffered < Self.highWater { core.readMore() }
        return copied
    }

    public func write(_ source: UnsafeRawBufferPointer) throws {
        condition.lock()
        defer { condition.unlock() }
        // In pieces: libgit2 can hand over a whole large file at once.
        var start = 0
        while start < source.count {
            try wait { unsent < Self.highWater || end != nil }
            if end != nil { throw failure() }
            let piece = UnsafeRawBufferPointer(rebasing: source[start..<min(start + (1 << 20), source.count)])
            let count = piece.count
            start += count
            unsent += count
            core.write(ByteBuffer(bytes: piece)) { [weak self] in self?.update { $0.unsent -= count } }
        }
    }

    public func close() {
        core.close()
        update { if $0.end == nil { $0.end = .closed } }
    }

    // MARK: Internals

    private var wantsMore: Bool { condition.withLock { buffered < Self.highWater } }

    private func update(_ change: (SSHCommandStream) -> Void) {
        condition.withLock {
            // Nothing after the end counts, such as the connection's own end after `close`.
            guard end == nil else { return }
            change(self)
            progress += 1
            condition.broadcast()
        }
    }

    /// Waits, with `condition` held, until `ready`; the timeout starts again at each event.
    private func wait(until ready: () -> Bool) throws {
        while !ready() {
            let seen = progress
            if !condition.wait(until: Date(timeIntervalSinceNow: timeout)), seen == progress, !ready() {
                core.close()
                end = .failed(.stalled("\(core.destination.host) stopped responding."))
            }
        }
    }

    /// Why the command can't go on, with what the host said on standard error.
    private func failure() -> ServerConnectError {
        let said = String(decoding: errorOutput, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        switch end {
        case .failed(let error): return error
        case .exited(let status): return .closed(said.isEmpty ? "the remote command ended with status \(status)" : said)
        case .closed, nil: return .closed("the connection was closed")
        }
    }
}
