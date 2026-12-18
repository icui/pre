#if os(macOS)
import Foundation
import PreCore

extension ExecutionService {
    /// Pipe-backed host for noninteractive tasks. Preserve byte and exit ordering.
    public func startTask(_ request: ProcessRequest, in worktree: Worktree,
                          observe: Observer? = nil) throws -> ExecutionRun {
        try start(in: worktree, kind: .task, observe: observe) { id, emit in
            let process = ProcessRunner.shared.startRaw(request, runID: id) { stream, bytes in
                DispatchQueue.main.async { emit(.output(stream, bytes)) }
            } onFinished: { outcome in
                DispatchQueue.main.async { emit(.finished(outcome)) }
            }
            return { process.cancel() }
        }
    }
}
#endif
