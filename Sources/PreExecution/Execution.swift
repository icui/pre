@_exported import PreCore
import Foundation

/// One host session. Only the host adapter sees local directories, credentials and PIDs.
/// Calls and driver callbacks share a serial executor, including synchronous launch failures.
@MainActor
public final class ExecutionService {
    public typealias Observer = @MainActor @Sendable (ExecutionEvent) -> Void
    public typealias Stop = @MainActor () -> Void

    private final class Record {
        let run: ExecutionRun
        var observer: Observer?
        var stop: Stop?
        var outcome: ProcessOutcome?
        var stopping = false
        var history = ArraySlice<ExecutionEvent?>()
        var bytes = 0
        var cursor = 0
        var approvals: [RunApproval] = []

        init(_ run: ExecutionRun, observer: Observer?) {
            self.run = run
            self.observer = observer
        }
    }

    public let capabilities: Set<RunKind>
    private var records: [ProcessRunID: Record] = [:]

    public init(capabilities: Set<RunKind> = [.task]) {
        self.capabilities = capabilities
    }

    /// `id` lets a client bind its records to the run before any event arrives (a launch can
    /// fail synchronously). It must be fresh. `account` is immutable once the run starts.
    @discardableResult
    public func start(id: ProcessRunID = ProcessRunID(), in worktree: Worktree, kind: RunKind,
                      account: AgentAccountBinding? = nil, observe: Observer? = nil,
                      launch: (ProcessRunID, @escaping Observer) -> Stop) throws -> ExecutionRun {
        guard capabilities.contains(kind) else { throw ExecutionError.unsupported(kind) }
        let run = ExecutionRun(id: id, worktree: worktree, kind: kind, account: account)
        let record = Record(run, observer: observe)
        records[run.id] = record
        let stop = launch(run.id) { [weak self] event in self?.receive(event, for: run.id) }
        if record.outcome == nil { record.stop = stop }
        return run
    }

    private func receive(_ event: ExecutionEvent, for id: ProcessRunID) {
        guard let record = records[id], record.outcome == nil else { return }
        record.cursor += 1
        var delivered = event
        switch event {
        case .finished(let outcome):
            let result: ProcessOutcome = record.stopping ? .cancelled : outcome
            record.outcome = result
            record.stop = nil
            record.approvals = []
            delivered = .finished(result)
        case .output(_, let data), .pty(let data), .agent(let data):
            record.bytes += data.count
            record.history.append(event)
            // Typing in a terminal and a streamed reply make many tiny events; the byte limit is the one that matters.
            let limit = record.run.kind != .task ? 65536 : 8192
            while record.bytes > 2 * 1024 * 1024 || record.history.count > limit {
                if record.history.startIndex >= 8192 { record.history = ArraySlice(Array(record.history)) }
                // A slice can keep its discarded prefix alive. Release byte buffers immediately.
                let oldest = record.history.startIndex
                let dropped = record.history[oldest]
                record.history[oldest] = nil
                record.history.removeFirst()
                switch dropped {
                case .output(_, let chunk), .pty(let chunk), .agent(let chunk): record.bytes -= chunk.count
                case .finished, nil: break
                }
            }
        }
        record.observer?(delivered)
        if record.outcome != nil { record.observer = nil }
    }

    private func lookup(_ id: ProcessRunID) throws -> Record {
        guard let record = records[id] else { throw ExecutionError.unknownRun(id) }
        return record
    }

    /// Replace the live consumer, or detach without stopping the process.
    public func observe(_ id: ProcessRunID, with observer: Observer?) throws {
        let record = try lookup(id)
        if record.outcome == nil { record.observer = observer }
    }

    /// Replay the retained tail before switching to live delivery.
    /// Reattachment cannot switch accounts: if `expectedAccount` is set and differs from the
    /// run's bound account, throws `ExecutionError.accountMismatch`.
    public func reattach(_ id: ProcessRunID, expectedAccount: AgentAccountBinding? = nil,
                         observe: @escaping Observer) throws -> ExecutionRun {
        let record = try lookup(id)
        if let expectedAccount, record.run.account != expectedAccount {
            throw ExecutionError.accountMismatch
        }
        try replay(id, after: 0) { _, event in observe(event) }
        try self.observe(id, with: observe)
        return record.run
    }

    public func setApprovals(_ approvals: [RunApproval], for id: ProcessRunID) throws {
        let record = try lookup(id)
        if record.outcome == nil { record.approvals = approvals }
    }

    public func approvals(_ id: ProcessRunID) throws -> [RunApproval] { try lookup(id).approvals }

    public func cursor(_ id: ProcessRunID) throws -> Int { try lookup(id).cursor }

    /// Sequence numbers survive trimming. Completion lives outside the byte budget.
    @discardableResult
    public func replay(_ id: ProcessRunID, after: Int, emit: (Int, ExecutionEvent) -> Void) throws -> Bool {
        let record = try lookup(id)
        let end = record.cursor - (record.outcome == nil ? 0 : 1)
        let base = end - record.history.count
        for (index, event) in record.history.enumerated() where base + index + 1 > after {
            if let event { emit(base + index + 1, event) }
        }
        if let outcome = record.outcome, record.cursor > after { emit(record.cursor, .finished(outcome)) }
        return after < base
    }

    public func result(_ id: ProcessRunID) throws -> ProcessOutcome? {
        try lookup(id).outcome
    }

    public func stop(_ id: ProcessRunID) throws {
        let record = try lookup(id)
        guard record.outcome == nil, !record.stopping else { return }
        record.stopping = true
        record.stop?()
    }

    public func close(_ id: ProcessRunID) {
        try? stop(id)
        records[id] = nil
    }
}
