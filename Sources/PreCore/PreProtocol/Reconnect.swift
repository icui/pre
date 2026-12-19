import Foundation

/// Backoff and stall limits for connecting to Pre Server. Shared by both clients.
public struct ReconnectPolicy: Equatable, Sendable {
    public var initialDelay: Duration
    public var maximumDelay: Duration
    /// A bootstrap step with no reply for this long is a stall.
    public var stallTimeout: Duration

    public init(initialDelay: Duration = .seconds(1), maximumDelay: Duration = .seconds(30), stallTimeout: Duration = .seconds(20)) {
        self.initialDelay = initialDelay
        self.maximumDelay = maximumDelay
        self.stallTimeout = stallTimeout
    }

    /// Exponential, capped, then scaled by `jitter` in 0..<1 to between half and all of it, so
    /// clients that lost the same network don't retry in step.
    public func delay(afterFailures failures: Int, jitter: Double) -> Duration {
        let base = initialDelay * Int(pow(2, Double(min(failures, 20))))
        let capped = min(base, maximumDelay)
        return capped * (0.5 + 0.5 * min(max(jitter, 0), 1))
    }
}

/// Keeps one connection to Pre Server: retries transient failures with capped backoff and
/// jitter, retries at once on wake, waits for Retry after a busy or uncertain owner, and stops
/// on identity, authentication and protocol errors. Cancel stops everything.
@MainActor
public final class ReconnectController<Connection> {
    public enum State: Equatable, Sendable {
        case idle
        /// `attempt` counts from 1 since the last success, Retry or wake.
        case connecting(attempt: Int)
        case waiting(attempt: Int, delay: Duration, error: ServerConnectError)
        case connected
        /// A busy or uncertain owner: nothing retries until Retry.
        case needsRetry(ServerConnectError)
        case stopped(ServerConnectError)
        case cancelled
    }

    public private(set) var state: State = .idle {
        didSet { onStateChange?(state) }
    }
    public private(set) var connection: Connection?
    public var onStateChange: ((State) -> Void)?

    private let policy: ReconnectPolicy
    private let connect: @MainActor () async throws -> Connection
    private let discard: @MainActor (Connection) -> Void
    private let classify: (Error) -> ServerConnectError
    private let sleep: @Sendable (Duration) async throws -> Void
    private let jitter: () -> Double
    private var task: Task<Void, Never>?
    private var generation = 0

    public init(policy: ReconnectPolicy = .init(),
                connect: @escaping @MainActor () async throws -> Connection,
                discard: @escaping @MainActor (Connection) -> Void,
                classify: @escaping (Error) -> ServerConnectError,
                sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
                jitter: @escaping () -> Double = { Double.random(in: 0..<1) }) {
        self.policy = policy
        self.connect = connect
        self.discard = discard
        self.classify = classify
        self.sleep = sleep
        self.jitter = jitter
    }

    /// Connect now. Also the Retry action: it skips any wait and resets the backoff.
    public func retry() {
        switch state {
        case .connecting, .connected: return
        default: begin()
        }
    }

    public func start() { retry() }

    /// Stop trying and drop the connection attempt in progress. An open connection stays open.
    public func cancel() {
        guard state != .connected else { return }
        generation += 1
        task?.cancel()
        task = nil
        state = .cancelled
    }

    /// The device woke or the network came back: try now instead of finishing the wait.
    public func noteWake() {
        if case .waiting = state { begin() }
    }

    /// The open connection ended. Transient losses reconnect at once.
    public func connectionLost(_ error: Error) {
        guard state == .connected else { return }
        connection = nil
        let failure = classify(error)
        if failure.recovery == .retryAutomatically { begin() } else { fail(failure, failures: 0, generation: generation) }
    }

    private func begin() {
        generation += 1
        task?.cancel()
        let current = generation
        state = .connecting(attempt: 1)
        task = Task { [weak self] in await self?.attempt(failures: 0, generation: current) }
    }

    private func attempt(failures: Int, generation current: Int) async {
        guard current == generation else { return }
        state = .connecting(attempt: failures + 1)
        do {
            let opened = try await connect()
            guard current == generation else { discard(opened); return }
            connection = opened
            state = .connected
        } catch {
            guard current == generation else { return }
            fail(classify(error), failures: failures, generation: current)
        }
    }

    private func fail(_ error: ServerConnectError, failures: Int, generation current: Int) {
        switch error.recovery {
        case .stop: state = .stopped(error)
        case .waitForRetry: state = .needsRetry(error)
        case .retryAutomatically:
            let delay = policy.delay(afterFailures: failures, jitter: jitter())
            state = .waiting(attempt: failures + 1, delay: delay, error: error)
            task = Task { [weak self, sleep] in
                do { try await sleep(delay) } catch { return }
                await self?.attempt(failures: failures + 1, generation: current)
            }
        }
    }
}
